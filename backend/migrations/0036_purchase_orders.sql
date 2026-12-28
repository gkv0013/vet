-- Keep the existing purchase, stock, payable and bank journals authoritative.
-- Immutable operation events group their line identifiers by branch and supplier.
CREATE UNIQUE INDEX supply_line_once ON operation_events(tenant_id,link) WHERE kind='supplyLine';
CREATE INDEX supply_order_supplier ON operation_events(tenant_id,branch,subject,created DESC) WHERE kind='supplyOrder';

CREATE VIEW supply_lines WITH (security_invoker=true) AS
 SELECT x.tenant_id,x.branch,x.subject AS order_id,(x.data->>'position')::int AS position,
  p.id,p.version,p.label,p.state,p.currency,p.quantity::int AS ordered,p.amount,
  (p.detail->>'price')::numeric AS price,coalesce((p.detail->>'received')::numeric,0)::int AS delivered,
  m.id AS product,m.name,m.code,coalesce(o.received,0) AS net,coalesce(o.paid,0) AS paid,
  coalesce(o.due,0) AS due,a.id AS bill,a.amount AS billed
 FROM operation_events x JOIN clinic_entries p ON p.tenant_id=x.tenant_id AND p.branch=x.branch
  AND p.id=x.link AND p.kind='purchase'
 JOIN master_entries m ON m.tenant_id=p.tenant_id AND m.id=(p.detail->>'product')::uuid
 LEFT JOIN order_balances o ON o.tenant_id=p.tenant_id AND o.branch=p.branch AND o.id=p.id
 LEFT JOIN branch_actions a ON a.tenant_id=p.tenant_id AND a.branch=p.branch AND a.subject=p.id AND a.action='supplierBill'
 WHERE x.kind='supplyLine';

CREATE VIEW supply_orders WITH (security_invoker=true) AS
 SELECT h.tenant_id,h.branch,h.id,h.created,h.data->>'reference' AS reference,m.id AS supplier,m.name,
  x.currency,count(*) AS lines,sum(x.amount) AS amount,sum(x.net) AS net,sum(x.paid) AS paid,sum(x.due) AS due,
  sum(x.billed) AS billed,
  CASE WHEN bool_and(x.state='cancelled') THEN 'cancelled' WHEN bool_and(x.state='draft') THEN 'draft'
    WHEN bool_and(x.state='approved') THEN 'approved' WHEN NOT bool_and(x.state='received') THEN 'partial'
    WHEN sum(x.net)=0 THEN 'returned' WHEN bool_or(x.net>0 AND x.bill IS NULL) THEN 'received'
    WHEN sum(x.due)=0 THEN 'settled' WHEN sum(x.paid)>0 THEN 'partPaid' ELSE 'matched' END AS status,
  jsonb_agg(jsonb_build_array(x.version,x.net,x.paid,x.bill) ORDER BY x.position)::text AS snapshot
 FROM operation_events h JOIN supply_lines x ON x.tenant_id=h.tenant_id AND x.branch=h.branch AND x.order_id=h.id
 JOIN master_entries m ON m.tenant_id=h.tenant_id AND m.id=h.subject
 WHERE h.kind='supplyOrder' GROUP BY h.id,m.id,x.currency;

-- Older single-line screens must not partially approve, cancel or match a
-- consolidated order, or pay a grouped line without a matching supplier bill.
CREATE FUNCTION supply_line_guard() RETURNS trigger LANGUAGE plpgsql AS $$
DECLARE doc uuid; line_id uuid;
BEGIN
 IF TG_TABLE_NAME='branch_actions' THEN line_id:=NEW.subject;
 ELSIF NEW.kind='purchase' THEN line_id:=NEW.id;
 ELSIF NEW.kind='movement' THEN
  SELECT ref INTO line_id FROM clinic_entries WHERE tenant_id=NEW.tenant_id AND id=NEW.ref AND kind='lot';
 ELSE line_id:=NEW.ref; END IF;
 SELECT subject INTO doc FROM operation_events WHERE tenant_id=NEW.tenant_id AND kind='supplyLine' AND link=line_id;
 IF NOT FOUND THEN RETURN NEW; END IF;
 IF TG_TABLE_NAME='clinic_entries' THEN
  IF NEW.kind='supplier_payment' THEN
   PERFORM clinic_require(EXISTS(SELECT FROM branch_actions WHERE tenant_id=NEW.tenant_id AND branch=NEW.branch
      AND action='supplierBill' AND subject=line_id),'Match the supplier bill before paying.','P4009','SUPPLY_UNMATCHED');
   RETURN NEW;
  END IF;
 END IF;
 PERFORM clinic_require(current_setting('app.supply_doc',true)=doc::text,
    'Use the multi-item purchase order to process this action.','P4009','SUPPLY_ORDER_REQUIRED');
 RETURN NEW;
END $$;
CREATE TRIGGER supply_draft_guard BEFORE UPDATE OF state ON clinic_entries FOR EACH ROW
 WHEN (OLD.kind='purchase' AND OLD.state='draft' AND NEW.state<>OLD.state) EXECUTE FUNCTION supply_line_guard();
CREATE TRIGGER supply_posting_guard BEFORE INSERT ON clinic_entries FOR EACH ROW
 WHEN (NEW.kind='supplier_payment' OR (NEW.kind='movement' AND NEW.detail->>'method'='Return to supplier'))
 EXECUTE FUNCTION supply_line_guard();
CREATE TRIGGER supply_matching_guard BEFORE INSERT ON branch_actions FOR EACH ROW
 WHEN (NEW.action='supplierBill') EXECUTE FUNCTION supply_line_guard();

CREATE FUNCTION supply_create(t uuid,b uuid,u uuid,c jsonb) RETURNS uuid LANGUAGE plpgsql AS $$
DECLARE vendor uuid:=(c->>'supplier')::uuid; lines jsonb:=c->'lines'; order_ref text:=btrim(c->>'reference');
 money text:=clinic_currency(t,b); doc uuid; item jsonb; pos int:=0; qty int; price numeric; line_id uuid;
 total numeric:=0; rule operation_events; reviewers uuid[]; entry clinic_entries;
BEGIN
 PERFORM operation_require(length(order_ref) BETWEEN 2 AND 72 AND order_ref !~ '[[:cntrl:]]'
  AND jsonb_array_length(lines) BETWEEN 1 AND 25 AND
  (SELECT count(DISTINCT (value->>'product')::uuid) FROM jsonb_array_elements(lines))=jsonb_array_length(lines)
  AND EXISTS(SELECT FROM master_entries WHERE tenant_id=t AND id=vendor AND kind='suppliers' AND active),
  'Supply an order number, an active supplier and up to 25 distinct products.');
 PERFORM clinic_require(NOT EXISTS(SELECT FROM clinic_entries WHERE tenant_id=t AND kind='purchase' AND lower(label)=lower(order_ref)),
  'Order number already used.','P4009','DUPLICATE_POSTING');
 doc:=operation_log(t,b,u,'supplyOrder',vendor,NULL,jsonb_build_object('reference',order_ref),lower(order_ref));
 FOR item IN SELECT value FROM jsonb_array_elements(lines) LOOP
  pos:=pos+1;
  qty:=(item->>'quantity')::int; price:=accounting_amount(item->>'price',money);
  PERFORM operation_require(qty BETWEEN 1 AND 9999999 AND price<10000000000 AND total+price*qty<1000000000000,
    'Check units, cost and total.');
  total:=total+qty*price;
  line_id:=operation_new(t,u,'purchase',jsonb_build_object('branch',b,'supplier',vendor,'product',item->>'product',
    'name',order_ref||'/'||lpad(pos::text,2,'0'),'quantity',qty,'price',price));
  PERFORM operation_log(t,b,u,'supplyLine',doc,line_id,jsonb_build_object('position',pos));
 END LOOP;
 -- The office trigger covers lines at or above the threshold. Route every
 -- smaller line through the same independent reviewers when the sum qualifies.
 SELECT * INTO rule FROM operation_events WHERE tenant_id=t AND branch=b AND kind='approvalRule'
  AND data->>'workflow'='purchase' ORDER BY created DESC,id DESC LIMIT 1;
 IF FOUND AND rule.data->>'enabled'='true' AND total>=(rule.data->>'threshold')::numeric THEN
  SELECT array_agg(v::uuid ORDER BY n) INTO reviewers FROM jsonb_array_elements_text(rule.data->'reviewers')
    WITH ORDINALITY x(v,n) WHERE v::uuid<>u;
  PERFORM operation_require(cardinality(reviewers)>0,'An independent purchase reviewer is required.');
  FOR entry IN SELECT p.* FROM operation_events x JOIN clinic_entries p ON p.tenant_id=t AND p.id=x.link
    WHERE x.tenant_id=t AND x.branch=b AND x.kind='supplyLine' AND x.subject=doc
     AND NOT EXISTS(SELECT FROM operation_events e WHERE e.tenant_id=t AND e.branch=b AND e.kind='approvalCase' AND e.subject=p.id)
  LOOP
   PERFORM operation_log(t,b,u,'approvalCase',entry.id,rule.id,
    jsonb_build_object('reviewers',reviewers,'amount',entry.amount,'version',entry.version,'workflow','purchase'),entry.id::text);
  END LOOP;
 END IF;
 RETURN doc;
END $$;

CREATE FUNCTION supply_v2_command(t uuid,b uuid,u uuid,c jsonb) RETURNS jsonb LANGUAGE plpgsql AS $$
DECLARE op text:=c->>'action'; r text; po supply_orders; ln supply_lines; item jsonb; lot clinic_entries;
 ref text:=btrim(c->>'reference'); memo text:=btrim(c->>'note'); units int; amount numeric; share numeric;
 event_id uuid; source_id uuid; batch text; part text; result jsonb; seq int:=0; affected jsonb:='[]';
BEGIN
 PERFORM clinic_lock(t);
 r:=desk_guard(t,b,u);
 PERFORM clinic_require(CASE WHEN op IN ('match','pay') THEN r IN ('admin','billing')
  WHEN op='approve' THEN r='admin' ELSE r IN ('admin','inventory') END,
  'Access denied.','P4003','FORBIDDEN');
 PERFORM set_config('app.actor_id',u::text,true);
 IF op='create' THEN
  source_id:=supply_create(t,b,u,c);
  RETURN jsonb_build_object('id',source_id,'state','draft');
 END IF;
 SELECT * INTO po FROM supply_orders WHERE tenant_id=t AND branch=b AND id=(c->>'id')::uuid;
 PERFORM clinic_require(FOUND AND po.snapshot=c->>'snapshot','Refresh this purchase order.','P4009','VERSION_CONFLICT');
 PERFORM set_config('app.supply_doc',po.id::text,true);
 IF op IN ('approve','cancel') THEN
  PERFORM operation_require(po.status='draft','Only a draft can be approved or cancelled.');
  IF op='cancel' THEN PERFORM operation_require(length(memo) BETWEEN 2 AND 300,'Enter the reason for cancellation.'); END IF;
  FOR ln IN SELECT * FROM supply_lines WHERE tenant_id=t AND branch=b AND order_id=po.id ORDER BY position LOOP
   PERFORM hospital_command(t,u,'purchase',jsonb_build_object('id',ln.id,'version',ln.version,
    'move',CASE WHEN op='approve' THEN 'approved' ELSE 'cancelled' END));
  END LOOP;
  ref:=po.reference;
 ELSE
  PERFORM operation_require(length(ref) BETWEEN 2 AND 72 AND ref !~ '[[:cntrl:]]'
   AND length(memo) BETWEEN 2 AND 300,'Enter a reference and a review note.');
  IF op='receive' THEN
   PERFORM operation_require(po.status IN ('approved','partial') AND jsonb_array_length(c->'lines') BETWEEN 1 AND po.lines
    AND (SELECT count(DISTINCT (value->>'id')::uuid) FROM jsonb_array_elements(c->'lines'))=jsonb_array_length(c->'lines'),
    'Choose distinct open purchase lines.');
   FOR item IN SELECT value FROM jsonb_array_elements(c->'lines') LOOP
    SELECT * INTO ln FROM supply_lines WHERE tenant_id=t AND branch=b AND order_id=po.id AND id=(item->>'id')::uuid;
    units:=(item->>'quantity')::int;
    batch:=btrim(item->>'batch');
    PERFORM clinic_require(ln.id IS NOT NULL AND units BETWEEN 1 AND ln.ordered-ln.delivered,
     'Check remaining purchase quantities.','P4009','ORDER_BALANCE_INVALID');
    PERFORM operation_require(length(batch) BETWEEN 1 AND 100 AND (item->>'through')::date>=(now() AT TIME ZONE desk_zone(t,b))::date,
     'Check batch and expiry.');
    source_id:=operation_new(t,u,'lot',jsonb_build_object('ref',ln.id,'name',batch,'quantity',units,'through',item->>'through'));
    affected:=affected||jsonb_build_array(jsonb_build_object('line',ln.id,'lot',source_id,'quantity',units));
   END LOOP;
  ELSIF op='return' THEN
   SELECT * INTO lot FROM clinic_entries WHERE tenant_id=t AND branch=b AND kind='lot' AND id=(c->>'lot')::uuid;
   SELECT * INTO ln FROM supply_lines WHERE tenant_id=t AND branch=b AND order_id=po.id AND id=lot.ref;
   units:=(c->>'quantity')::int;
   PERFORM clinic_require(FOUND AND lot.version=(c->>'version')::bigint AND units>0 AND units*ln.price<=ln.due
    AND EXISTS(SELECT FROM checkout_stock(t,b) s WHERE s.lot=lot.id AND s.available>=units),
    'Check the outstanding balance and available batch units.','P4009','SUPPLY_RETURN_BLOCKED');
   amount:=units*ln.price;
   source_id:=operation_new(t,u,'movement',jsonb_build_object('ref',lot.id,'branch',b,'quantity',units,
     'name',ref,'method','Return to supplier'));
   affected:=jsonb_build_array(jsonb_build_object('line',ln.id,'lot',lot.id,'quantity',units,'movement',source_id));
  ELSIF op IN ('match','pay') THEN
   amount:=accounting_amount(c->>'amount',po.currency);
   PERFORM clinic_require(CASE WHEN op='match' THEN po.status='received' AND amount=po.net
    ELSE po.status IN ('matched','partPaid') AND amount<=po.due AND c->'confirmed'='true'::jsonb END,
    'Check the net receipts, outstanding balance and confirmed payment.','P4009','SUPPLY_VARIANCE');
   share:=amount;
   FOR ln IN SELECT * FROM supply_lines WHERE tenant_id=t AND branch=b AND order_id=po.id AND due>0 ORDER BY position LOOP
    seq:=seq+1;
    part:=CASE WHEN seq=1 THEN ref ELSE ref||'/'||lpad(ln.position::text,2,'0') END;
    result:=jsonb_build_object('id',ln.id,'version',ln.version,'note',memo,'reference',part);
    IF op='match' THEN
     result:=service_save(t,b,u,result||jsonb_build_object('action','supplierBill','amount',ln.net::text));
     share:=share-ln.net;
    ELSE
     result:=accounting_save(t,b,u,result||jsonb_build_object('action','paySupplier',
      'amount',least(share,ln.due)::text,'currency',po.currency));
     share:=share-least(share,ln.due);
    END IF;
    affected:=affected||jsonb_build_array(jsonb_build_object('line',ln.id,'entry',result->'id','reference',part));
    EXIT WHEN share=0;
   END LOOP;
   PERFORM operation_require(share=0,'Review supplier allocations.');
  ELSE PERFORM operation_require(false,'Unknown purchase operation.'); END IF;
 END IF;
 PERFORM set_config('app.supply_doc','',true);
 event_id:=operation_log(t,b,u,'supply.'||op,po.id,NULL,
  jsonb_build_object('reference',ref,'note',memo,'amount',amount,'entries',affected),lower(ref));
 RETURN jsonb_build_object('id',event_id,'order',po.id);
END $$;

CREATE FUNCTION supply_v2_rows(t uuid,b uuid,u uuid,c jsonb) RETURNS SETOF jsonb LANGUAGE plpgsql STABLE AS $$
DECLARE r text:=desk_guard(t,b,u); op text:=c->>'action'; doc uuid:=(c->>'id')::uuid;
BEGIN
 PERFORM clinic_require(r IN ('admin','inventory','billing'),'Access denied.','P4003','FORBIDDEN');
 IF op IN ('products','suppliers') AND r IN ('admin','inventory') THEN
  RETURN QUERY SELECT jsonb_build_object('id',id,'name',name,'code',code) FROM master_entries
   WHERE tenant_id=t AND kind=op AND active ORDER BY name,id;
 ELSIF op='orders' THEN
  RETURN QUERY SELECT jsonb_build_object('id',id,'reference',reference,'supplier',name,'currency',currency,'lines',lines,
    'amount',amount::text,'net',net::text,'billed',billed::text,'paid',paid::text,'due',due::text,
    'status',status,'snapshot',snapshot,'date',(created AT TIME ZONE desk_zone(t,b))::date)
   FROM supply_orders WHERE tenant_id=t AND branch=b AND (doc IS NULL OR id=doc) ORDER BY created DESC,id;
 ELSIF op='balances' THEN
  RETURN QUERY SELECT jsonb_build_object('id',supplier,'supplier',name,'currency',currency,'orders',count(*),
    'amount',sum(amount)::text,'net',sum(net)::text,'paid',sum(paid)::text,'due',sum(due)::text)
   FROM supply_orders WHERE tenant_id=t AND branch=b AND status NOT IN ('draft','cancelled')
   GROUP BY supplier,name,currency ORDER BY name,supplier;
 ELSIF op='lines' THEN
  RETURN QUERY SELECT jsonb_build_object('id',l.id,'position',l.position,'name',l.name,'code',l.code,'ordered',l.ordered,
    'delivered',l.delivered,'remaining',l.ordered-l.delivered,'price',l.price::text,'net',l.net::text,'billed',l.billed::text,
    'paid',l.paid::text,'due',l.due::text,'review',a.status,'state',l.state)
   FROM supply_lines l LEFT JOIN office_reviews a ON a.tenant_id=t AND a.branch=b AND a.subject=l.id
   WHERE l.tenant_id=t AND l.branch=b AND l.order_id=doc ORDER BY l.position;
 ELSIF op='lots' THEN
  RETURN QUERY SELECT jsonb_build_object('id',e.id,'version',e.version,'name',l.name,'code',l.code,
   'batch',e.label,'through',e.detail->>'through','quantity',e.quantity,'state',e.state,
   'eligible',least(coalesce(s.available,0),floor(l.due/l.price))::int)
   FROM supply_lines l JOIN clinic_entries e ON e.tenant_id=t AND e.branch=b AND e.ref=l.id AND e.kind='lot'
   LEFT JOIN checkout_stock(t,b) s ON s.lot=e.id
   WHERE l.tenant_id=t AND l.branch=b AND l.order_id=doc ORDER BY e.created DESC,e.id;
 ELSIF op='history' THEN
  RETURN QUERY SELECT jsonb_build_object('id',e.id,'action',substr(e.kind,8),'reference',e.data->>'reference',
    'note',e.data->>'note','amount',e.data->>'amount','created',e.created,'staff',s.name)
   FROM operation_events e JOIN app_users s ON s.tenant_id=t AND s.id=e.actor
   WHERE e.tenant_id=t AND e.branch=b AND e.subject=doc AND e.kind LIKE 'supply.%' ORDER BY e.created DESC,e.id;
 ELSE PERFORM clinic_require(false,'Access denied.','P4003','FORBIDDEN'); END IF;
END $$;
