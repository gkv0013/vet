-- All prices, billable sources and stock eligibility are resolved in this clinic's
-- tenant transaction. Both preview and posting use the same branch-local availability.
CREATE FUNCTION checkout_stock(t uuid,b uuid)
RETURNS TABLE(lot uuid,batch text,product uuid,sku text,product_name text,expiry date,available numeric,tariff uuid)
LANGUAGE sql STABLE AS $$
 SELECT e.id,e.label,m.id,m.code,m.name,(e.detail->>'through')::date,
  s.available-coalesce(reserved.units,0),rate.link
 FROM clinic_stock s
 JOIN clinic_entries e ON e.tenant_id=t AND e.id=s.lot AND e.state='available' AND e.kind='lot'
 JOIN master_entries m ON m.tenant_id=t AND m.kind='products' AND m.active AND m.id=(e.detail->>'product')::uuid
 LEFT JOIN LATERAL (SELECT sum(qty) units FROM operation_bins z WHERE z.tenant_id=t AND z.branch=b AND z.lot=e.id) reserved ON true
 LEFT JOIN LATERAL (SELECT x.link FROM operation_events x WHERE x.tenant_id=t AND x.branch=b AND x.kind='map'
   AND x.subject=m.id AND x.data->>'category'='retail' ORDER BY x.created DESC,x.id LIMIT 1) rate ON true
 WHERE s.tenant_id=t AND s.branch=b AND s.available>coalesce(reserved.units,0)
   AND (e.detail->>'through')::date>=(now() AT TIME ZONE desk_zone(t,b))::date AND desk_price(t,b,e.id) IS NOT NULL
   AND (SELECT x.action FROM branch_actions x WHERE x.tenant_id=t AND x.branch=b AND x.subject=e.id
    AND x.action IN ('holdLot','releaseLot') ORDER BY x.created DESC,x.id LIMIT 1) IS DISTINCT FROM 'holdLot'
$$;

-- Existing stock lookup is also used to pick reserved lots. Keep those rows
-- available there and explicitly distinguish pickable stock from retail stock.
ALTER FUNCTION operation_rows(uuid,uuid,uuid,jsonb) RENAME TO operation_rows_v29;
CREATE FUNCTION operation_rows(t uuid,b uuid,u uuid,c jsonb) RETURNS SETOF jsonb LANGUAGE plpgsql STABLE AS $$
BEGIN
 IF c->>'action'='stock' THEN
  PERFORM clinic_require(operation_allowed(desk_guard(t,b,u),'stock'),'Access denied.','P4003','OPERATION_FORBIDDEN');
  RETURN QUERY SELECT row_data||jsonb_build_object('sellable',CASE WHEN s.tariff IS NULL THEN 0 ELSE s.available END)
   FROM operation_rows_v29(t,b,u,c) row_data LEFT JOIN checkout_stock(t,b) s ON s.lot=(row_data->>'id')::uuid;
 ELSE
  RETURN QUERY SELECT * FROM operation_rows_v29(t,b,u,c);
 END IF;
END $$;

-- Distribute commission by the clinician who performed each service. This
-- preserves the existing posting, split payment, refund and approval rules.
CREATE OR REPLACE FUNCTION clinic_bill(e clinic_entries) RETURNS void LANGUAGE plpgsql AS $$
DECLARE bill clinic_entries; receipt clinic_entries; dep clinic_entries; t uuid:=e.tenant_id;
 part record; inv numeric; collected numeric; earn numeric:=0; n int:=clinic_digits(e.currency); paid numeric; refunded numeric; credit numeric; tax numeric;
 adjustment jsonb; previous_value numeric; previous_tax numeric; unallocated numeric; remaining numeric;
BEGIN
 IF e.kind='invoice' THEN bill:=e;
 ELSIF e.kind='payment' THEN SELECT * INTO STRICT bill FROM clinic_entries WHERE tenant_id=t AND id=e.ref FOR UPDATE;
 ELSE
  SELECT * INTO STRICT receipt FROM clinic_entries WHERE tenant_id=t AND id=e.ref FOR UPDATE;
  SELECT * INTO STRICT bill FROM clinic_entries WHERE tenant_id=t AND id=receipt.ref FOR UPDATE;
 END IF;
 tax:=(bill.detail->>'taxTotal')::numeric;
 paid:=(bill.detail->>'paid')::numeric; refunded:=(bill.detail->>'refunded')::numeric;
 IF e.kind='invoice' THEN
  PERFORM clinic_post(e,'Receivables','Service revenue',e.amount-tax);
  PERFORM clinic_post(e,'Receivables','Tax payable',tax);
 ELSIF e.kind='payment' THEN
  PERFORM clinic_require(paid+e.amount<=bill.amount,'Payment exceeds the outstanding amount.','P4009','PAYMENT_EXCEEDS_BALANCE','fields.amount');
  PERFORM clinic_require((e.detail->>'method'='Deposit')=(e.detail?'deposit'),'Select a deposit only for a deposit allocation.','P4000','DEPOSIT_METHOD_INVALID','fields.method');
  IF e.detail?'deposit' THEN
   SELECT * INTO STRICT dep FROM clinic_entries WHERE tenant_id=t AND id=(e.detail->>'deposit')::uuid FOR UPDATE;
   credit:=coalesce((dep.detail->>'applied')::numeric,0)+e.amount;
   PERFORM clinic_require(dep.patient=e.patient AND dep.branch=e.branch AND credit<=dep.amount AND dep.detail->>'owner'=bill.detail->>'owner','Check deposit balance, owner, patient and branch.','P4000','DEPOSIT_INVALID','fields.deposit');
   UPDATE clinic_entries SET detail=detail||jsonb_build_object('applied',credit),state=CASE WHEN credit=amount THEN 'applied' ELSE 'available' END WHERE id=dep.id AND tenant_id=t;
  END IF;
  PERFORM clinic_post(e,CASE WHEN e.detail?'deposit' THEN 'Owner deposits' WHEN e.detail->>'method'='Cash' THEN 'Cash' ELSE 'Bank' END,'Receivables',e.amount);
  UPDATE clinic_entries SET detail=detail||jsonb_build_object('paid',paid+e.amount),state=CASE WHEN paid+e.amount=amount THEN 'paid' ELSE 'partial' END WHERE tenant_id=t AND id=bill.id;
 ELSE
  PERFORM clinic_require((SELECT sum(amount) FROM clinic_entries WHERE tenant_id=t AND kind='refund' AND ref=receipt.id)<=receipt.amount,'This receipt has insufficient refundable balance.','P4009','REFUND_EXCEEDS_BALANCE','fields.amount');
  -- A linked return uses the exact original line rather than spreading a
  -- single doctor's return over unrelated services or different tax rates.
  SELECT x.data INTO adjustment FROM operation_events x WHERE x.tenant_id=t AND x.branch=bill.branch
   AND x.kind='creditDue' AND x.id=nullif(current_setting('app.checkout_credit',true),'')::uuid
   AND x.data->>'invoice'=bill.id::text AND (x.data->>'amount')::numeric=e.amount;
  IF adjustment IS NOT NULL THEN
   credit:=(adjustment->>'tax')::numeric;
  ELSE
   SELECT coalesce(sum((x.data->>'amount')::numeric),0),coalesce(sum((x.data->>'tax')::numeric),0)
    INTO previous_value,previous_tax
    FROM operation_events z JOIN operation_events x ON x.tenant_id=t AND x.id=z.subject
    WHERE z.tenant_id=t AND z.branch=bill.branch AND z.kind='creditPaid' AND z.data->>'invoice'=bill.id::text;
   remaining:=bill.amount-previous_value;
   unallocated:=refunded-previous_value;
   credit:=round((tax-previous_tax)*(unallocated+e.amount)/remaining,n)-round((tax-previous_tax)*unallocated/remaining,n);
  END IF;
  PERFORM clinic_post(e,'Service revenue','Cash',e.amount-credit);
  PERFORM clinic_post(e,'Tax payable','Cash',credit);
  UPDATE clinic_entries SET detail=detail||jsonb_build_object('refunded',refunded+e.amount),
   state=CASE WHEN refunded+e.amount=amount THEN 'refunded' ELSE state END WHERE tenant_id=t AND id=bill.id;
 END IF;
 FOR part IN SELECT coalesce((l->>'clinician')::uuid,bill.provider) doctor,
    coalesce(sum((l->>'commission')::numeric) FILTER(WHERE l->>'basis'='Invoices'),0) invoiced,
    coalesce(sum((l->>'commission')::numeric) FILTER(WHERE l->>'basis'='Collections'),0) received
   FROM jsonb_array_elements(bill.detail->'lines') l GROUP BY 1
 LOOP
  inv:=part.invoiced; collected:=part.received;
  IF e.kind='invoice' THEN earn:=inv;
  ELSIF e.kind='payment' THEN
   earn:=round(collected*(paid+e.amount-refunded)/bill.amount,n)-round(collected*(paid-refunded)/bill.amount,n);
  ELSIF adjustment IS NOT NULL THEN
   CONTINUE WHEN part.doctor IS DISTINCT FROM (adjustment->>'doctor')::uuid;
   earn:=-(adjustment->>'commission')::numeric;
  ELSIF previous_value>0 THEN
   -- Linked credits require a fully settled invoice. Unallocated manual
   -- refunds use only the commission left on that clinician's other items.
   SELECT inv+collected-coalesce(sum((x.data->>'commission')::numeric),0) INTO inv
    FROM operation_events z JOIN operation_events x ON x.tenant_id=t AND x.id=z.subject
    WHERE z.tenant_id=t AND z.branch=bill.branch AND z.kind='creditPaid' AND z.data->>'invoice'=bill.id::text
     AND x.data->>'doctor'=part.doctor::text;
   earn:=round(inv*unallocated/remaining,n)-round(inv*(unallocated+e.amount)/remaining,n);
  ELSE
   earn:=round(inv*refunded/bill.amount,n)-round(inv*(refunded+e.amount)/bill.amount,n)
    +round(collected*(paid-refunded-e.amount)/bill.amount,n)-round(collected*(paid-refunded)/bill.amount,n);
  END IF;
  CONTINUE WHEN earn=0;
  INSERT INTO clinic_entries(tenant_id,kind,state,label,branch,patient,provider,ref,amount,currency,actor,detail)
  VALUES(t,'earning','pending',bill.label||' · '||e.label,bill.branch,bill.patient,part.doctor,bill.id,earn,bill.currency,
    current_setting('app.actor_id')::uuid,jsonb_build_object('source',e.id));
 END LOOP;
END $$;

-- Manual invoices remain immutable. Claim one priced line once, or record
-- an explicit decision that it is unrelated to the current source.
CREATE FUNCTION checkout_candidates(t uuid,b uuid,p uuid)
RETURNS TABLE(source text,origin uuid,description text,tariff uuid,units int,category text,
              invoice uuid,version bigint,bill text,line_no int,issued timestamptz,price numeric)
LANGUAGE sql STABLE AS $$
 SELECT src.source,src.origin,src.description,src.tariff,src.units,src.category,i.id,i.version,i.label,l.num::int,i.created,(l.val->>'total')::numeric
 FROM operation_charges(t,b,p) src JOIN clinic_entries i ON i.tenant_id=t AND i.branch=b AND i.patient=p
  AND i.kind='invoice' AND i.state IN ('issued','partial','paid') AND coalesce((i.detail->>'refunded')::numeric,0)=0
  AND (src.provider IS NULL OR src.provider=i.provider)
  AND EXISTS(SELECT FROM animals a WHERE a.tenant_id=t AND a.id=p AND a.owner_id::text=i.detail->>'owner')
  AND i.detail->>'notes' IS DISTINCT FROM 'Consolidated checkout'
 CROSS JOIN LATERAL jsonb_array_elements(i.detail->'lines') WITH ORDINALITY l(val,num)
 WHERE l.val->>'tariff'=src.tariff::text AND (l.val->>'qty')::int=src.units
 AND NOT EXISTS(SELECT FROM clinic_entries x WHERE x.tenant_id=t AND x.kind='treatment' AND x.detail->>'invoice'=i.id::text
   AND NOT EXISTS(SELECT FROM operation_events a WHERE a.tenant_id=t AND a.branch=b AND a.link=i.id
     AND a.kind='allocated' AND a.subject=x.id AND a.data->>'resolution'='legacy'))
 AND NOT EXISTS(SELECT FROM operation_events o WHERE o.tenant_id=t AND o.branch=b AND o.link=i.id
   AND (o.kind='sale' OR (o.kind='allocated' AND (o.data->>'line' IS NULL OR o.data->>'line'=l.num::text))
   OR (o.kind='unrelated' AND o.token=i.id::text||'/'||l.num||'/'||src.source)))
$$;

-- Price each provider group with the canonical tariff rules and restore the
-- order of the source lines. Walk-in retail uses anonymous paid invoices.
CREATE OR REPLACE FUNCTION operation_checkout(t uuid,b uuid,u uuid,cmd jsonb) RETURNS jsonb LANGUAGE plpgsql AS $$
DECLARE
 p uuid:=(cmd->>'patient')::uuid; doc uuid:=(cmd->>'provider')::uuid;
 picks jsonb:=coalesce(cmd->'sources','[]'); cart jsonb:=coalesce(cmd->'cart','[]');
 item jsonb; input_rows jsonb:='[]'; refs jsonb:='[]'; stock jsonb:='[]'; priced jsonb:='[]';
 line record; batch record; bill clinic_entries; quote clinic_entries; paid uuid; movement uuid;
 tender text:=cmd->>'method'; receipt text:=btrim(cmd->>'reference'); qty int; fields jsonb; preview jsonb;
 who uuid; local_day date:=(now() AT TIME ZONE desk_zone(t,b))::date; total numeric:=0; taxes numeric:=0;
 warnings jsonb:='[]'; n int:=0;
BEGIN
 PERFORM clinic_lock(t);
 PERFORM clinic_require(desk_guard(t,b,u) IN ('admin','billing'),'Billing access required.','P4003','SALE_FORBIDDEN');
 PERFORM set_config('app.actor_id',u::text,true);
 PERFORM operation_require(cmd->>'action' IN ('preview','checkout') AND jsonb_array_length(picks)+jsonb_array_length(cart) BETWEEN 1 AND 50,
   'Select 1 to 50 items.');
 PERFORM operation_require((p IS NULL AND doc IS NULL AND jsonb_array_length(picks)=0 AND NOT cmd?'payer') OR
   (operation_patient(t,b,u,p) AND EXISTS(SELECT FROM app_users WHERE tenant_id=t AND id=doc AND active AND role='vet'
    AND (desk_branch IS NULL OR desk_branch=b))),'Select a patient and veterinarian or start a walk-in retail sale.');
 PERFORM operation_require(NOT EXISTS(SELECT FROM (VALUES ('tax','taxes'),('discount','discounts'),('payer','payers')) z(field,category)
   WHERE cmd?z.field AND NOT EXISTS(SELECT FROM master_entries m WHERE m.tenant_id=t AND m.id=(cmd->>z.field)::uuid
    AND m.active AND m.kind=z.category)),'Check payer, tax and discount.');
 IF p IS NOT NULL THEN
  PERFORM 1 FROM animals WHERE tenant_id=t AND id=p FOR UPDATE;
  SELECT coalesce(jsonb_agg(DISTINCT a.bill ORDER BY a.bill),'[]') INTO warnings FROM checkout_candidates(t,b,p) a
   WHERE a.source IN (SELECT jsonb_array_elements_text(picks));
 END IF;
 FOR line IN SELECT * FROM operation_charges(t,b,p) WHERE source IN (SELECT jsonb_array_elements_text(picks)) ORDER BY source LOOP
  who:=coalesce(line.provider,doc);
  PERFORM operation_require(line.tariff IS NOT NULL AND EXISTS(SELECT FROM app_users WHERE tenant_id=t AND id=who AND active
   AND role='vet' AND (desk_branch IS NULL OR desk_branch=b)),'Check service tariff and veterinarian.');
  input_rows:=input_rows||jsonb_build_object('tariff',line.tariff,'qty',line.units,'clinician',who);
  refs:=refs||to_jsonb(line);
 END LOOP;
 PERFORM clinic_require(jsonb_array_length(refs)=jsonb_array_length(picks),'Charges changed or already billed. Refresh.','P4009','CHARGES_CHANGED');
 FOR item IN SELECT value FROM jsonb_array_elements(cart) LOOP
  PERFORM operation_require(item->>'qty' ~ '^[1-9][0-9]{0,3}$','Enter whole sale units.');
  qty:=(item->>'qty')::int;
  SELECT * INTO batch FROM checkout_stock(t,b) WHERE lot=(item->>'lot')::uuid AND available>=qty AND tariff IS NOT NULL;
  PERFORM clinic_require(FOUND AND NOT stock @> jsonb_build_array(jsonb_build_object('lot',batch.lot)),
    'Check stock, holds, bin picks, expiry and tariff. Combine repeated batches.','P4009','STOCK_CHANGED');
  input_rows:=input_rows||jsonb_build_object('tariff',batch.tariff,'qty',qty,'clinician',doc);
  stock:=stock||jsonb_build_object('lot',batch.lot,'qty',qty,'name',batch.batch,'product',batch.product);
 END LOOP;
 fields:=jsonb_strip_nulls(jsonb_build_object('branch',b,'patient',p,'provider',doc,'tax',cmd->>'tax','discount',cmd->>'discount',
   'payer',cmd->>'payer','notes','Consolidated checkout'));
 bill.tenant_id:=t; bill.branch:=b; bill.patient:=p; bill.provider:=doc; bill.currency:=clinic_currency(t,b);
 FOR line IN SELECT (x->>'clinician')::uuid clinician,jsonb_agg(x-'clinician' ORDER BY pos) parts,array_agg(pos ORDER BY pos) positions
  FROM jsonb_array_elements(input_rows) WITH ORDINALITY z(x,pos) GROUP BY 1 LOOP
  quote:=bill; quote.provider:=line.clinician; quote.detail:=fields||jsonb_build_object('lines',line.parts);
  quote:=clinic_quote(quote,local_day); total:=total+quote.amount; taxes:=taxes+(quote.detail->>'taxTotal')::numeric;
  FOR item IN SELECT val||jsonb_build_object('clinician',line.clinician,'position',line.positions[idx])
    FROM jsonb_array_elements(quote.detail->'lines') WITH ORDINALITY y(val,idx) LOOP
   priced:=priced||item;
  END LOOP;
 END LOOP;
 SELECT jsonb_agg(value-'position' ORDER BY (value->>'position')::int) INTO priced FROM jsonb_array_elements(priced);
 bill.detail:=quote.detail||jsonb_build_object('lines',priced,'taxTotal',taxes);
 preview:=jsonb_build_object('total',total::text,'currency',bill.currency,'lines',priced,'sources',refs,'cart',stock,
   'patient',p,'provider',doc,'owner',bill.detail->>'owner','existingInvoices',warnings);
 IF cmd->>'action'='preview' THEN RETURN preview; END IF;
 PERFORM clinic_require(cmd->>'signature'=md5(preview::text),'Review current prices before issuing.','P4009','PRICE_CHANGED');
 PERFORM operation_require(tender IN ('Cash','Card','Transfer','UPI') OR (p IS NOT NULL AND tender='Invoice'),
   'Record a confirmed settlement for walk-in sales.');
 PERFORM operation_require(NOT EXISTS(SELECT FROM checkout_candidates(t,b,p) m JOIN clinic_entries i ON i.id=m.invoice AND i.tenant_id=t
   JOIN clinic_entries e ON e.id=m.origin AND e.tenant_id=t AND e.visit_id=i.visit_id
   WHERE m.source IN (SELECT jsonb_array_elements_text(picks))),'Reconcile the matching invoice on this visit before checkout.');
 INSERT INTO clinic_entries(tenant_id,kind,state,label,branch,patient,provider,amount,currency,detail,actor)
 VALUES(t,'invoice','quoted','Checkout',b,p,doc,total,bill.currency,bill.detail,u) RETURNING id INTO bill.id;
 PERFORM hospital_command(t,u,'invoice',jsonb_build_object('id',bill.id,'version',1,'move','issued'));
 SELECT * INTO STRICT bill FROM clinic_entries e WHERE e.tenant_id=t AND e.id=bill.id;
 FOR item IN SELECT value FROM jsonb_array_elements(refs) LOOP
  n:=n+1;
  PERFORM operation_log(t,b,u,'allocated',(item->>'origin')::uuid,bill.id,item||jsonb_build_object('line',n),item->>'source');
  IF item->>'category'='treatment' THEN
   UPDATE clinic_entries SET state='quoted',detail=detail||jsonb_build_object('invoice',bill.id)
    WHERE tenant_id=t AND id=(item->>'origin')::uuid AND kind='treatment' AND state='performed';
  END IF;
 END LOOP;
 FOR item IN SELECT value FROM jsonb_array_elements(stock) LOOP
  n:=n+1;
  -- A cashier can only issue mapped retail batches in a reviewed checkout.
  -- Ordinary inventory endpoints retain their existing write restrictions.
  INSERT INTO clinic_entries(tenant_id,kind,state,label,branch,ref,quantity,currency,detail,actor)
  VALUES(t,'movement','posted',bill.label||' sale',b,(item->>'lot')::uuid,(item->>'qty')::numeric,bill.currency,
   jsonb_build_object('branch',b,'method','Issue','name',bill.label||' sale','ref',item->>'lot',
    'product',item->>'product','quantity',item->>'qty','invoice',bill.id),u) RETURNING id INTO movement;
  PERFORM operation_log(t,b,u,'sale',movement,bill.id,item||jsonb_build_object('line',n));
 END LOOP;
 IF tender<>'Invoice' THEN
  paid:=operation_new(t,u,'payment',jsonb_build_object('ref',bill.id,'amount',total,'method',tender,'name',receipt));
 END IF;
 RETURN preview||jsonb_build_object('id',bill.id,'label',bill.label,'payment',paid,'method',tender,'reference',receipt);
END $$;

-- Quarantining an already billed dispense automatically proposes a credit.
-- The cashier confirms the actual refund. Never send money from a trigger.
CREATE FUNCTION checkout_propose_credit() RETURNS trigger LANGUAGE plpgsql AS $$
DECLARE a operation_events; inv clinic_entries; part jsonb; credited numeric; units numeric; amount_due numeric; precision_digits int;
BEGIN
 SELECT * INTO a FROM operation_events WHERE tenant_id=NEW.tenant_id AND branch=NEW.branch
  AND kind='allocated' AND token=NEW.ref::text AND data->>'category'='dispense';
 IF NOT FOUND THEN RETURN NEW; END IF;
 SELECT * INTO inv FROM clinic_entries WHERE tenant_id=NEW.tenant_id AND branch=NEW.branch AND id=a.link
  AND kind='invoice' AND state IN ('issued','partial','paid') FOR UPDATE;
 IF NOT FOUND THEN RETURN NEW; END IF;
 IF a.data?'line' THEN
  part:=inv.detail->'lines'->((a.data->>'line')::int-1);
 ELSE
  -- Prior checkout versions wrote the allocations in source order.
  SELECT inv.detail->'lines'->(count(*)::int) INTO part FROM operation_events x WHERE x.tenant_id=NEW.tenant_id
   AND x.branch=NEW.branch AND x.kind='allocated' AND x.link=a.link AND x.token<a.token;
 END IF;
 units:=(a.data->>'units')::numeric;
 IF (part->>'tariff') IS DISTINCT FROM (a.data->>'tariff') OR (part->>'qty')::numeric IS DISTINCT FROM units THEN RETURN NEW; END IF;
 SELECT coalesce(sum((data->>'quantity')::numeric),0) INTO credited FROM operation_events
  WHERE tenant_id=NEW.tenant_id AND branch=NEW.branch AND kind='creditDue' AND link=a.id;
 PERFORM operation_require(credited+NEW.quantity<=units,'Returned quantity exceeds invoiced units.');
 precision_digits:=clinic_digits(inv.currency);
 amount_due:=round((part->>'total')::numeric*(credited+NEW.quantity)/units,precision_digits)
    -round((part->>'total')::numeric*credited/units,precision_digits);
 IF amount_due>0 THEN
  PERFORM operation_log(NEW.tenant_id,NEW.branch,NEW.actor,'creditDue',NEW.id,a.id,
    jsonb_build_object('invoice',inv.id,'quantity',NEW.quantity,'name',part->>'name','amount',amount_due,
     'doctor',coalesce((part->>'clinician')::uuid,inv.provider),
     'tax',round((part->>'tax')::numeric*(credited+NEW.quantity)/units,precision_digits)
        -round((part->>'tax')::numeric*credited/units,precision_digits),
     'commission',round((part->>'commission')::numeric*(credited+NEW.quantity)/units,precision_digits)
        -round((part->>'commission')::numeric*credited/units,precision_digits)),NEW.id::text);
 END IF;
 RETURN NEW;
END $$;
CREATE TRIGGER propose_billed_return AFTER INSERT ON clinic_entries FOR EACH ROW
 WHEN (NEW.kind='return') EXECUTE FUNCTION checkout_propose_credit();

-- Terminal requests reserve a single owner balance. No payment is booked
-- until the authenticated terminal reports a matching confirmed capture.
CREATE VIEW checkout_open_terminal WITH(security_invoker=true) AS
 SELECT x.*,l.data->>'digest' lease_digest FROM operation_events x
 LEFT JOIN operation_events l ON l.tenant_id=x.tenant_id AND l.branch=x.branch AND l.kind='terminalTaken' AND l.subject=x.id
 WHERE x.kind='terminal' AND NOT EXISTS(SELECT FROM operation_events z WHERE z.tenant_id=x.tenant_id
  AND z.branch=x.branch AND z.kind='terminalDone' AND z.subject=x.id);

CREATE FUNCTION checkout_reserve_payment() RETURNS trigger LANGUAGE plpgsql AS $$
DECLARE bill_id uuid;
BEGIN
 IF TG_TABLE_NAME='exchange_jobs' THEN bill_id:=NEW.source_id; ELSE bill_id:=NEW.ref; END IF;
 PERFORM clinic_require(NOT EXISTS(SELECT FROM checkout_open_terminal x WHERE x.tenant_id=NEW.tenant_id
  AND x.branch=NEW.branch AND x.subject=bill_id AND x.id::text IS DISTINCT FROM current_setting('app.terminal_intent',true)),
  'A terminal payment is pending. Reconcile it before collecting again.','P4009','TERMINAL_PENDING');
 RETURN NEW;
END $$;
CREATE TRIGGER guarded_terminal BEFORE INSERT ON clinic_entries FOR EACH ROW WHEN (NEW.kind='payment')
 EXECUTE FUNCTION checkout_reserve_payment();
CREATE TRIGGER guarded_terminal BEFORE INSERT OR UPDATE OF state ON exchange_jobs FOR EACH ROW
 WHEN (NEW.kind='payment' AND NEW.state IN ('queued','working','ready'))
 EXECUTE FUNCTION checkout_reserve_payment();

CREATE FUNCTION checkout_terminal(t uuid,b uuid,c jsonb,trace uuid) RETURNS jsonb LANGUAGE plpgsql AS $$
DECLARE op text:=c->>'action'; intent operation_events; lease uuid; digest text; result jsonb; payment uuid;
 ref text:=btrim(c->>'reference'); employee uuid;
BEGIN
 PERFORM clinic_lock(t);
 PERFORM set_config('app.request_id',trace::text,true);
 IF op='take' THEN
  SELECT x.* INTO intent FROM operation_events x JOIN checkout_open_terminal q ON q.id=x.id AND q.lease_digest IS NULL
   JOIN clinic_entries i ON i.tenant_id=t AND i.id=x.subject AND i.branch=b AND i.version=(x.data->>'version')::bigint
   JOIN animals a ON a.tenant_id=t AND i.patient=a.id AND a.owner_id::text=i.detail->>'owner'
   WHERE x.tenant_id=t AND x.branch=b ORDER BY x.created,x.id LIMIT 1;
  IF NOT FOUND THEN RETURN '{"state":"empty"}'; END IF;
 ELSE
  SELECT x.* INTO intent FROM operation_events x WHERE x.tenant_id=t AND x.branch=b AND x.kind='terminal' AND x.id=(c->>'intent')::uuid;
  PERFORM clinic_require(FOUND AND op IN ('captured','declined'),'Terminal intent unavailable.','P4004','TERMINAL_UNKNOWN');
 END IF;
 employee:=intent.actor;
 PERFORM clinic_require(desk_guard(t,b,employee) IN ('billing','admin'),'Cashier inactive or reassigned.','P4003','TERMINAL_ACCESS');
 PERFORM set_config('app.actor_id',employee::text,true);
 IF op='take' THEN
  lease:=gen_random_uuid();
  digest:=encode(sha256(convert_to(lease::text,'UTF8')),'hex');
  PERFORM operation_log(t,b,employee,'terminalTaken',intent.id,NULL,jsonb_build_object('digest',digest),intent.id::text);
  result:=jsonb_build_object('state','taken','intent',intent.id,'lease',lease,'amountMinor',intent.data->'amountMinor','currency',intent.data->'currency');
 ELSE
  digest:=encode(sha256(convert_to(c->>'lease','UTF8')),'hex');
  PERFORM clinic_require(EXISTS(SELECT FROM operation_events y WHERE y.tenant_id=t AND y.branch=b AND y.kind='terminalTaken'
    AND y.subject=intent.id AND y.data->>'digest'=digest),'Invalid terminal callback.','P4003','TERMINAL_LEASE');
  PERFORM operation_require(length(ref) BETWEEN 1 AND 120 AND c->'amountMinor'=intent.data->'amountMinor'
    AND c->>'currency'=intent.data->>'currency','Verify terminal reference, currency and amount.');
  SELECT data INTO result FROM operation_events z WHERE z.tenant_id=t AND z.branch=b AND z.kind='terminalDone' AND z.subject=intent.id;
  IF FOUND THEN
   PERFORM clinic_require(result->>'state'=op AND result->>'reference'=ref,'Conflicting terminal result.','P4009','TERMINAL_CONFLICT');
   RETURN result;
  END IF;
  IF op='captured' THEN
   PERFORM clinic_require(NOT EXISTS(SELECT FROM operation_events z WHERE z.tenant_id=t AND z.branch=b
    AND z.kind='terminalDone' AND z.data->>'state'='captured' AND z.data->>'reference'=ref),
    'This terminal reference has already been used.','P4009','TERMINAL_REFERENCE');
   PERFORM clinic_require(EXISTS(SELECT FROM clinic_entries i JOIN animals a ON a.tenant_id=t AND a.id=i.patient AND a.owner_id::text=i.detail->>'owner'
     JOIN desk_balances z ON z.tenant_id=t AND z.id=i.id
     WHERE i.tenant_id=t AND i.branch=b AND i.id=intent.subject AND i.version=(intent.data->>'version')::bigint
      AND z.owner_due=(intent.data->>'amount')::numeric AND i.currency=intent.data->>'currency'),
     'Check the changed invoice before recording this capture.','P4009','TERMINAL_REVIEW');
   PERFORM set_config('app.terminal_intent',intent.id::text,true);
   payment:=operation_new(t,employee,'payment',jsonb_build_object('ref',intent.subject,'amount',intent.data->>'amount','method','Card','name',ref));
   PERFORM set_config('app.terminal_intent','',true);
  END IF;
  result:=jsonb_build_object('state',op,'intent',intent.id,'reference',ref,'payment',payment);
  PERFORM operation_log(t,b,employee,'terminalDone',intent.id,payment,result,intent.id::text);
 END IF;
 INSERT INTO audit_events(tenant_id,actor,action,entity_type,entity_id,summary,request_id)
  VALUES(t,'Card terminal','terminal.'||op,'terminal',intent.id::text,'Terminal event received',trace);
 INSERT INTO outbox(tenant_id,event_type,payload) VALUES(t,'terminal.'||op,jsonb_build_object('id',intent.id));
 PERFORM pg_notify('vet_changes',t::text);
 RETURN result;
END $$;

CREATE FUNCTION checkout_v2_command(t uuid,b uuid,u uuid,c jsonb) RETURNS jsonb LANGUAGE plpgsql AS $$
DECLARE action_name text:=c->>'action'; p uuid:=(c->>'patient')::uuid; reason text:=btrim(c->>'reason');
 matched record; link_id uuid; invoice_id uuid; row_id uuid; src record; bill clinic_entries; proposal operation_events;
BEGIN
 PERFORM clinic_lock(t);
 PERFORM clinic_require(desk_guard(t,b,u) IN ('admin','billing'),'Billing access required.','P4003','SALE_FORBIDDEN');
 PERFORM set_config('app.actor_id',u::text,true);
 IF action_name='checkout' THEN RETURN operation_checkout(t,b,u,c); END IF;
 IF action_name='terminal' THEN
  INSERT INTO operation_events(tenant_id,branch,actor,kind,subject,data)
   SELECT t,b,u,'terminal',i.id,jsonb_build_object('version',i.version,'amount',z.owner_due,'currency',i.currency,
    'amountMinor',round(z.owner_due*power(10::numeric,clinic_digits(i.currency)))::bigint)
   FROM clinic_entries i JOIN desk_balances z ON z.tenant_id=t AND z.id=i.id
   JOIN animals a ON a.tenant_id=t AND a.id=i.patient AND a.owner_id::text=i.detail->>'owner'
   WHERE i.tenant_id=t AND i.id=(c->>'invoice')::uuid AND i.branch=b AND i.version=(c->>'version')::bigint AND z.owner_due>0
    AND NOT EXISTS(SELECT FROM checkout_open_terminal x WHERE x.tenant_id=t AND x.branch=b AND x.subject=i.id)
    AND NOT EXISTS(SELECT FROM exchange_jobs x WHERE x.tenant_id=t AND x.source_id=i.id AND x.kind='payment'
     AND x.state IN ('queued','working','ready','uncertain'))
   RETURNING id INTO link_id;
  PERFORM clinic_require(FOUND,'Check pending payment requests, ownership and invoice balance.','P4009','TERMINAL_PENDING');
  RETURN jsonb_build_object('id',link_id,'state','queued');
 ELSIF action_name='cancelTerminal' THEN
  SELECT x.id INTO link_id FROM checkout_open_terminal x WHERE x.tenant_id=t AND x.branch=b AND x.id=(c->>'intent')::uuid
   AND x.lease_digest IS NULL;
  PERFORM clinic_require(FOUND,'Reconcile with the terminal for an in-flight request.','P4009','TERMINAL_TAKEN');
  row_id:=operation_log(t,b,u,'terminalDone',link_id,NULL,'{"state":"cancelled"}',link_id::text);
  RETURN jsonb_build_object('id',row_id,'state','cancelled');
 END IF;
 PERFORM operation_require(length(reason) BETWEEN 2 AND 300,'Give the reason for this decision.');
 IF action_name IN ('match','unrelated') THEN
  PERFORM operation_require(operation_patient(t,b,u,p),'Select a patient.');
  SELECT * INTO matched FROM checkout_candidates(t,b,p) m WHERE m.source=c->>'source'
    AND m.invoice=(c->>'invoice')::uuid AND m.version=(c->>'version')::bigint AND m.line_no=(c->>'line')::int;
  PERFORM clinic_require(FOUND,'Review the invoice and charge again.','P4009','MATCH_CHANGED');
  IF action_name='match' THEN
   SELECT * INTO STRICT src FROM operation_charges(t,b,p) WHERE source=matched.source;
   link_id:=operation_log(t,b,u,'allocated',matched.origin,matched.invoice,
    to_jsonb(src)||jsonb_build_object('line',matched.line_no,'reason',reason,'resolution','legacy'),matched.source);
   IF matched.category='treatment' THEN
    UPDATE clinic_entries SET state='quoted',detail=detail||jsonb_build_object('invoice',matched.invoice)
     WHERE tenant_id=t AND branch=b AND id=matched.origin AND kind='treatment' AND state='performed';
   END IF;
  ELSE
   link_id:=operation_log(t,b,u,'unrelated',matched.origin,matched.invoice,jsonb_build_object('reason',reason),
    matched.invoice::text||'/'||matched.line_no||'/'||matched.source);
  END IF;
  RETURN jsonb_build_object('id',link_id,'invoice',matched.bill);
 ELSIF action_name='refund' THEN
  SELECT * INTO proposal FROM operation_events WHERE tenant_id=t AND branch=b AND kind='creditDue' AND id=(c->>'proposal')::uuid;
  PERFORM clinic_require(FOUND AND NOT EXISTS(SELECT FROM operation_events x WHERE x.tenant_id=t AND x.branch=b AND x.kind='creditPaid' AND x.subject=proposal.id),
   'This return is unavailable or already credited.','P4009','CREDIT_CHANGED');
  invoice_id:=(proposal.data->>'invoice')::uuid;
  SELECT * INTO bill FROM clinic_entries WHERE tenant_id=t AND branch=b AND kind='invoice' AND id=invoice_id AND state='paid' FOR UPDATE;
  PERFORM clinic_require(FOUND AND bill.version=(c->>'version')::bigint AND EXISTS(SELECT FROM clinic_entries e WHERE e.tenant_id=t
   AND e.branch=b AND e.id=(c->>'payment')::uuid AND e.kind='payment' AND e.ref=bill.id AND e.detail->>'method' IN ('Cash','Card','Transfer','UPI'))
   AND NOT EXISTS(SELECT FROM clinic_entries r JOIN clinic_entries pmt ON pmt.tenant_id=t AND pmt.id=r.ref
    WHERE r.tenant_id=t AND r.kind='refund' AND pmt.ref=bill.id AND NOT EXISTS(SELECT FROM operation_events o
     WHERE o.tenant_id=t AND o.branch=b AND o.kind='creditPaid' AND o.link=r.id)),
   'Check payment, existing manual credits, bill version and payer.','P4009','REVIEW_CREDIT');
  PERFORM set_config('app.checkout_credit',proposal.id::text,true);
  row_id:=operation_new(t,u,'refund',jsonb_build_object('ref',c->>'payment','reason',reason,'amount',proposal.data->'amount','name',c->>'reference'));
  PERFORM set_config('app.checkout_credit','',true);
  PERFORM operation_log(t,b,u,'creditPaid',proposal.id,row_id,jsonb_build_object('invoice',bill.id),proposal.id::text);
  RETURN jsonb_build_object('id',row_id,'invoice',bill.label,'total',proposal.data->>'amount','currency',bill.currency);
 END IF;
 PERFORM operation_require(false,'Choose a checkout action.');
END $$;

CREATE FUNCTION checkout_v2_rows(t uuid,b uuid,u uuid,c jsonb) RETURNS SETOF jsonb LANGUAGE plpgsql AS $$
DECLARE section text:=c->>'action'; p uuid:=(c->>'patient')::uuid; result jsonb;
BEGIN
 PERFORM clinic_require(desk_guard(t,b,u) IN ('admin','billing'),'Billing access required.','P4003','SALE_FORBIDDEN');
 IF section='preview' THEN
  result:=operation_checkout(t,b,u,c);
  RETURN NEXT result||jsonb_build_object('signature',md5(result::text));
 ELSIF section='retail' THEN
  RETURN QUERY SELECT jsonb_build_object('id',s.lot,'name',s.product_name,'lot',s.batch,'code',s.sku,'expiry',s.expiry,'available',s.available)
   FROM checkout_stock(t,b) s JOIN master_entries m ON m.tenant_id=t AND m.id=s.tariff AND m.active
   WHERE s.tariff IS NOT NULL ORDER BY s.expiry,s.batch,s.lot;
 ELSIF section='reconcile' THEN
  PERFORM operation_require(operation_patient(t,b,u,p),'Select a branch patient.');
  RETURN QUERY SELECT to_jsonb(m) FROM checkout_candidates(t,b,p) m ORDER BY m.issued DESC,m.invoice,m.line_no,m.source;
 ELSIF section='credits' THEN
  RETURN QUERY SELECT jsonb_build_object('id',o.id,'invoice',i.label,'version',i.version,'state',i.state,'total',o.data->>'amount',
    'currency',i.currency,'name',o.data->>'name','quantity',o.data->>'quantity','date',o.created,
    'payments',(SELECT coalesce(jsonb_agg(jsonb_build_object('id',x.id,'label',x.label,'method',x.detail->>'method')),'[]') FROM clinic_entries x
     WHERE x.tenant_id=t AND x.branch=b AND x.ref=i.id AND x.kind='payment' AND x.detail->>'method' IN ('Cash','Card','Transfer','UPI')
      AND x.amount-coalesce((SELECT sum(r.amount) FROM clinic_entries r WHERE r.tenant_id=t AND r.ref=x.id AND r.kind='refund'),0)>=(o.data->>'amount')::numeric))
   FROM operation_events o JOIN clinic_entries i ON i.tenant_id=t AND i.branch=b AND i.id=(o.data->>'invoice')::uuid AND i.kind='invoice'
   WHERE o.tenant_id=t AND o.branch=b AND o.kind='creditDue'
    AND NOT EXISTS(SELECT FROM operation_events x WHERE x.tenant_id=t AND x.branch=b AND x.kind='creditPaid' AND x.subject=o.id)
   ORDER BY o.created,o.id;
 ELSIF section='terminal' THEN
  RETURN QUERY SELECT jsonb_build_object('id',i.id,'label',i.label,'version',i.version,'currency',i.currency,
    'total',z.owner_due,'intent',x.id,'taken',x.lease_digest IS NOT NULL)
   FROM clinic_entries i JOIN desk_balances z ON z.tenant_id=t AND z.id=i.id
   LEFT JOIN checkout_open_terminal x ON x.tenant_id=t AND x.branch=b AND x.subject=i.id
   WHERE i.tenant_id=t AND i.branch=b AND z.owner_due>0 ORDER BY i.created DESC,i.id;
 ELSIF section='walkins' THEN
  RETURN QUERY SELECT jsonb_build_object('id',i.id,'label',i.label,'total',i.amount,'state',i.state,'date',i.created,'currency',i.currency,
   'lines',i.detail->'lines','payment',e.label,'method',e.detail->>'method') FROM clinic_entries i
   JOIN clinic_entries e ON e.tenant_id=t AND e.ref=i.id AND e.kind='payment'
   WHERE i.tenant_id=t AND i.branch=b AND i.kind='invoice' AND i.patient IS NULL AND i.state IN ('paid','refunded') ORDER BY i.created DESC,i.id;
 ELSE
  PERFORM operation_require(false,'Choose a cashier view.');
 END IF;
END $$;
