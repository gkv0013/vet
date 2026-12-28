-- A split refund still uses the original receipt, tax and commission posting rules.
-- Slice amounts are weighted cumulatively so the last leg absorbs rounding.
CREATE FUNCTION settlement_credit(t uuid,b uuid,u uuid,c jsonb) RETURNS uuid LANGUAGE plpgsql AS $$
DECLARE proposal operation_events; bill clinic_entries; receipt clinic_entries; leg jsonb; next_amount numeric;
 total numeric; tax numeric; commission numeric; n int; running numeric:=0; leg_index int:=0;
 reason text:=btrim(c->>'reason'); reference_text text:=btrim(c->>'reference'); slice_id uuid; refund_id uuid; result_id uuid;
BEGIN
 SELECT * INTO proposal FROM operation_events WHERE tenant_id=t AND branch=b AND kind='creditDue' AND id=(c->>'id')::uuid;
 PERFORM clinic_require(FOUND AND NOT EXISTS(SELECT FROM operation_events WHERE tenant_id=t AND branch=b
  AND kind='creditPaid' AND subject=proposal.id),'Credit already settled or unavailable.','P4009','CREDIT_CHANGED');
 SELECT * INTO bill FROM clinic_entries WHERE tenant_id=t AND branch=b AND kind='invoice'
  AND id=(proposal.data->>'invoice')::uuid AND state='paid' FOR UPDATE;
 PERFORM clinic_require(FOUND AND bill.version=(c->>'version')::bigint AND NOT EXISTS(
   SELECT FROM clinic_entries r JOIN clinic_entries p ON p.tenant_id=t AND p.id=r.ref
   WHERE r.tenant_id=t AND r.kind='refund' AND p.ref=bill.id AND NOT EXISTS(
   SELECT FROM operation_events o WHERE o.tenant_id=t AND o.branch=b AND o.kind='creditPaid' AND o.link=r.id)),
   'Check the invoice version and any manual refunds.','P4009','REVIEW_CREDIT');
 PERFORM operation_require(length(reason) BETWEEN 2 AND 300 AND jsonb_array_length(c->'legs') BETWEEN 2 AND 30
  AND (SELECT count(DISTINCT (x->>'payment')::uuid) FROM jsonb_array_elements(c->'legs') x)=jsonb_array_length(c->'legs'),
  'Provide a reason and 2 to 30 different receipt allocations.');
 total:=(proposal.data->>'amount')::numeric;
 tax:=(proposal.data->>'tax')::numeric;
 commission:=(proposal.data->>'commission')::numeric;
 n:=clinic_digits(bill.currency);
 FOR leg IN SELECT * FROM jsonb_array_elements(c->'legs') LOOP
  leg_index:=leg_index+1;
  next_amount:=running+accounting_amount(leg->>'amount',bill.currency);
  SELECT * INTO receipt FROM clinic_entries WHERE tenant_id=t AND branch=b AND id=(leg->>'payment')::uuid
   AND kind='payment' AND ref=bill.id AND state='posted' AND detail->>'method' IN ('Cash','Card','Transfer','UPI');
  PERFORM operation_require(FOUND AND next_amount<=total,'Check receipts and the total to refund.');
  -- Keep the original quantity on the original proposal alone. The slice has
  -- no stock allocation link and closes in this transaction.
  slice_id:=operation_log(t,b,u,'creditDue',proposal.subject,NULL,proposal.data||jsonb_build_object(
   'splitOf',proposal.id,'quantity',0,'amount',next_amount-running,
   'tax',round(tax*next_amount/total,n)-round(tax*running/total,n),
   'commission',round(commission*next_amount/total,n)-round(commission*running/total,n)));
  PERFORM set_config('app.checkout_credit',slice_id::text,true);
  refund_id:=operation_new(t,u,'refund',jsonb_build_object('ref',receipt.id,'amount',next_amount-running,
   'reason',reason,'name',reference_text||'/'||leg_index));
  PERFORM set_config('app.checkout_credit','',true);
  PERFORM operation_log(t,b,u,'creditPaid',slice_id,refund_id,jsonb_build_object('invoice',bill.id,'splitOf',proposal.id),slice_id::text);
  running:=next_amount;
 END LOOP;
 PERFORM operation_require(running=total,'Allocations must equal the approved return credit.');
 -- The parent is a completion marker. Only the paid slices are included in
 -- the invoice amounts summed by clinic_bill when processing later credits.
 result_id:=operation_log(t,b,u,'creditPaid',proposal.id,NULL,jsonb_build_object('split',true,'reference',reference_text,
  'amount',total,'currency',bill.currency,'parts',leg_index,'reason',reason),proposal.id::text);
 RETURN result_id;
END $$;

CREATE FUNCTION settlement_transfer(t uuid,b uuid,u uuid,c jsonb) RETURNS uuid LANGUAGE plpgsql AS $$
DECLARE dst uuid:=(c->>'destination')::uuid; src_cur text:=clinic_currency(t,b); dst_cur text:=clinic_currency(t,dst);
 amount_out numeric; amount_in numeric; rate numeric; source_ac uuid:=(c->>'account')::uuid;
 dest_ac uuid:=(c->>'destinationAccount')::uuid; ref_text text:=btrim(c->>'reference'); e clinic_entries; source_id uuid;
BEGIN
 PERFORM clinic_require(dst<>b AND desk_guard(t,dst,u)='admin' AND desk_guard(t,b,u)='admin',
  'Access to both branches is required.','P4003','TRANSFER_FORBIDDEN');
 PERFORM operation_require(src_cur<>dst_cur AND (now() AT TIME ZONE desk_zone(t,b))::date=(now() AT TIME ZONE desk_zone(t,dst))::date
  AND c->>'rate' ~ '^[0-9]{1,9}([.][0-9]{1,12})?$','Use different currencies on the same business day and enter the confirmed rate.');
 PERFORM operation_require(EXISTS(SELECT FROM operation_events WHERE tenant_id=t AND branch=b AND kind='account'
   AND id=source_ac AND data->>'currency'=src_cur) AND EXISTS(SELECT FROM operation_events WHERE tenant_id=t AND branch=dst
   AND kind='account' AND id=dest_ac AND data->>'currency'=dst_cur),'Select the local bank account in each branch.');
 amount_out:=accounting_amount(c->>'amount',src_cur);
 amount_in:=accounting_amount(c->>'received',dst_cur);
 rate:=(c->>'rate')::numeric;
 PERFORM operation_require(rate>0 AND round(amount_out*rate,clinic_digits(dst_cur))=amount_in,
   'Received amount must equal sent amount multiplied by the rate. Exclude fees.');
 INSERT INTO clinic_entries(tenant_id,branch,kind,state,label,actor,amount,currency,detail)
  VALUES(t,b,'financePayment','posted',ref_text,u,amount_out,src_cur,
   jsonb_build_object('purpose','interbranch','account',source_ac,'rate',rate)) RETURNING * INTO e;
 PERFORM clinic_post(e,'Interbranch receivable','Bank',amount_out);
 source_id:=e.id;
 PERFORM operation_log(t,b,u,'bankAssignment',e.id,source_ac,jsonb_build_object('reference',ref_text));
 INSERT INTO clinic_entries(tenant_id,branch,kind,state,label,actor,amount,currency,detail)
  VALUES(t,dst,'financeReceipt','posted',ref_text,u,amount_in,dst_cur,
   jsonb_build_object('purpose','interbranch','account',dest_ac,'source',source_id,'rate',rate)) RETURNING * INTO e;
 PERFORM clinic_post(e,'Bank','Interbranch payable',amount_in);
 PERFORM operation_log(t,dst,u,'bankAssignment',e.id,dest_ac,jsonb_build_object('reference',ref_text));
 PERFORM operation_log(t,b,u,'interbranch',source_id,e.id,jsonb_build_object('reference',ref_text,'destination',dst,
   'amount',amount_out,'currency',src_cur,'received',amount_in,'receivedCurrency',dst_cur,'rate',rate),lower(ref_text));
 RETURN source_id;
END $$;

-- Preserve the translated difference when paired legs have different currencies.
-- If a closing rate is missing, show the unresolved accounts without elimination.
CREATE OR REPLACE FUNCTION operation_report(t uuid,b uuid,u uuid,c jsonb) RETURNS SETOF jsonb LANGUAGE plpgsql STABLE AS $$
BEGIN
 IF c->>'action'<>'consolidate' THEN RETURN QUERY SELECT * FROM operation_report_v29(t,b,u,c); RETURN; END IF;
 RETURN QUERY WITH rows AS MATERIALIZED (SELECT x FROM operation_report_v29(t,b,u,c) x),
 transfer AS (SELECT count(*)=2 AND bool_and(x->>'missing'='') ready,
  sum((x->>'debit')::numeric-(x->>'credit')::numeric) net,sum((x->>'closing')::numeric) balance
  FROM rows WHERE x->>'account' IN ('Interbranch receivable','Interbranch payable'))
 SELECT CASE WHEN ready AND x->>'account' IN ('Interbranch receivable','Interbranch payable')
  THEN x||jsonb_build_object('eliminatedDebit',x->'debit','eliminatedCredit',x->'credit','eliminatedClosing',x->'closing',
   'debit',0,'credit',0,'closing',0) ELSE x END FROM rows CROSS JOIN transfer
 UNION ALL SELECT jsonb_build_object('account','Interbranch translation difference','currency',clinic_currency(t,t),
  'debit',greatest(net,0),'credit',greatest(-net,0),'closing',balance,'missing','')
  FROM transfer WHERE ready AND (net<>0 OR balance<>0);
END $$;

CREATE VIEW settlement_queue WITH (security_invoker=true) AS
 SELECT q.tenant_id,q.branch,q.id,q.actor,q.subject,q.link,q.data,q.created,
  l.id AS lease,r.data AS outcome,coalesce(r.data->>'action',CASE WHEN l.id IS NULL THEN 'queued' ELSE 'taken' END) status
 FROM operation_events q
 LEFT JOIN operation_events l ON l.tenant_id=q.tenant_id AND l.branch=q.branch AND l.kind='settlementLease' AND l.subject=q.id
 LEFT JOIN operation_events r ON r.tenant_id=q.tenant_id AND r.branch=q.branch AND r.kind='settlementResult' AND r.subject=q.id
 WHERE q.kind='settlementRequest';

CREATE FUNCTION settlement_pending_guard() RETURNS trigger LANGUAGE plpgsql AS $$
DECLARE target uuid;
BEGIN
 PERFORM clinic_lock(NEW.tenant_id);
 IF TG_TABLE_NAME='exchange_jobs' THEN target:=NEW.source_id;
 ELSIF TG_TABLE_NAME='branch_actions' THEN target:=NEW.subject;
 ELSIF NEW.kind='financePayment' THEN target:=NEW.ref;
 ELSE target:=NEW.id; END IF;
 PERFORM clinic_require(NOT EXISTS(SELECT FROM settlement_queue q WHERE q.tenant_id=NEW.tenant_id AND q.branch=NEW.branch
  AND q.subject=target AND q.outcome IS NULL AND (TG_TABLE_NAME<>'clinic_entries'
    OR q.data->>'kind'='claim' OR q.data->>'purpose'=to_jsonb(NEW)#>>'{detail,purpose}')),
  'Await settlement response before another posting.','P4009','SETTLEMENT_PENDING');
 RETURN NEW;
END $$;
CREATE TRIGGER prevent_duplicate_claim BEFORE INSERT ON exchange_jobs FOR EACH ROW
 WHEN (NEW.kind='claim') EXECUTE FUNCTION settlement_pending_guard();
CREATE TRIGGER prevent_manual_adjudication BEFORE INSERT ON branch_actions FOR EACH ROW
 WHEN (NEW.action='adjudicate') EXECUTE FUNCTION settlement_pending_guard();
CREATE TRIGGER prevent_manual_claim BEFORE UPDATE ON clinic_entries FOR EACH ROW
 WHEN (NEW.kind='claim') EXECUTE FUNCTION settlement_pending_guard();
CREATE TRIGGER prevent_manual_payment BEFORE INSERT ON clinic_entries FOR EACH ROW
 WHEN (NEW.kind='financePayment' AND NEW.ref IS NOT NULL) EXECUTE FUNCTION settlement_pending_guard();

-- A confirmed bank instruction has already moved money, even before statement matching.
CREATE FUNCTION settlement_paid_guard() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
 PERFORM clinic_require(NOT EXISTS(SELECT FROM operation_events x WHERE x.tenant_id=OLD.tenant_id AND x.branch=OLD.branch
   AND x.kind='settlementPosting' AND x.link=OLD.id),
   'A confirmed payout requires external reconciliation.','P4009','PAYMENT_SETTLED');
 RETURN NEW;
END $$;
CREATE TRIGGER protect_confirmed_payout BEFORE UPDATE OF state ON clinic_entries FOR EACH ROW
 WHEN (OLD.kind='financePayment' AND OLD.state='posted' AND NEW.state='reversed') EXECUTE FUNCTION settlement_paid_guard();

CREATE FUNCTION settlement_enqueue(t uuid,b uuid,u uuid,c jsonb) RETURNS uuid LANGUAGE plpgsql AS $$
DECLARE target uuid:=(c->>'id')::uuid; src clinic_entries; slip operation_events; acct operation_events;
 purpose text:=c->>'purpose'; meta jsonb; due numeric; reference_text text:=btrim(c->>'reference');
BEGIN
 IF c->>'action'='queueClaim' THEN
  SELECT * INTO src FROM clinic_entries WHERE tenant_id=t AND branch=b AND id=target AND kind='claim'
    AND state='authorised' AND version=(c->>'version')::bigint FOR UPDATE;
  PERFORM clinic_require(FOUND AND NOT EXISTS(SELECT FROM exchange_jobs WHERE tenant_id=t AND branch=b
    AND source_id=src.id AND source_version=src.version AND state<>'cancelled')
    AND NOT EXISTS(SELECT FROM branch_actions WHERE tenant_id=t AND branch=b AND action='adjudicate' AND subject=src.id)
    AND EXISTS(SELECT FROM desk_balances db WHERE db.tenant_id=t AND db.branch=b AND db.id=src.ref AND db.due>=src.amount),
    'Check claim status, prior exchanges and invoice balance.','P4009','CLAIM_CHANGED');
  meta:=jsonb_build_object('kind','claim','claim',src.id,'invoice',src.ref,'patient',src.patient,
   'claimNumber',src.label,'amount',src.amount);
 ELSE
  SELECT * INTO slip FROM operation_events WHERE tenant_id=t AND branch=b AND kind='payslip' AND id=target;
  PERFORM operation_require(FOUND AND purpose IN ('payNet','payDeductions','payEmployer'),'Select a payslip and liability.');
  SELECT * INTO acct FROM operation_events WHERE tenant_id=t AND branch=b AND kind='account'
   AND id=(c->>'account')::uuid AND data->>'currency'=clinic_currency(t,b);
  PERFORM operation_require(FOUND,'Choose a local-currency account.');
  due:=(slip.data->>CASE purpose WHEN 'payNet' THEN 'net' WHEN 'payEmployer' THEN 'employer' ELSE 'withheld' END)::numeric;
  SELECT * INTO src FROM clinic_entries WHERE tenant_id=t AND branch=b AND kind='payroll' AND id=slip.link AND state='posted' FOR UPDATE;
  PERFORM clinic_require(FOUND AND due>0 AND due=accounting_amount(c->>'amount',src.currency)
   AND NOT EXISTS(SELECT FROM clinic_entries WHERE tenant_id=t AND branch=b AND kind='financePayment' AND state='posted'
    AND ref=src.id AND detail->>'purpose'=purpose),'Verify the unpaid amount and posted slip.','P4009','PAY_CHANGED');
  meta:=jsonb_build_object('kind','payroll','slip',slip.id,'staff',slip.subject,'account',acct.id,
    'amount',due,'purpose',purpose,'period',slip.data->>'period','through',slip.data->>'through');
 END IF;
 PERFORM clinic_require(NOT EXISTS(SELECT FROM settlement_queue q WHERE q.tenant_id=t AND q.branch=b
  AND q.subject=src.id AND q.outcome IS NULL AND q.data->>'purpose' IS NOT DISTINCT FROM meta->>'purpose'),
  'This request is already queued.','P4009','SETTLEMENT_PENDING');
 RETURN operation_log(t,b,u,'settlementRequest',src.id,target,meta||jsonb_build_object('currency',src.currency,
   'version',src.version,'reference',reference_text),lower(reference_text));
END $$;

CREATE FUNCTION settlement_exchange(t uuid,b uuid,c jsonb,trace uuid) RETURNS jsonb LANGUAGE plpgsql AS $$
DECLARE op text:=c->>'action'; q settlement_queue; request_id uuid; lease_id uuid; ref_text text:=btrim(c->>'reference');
 result jsonb; out_doc jsonb; actual numeric; src clinic_entries; update_id uuid;
BEGIN
 PERFORM clinic_lock(t);
 IF op='take' THEN
  PERFORM operation_require(c->>'kind' IN ('claim','payroll'),'Select a provider stream.');
  SELECT x.* INTO q FROM settlement_queue x JOIN app_users a ON a.tenant_id=t AND a.id=x.actor AND a.active
   AND (a.desk_branch IS NULL OR a.desk_branch=b) AND (a.role='admin' OR (a.role='billing' AND x.data->>'kind'='claim'))
   JOIN clinic_entries s ON s.tenant_id=t AND s.branch=b AND s.id=x.subject AND s.version=(x.data->>'version')::bigint
   WHERE x.tenant_id=t AND x.branch=b AND x.status='queued' AND x.data->>'kind'=c->>'kind'
    AND (x.data->>'kind'<>'claim' OR EXISTS(SELECT FROM desk_balances db WHERE db.tenant_id=t AND db.branch=b
     AND db.id=s.ref AND db.due>=s.amount))
   ORDER BY x.created,x.id LIMIT 1;
  IF NOT FOUND THEN RETURN '{"state":"empty"}'; END IF;
  lease_id:=operation_log(t,b,q.actor,'settlementLease',q.id,NULL,'{}',q.id::text);
  result:=q.data||jsonb_build_object('state','taken','id',q.id,'lease',lease_id);
 ELSE
  SELECT * INTO q FROM settlement_queue WHERE tenant_id=t AND branch=b AND id=(c->>'id')::uuid AND lease=(c->>'lease')::uuid;
  PERFORM clinic_require(FOUND,'Request or lease not found.','P4004','NOT_FOUND');
  actual:=accounting_amount(c->>'amount',c->>'currency',true);
  PERFORM operation_require(length(ref_text) BETWEEN 2 AND 80 AND ref_text !~ '[[:cntrl:]]'
    AND c->>'currency'=q.data->>'currency' AND CASE
      WHEN op='approved' THEN q.data->>'kind'='claim' AND actual>0 AND actual<=(q.data->>'amount')::numeric
      WHEN op='paid' THEN q.data->>'kind'='payroll' AND actual=(q.data->>'amount')::numeric
      WHEN op='denied' THEN q.data->>'kind'='claim' AND actual=0
      WHEN op='failed' THEN actual=0 ELSE false END,'Check response, reference, currency and confirmed amount.');
  result:=jsonb_build_object('action',op,'reference',ref_text,'amount',actual,'currency',c->>'currency');
  IF q.outcome IS NOT NULL THEN
   PERFORM clinic_require(q.outcome=result,'A different outcome is already recorded.','P4009','OUTCOME_CHANGED');
   RETURN result;
  END IF;
  PERFORM clinic_require(desk_guard(t,b,q.actor)='admin' OR (q.data->>'kind'='claim' AND desk_guard(t,b,q.actor)='billing'),
   'Review the author before posting.','P4003','AUTHORITY_CHANGED');
  PERFORM set_config('app.actor_id',q.actor::text,true);
  SELECT * INTO src FROM clinic_entries WHERE tenant_id=t AND branch=b AND id=q.subject AND version=(q.data->>'version')::bigint FOR UPDATE;
  PERFORM clinic_require(FOUND,'Source changed. Review provider evidence.','P4009','SOURCE_CHANGED');
  -- End the reservation inside the same transaction as the canonical posting.
  request_id:=operation_log(t,b,q.actor,'settlementResult',q.id,src.id,result,(q.data->>'kind')||'/'||lower(ref_text));
  IF op='paid' THEN
   out_doc:=finance_v2_command(t,b,q.actor,jsonb_build_object('action',q.data->>'purpose','account',q.data->>'account',
    'id',q.link,'amount',actual,'confirmed',true,'reference',ref_text));
   update_id:=(out_doc->>'id')::uuid;
  ELSIF op IN ('approved','denied') THEN
   PERFORM hospital_command(t,q.actor,'claim',jsonb_build_object('id',src.id,'version',src.version,'move','submitted'));
   IF op='approved' THEN
    PERFORM service_save(t,b,q.actor,jsonb_build_object('action','adjudicate','id',src.id,'version',src.version+1,
      'note','Electronic payer response','amount',actual::text,'reference',ref_text));
   END IF;
   PERFORM hospital_command(t,q.actor,'claim',jsonb_build_object('id',src.id,'version',src.version+1,'move',op));
   update_id:=src.id;
  END IF;
  IF update_id IS NOT NULL THEN
   PERFORM operation_log(t,b,q.actor,'settlementPosting',q.id,update_id,jsonb_build_object('outcome',request_id));
  END IF;
 END IF;
 INSERT INTO audit_events(tenant_id,actor,actor_id,action,entity_type,entity_id,summary,request_id)
  VALUES(t,'Settlement service',q.actor,'settlement.'||op,'settlement',q.id::text,'Provider settlement event',trace);
 INSERT INTO outbox(tenant_id,event_type,payload) VALUES(t,'settlement.'||op,jsonb_build_object('id',q.id));
 RETURN result;
END $$;

CREATE VIEW settlement_receivables WITH (security_invoker=true) AS
 SELECT a.tenant_id,a.branch,a.id,a.version,a.label,a.amount,a.currency,a.ref AS invoice,i.label AS bill,
  d.amount approved,coalesce(s.received,0) received,d.amount-coalesce(s.received,0) remaining
 FROM clinic_entries a JOIN branch_actions d ON d.tenant_id=a.tenant_id AND d.branch=a.branch
  AND d.action='adjudicate' AND d.subject=a.id
 JOIN clinic_entries i ON i.tenant_id=a.tenant_id AND i.id=a.ref
 LEFT JOIN LATERAL (
  SELECT sum((x.data->>'amount')::numeric) AS received FROM operation_events x WHERE x.tenant_id=a.tenant_id
   AND x.branch=a.branch AND x.kind='claimReceipt' AND x.subject=a.id) s ON true
 WHERE a.kind='claim' AND a.state='approved';

CREATE FUNCTION settlements_v2_command(t uuid,b uuid,u uuid,c jsonb) RETURNS jsonb LANGUAGE plpgsql AS $$
DECLARE op text:=c->>'action'; r text; ref_text text:=btrim(c->>'reference'); result_id uuid; q settlement_queue;
 a settlement_receivables; actual numeric;
BEGIN
 PERFORM clinic_lock(t);
 r:=desk_guard(t,b,u);
 PERFORM clinic_require(r='admin' OR (r='billing' AND op IN ('splitRefund','queueClaim','collectClaim','cancelRequest')),
  'Access denied.','P4003','SETTLEMENT_FORBIDDEN');
 PERFORM set_config('app.actor_id',u::text,true);
 PERFORM operation_require(length(ref_text) BETWEEN 2 AND 70 AND ref_text !~ '[[:cntrl:]]' AND c->'confirmed'='true',
  'Confirm and provide a unique reference.');
 IF op='splitRefund' THEN result_id:=settlement_credit(t,b,u,c);
 ELSIF op='fxTransfer' THEN result_id:=settlement_transfer(t,b,u,c);
 ELSIF op IN ('queuePayout','queueClaim') THEN result_id:=settlement_enqueue(t,b,u,c);
 ELSIF op='cancelRequest' THEN
  SELECT * INTO q FROM settlement_queue WHERE tenant_id=t AND branch=b AND id=(c->>'id')::uuid AND status='queued'
    AND (r='admin' OR data->>'kind'='claim');
  PERFORM clinic_require(FOUND,'Only unclaimed requests can be cancelled.','P4009','SETTLEMENT_PENDING');
  result_id:=operation_log(t,b,u,'settlementResult',q.id,q.subject,jsonb_build_object('action','cancelled','reference',ref_text),
    'cancel/'||q.id);
 ELSIF op='collectClaim' THEN
  SELECT * INTO a FROM settlement_receivables WHERE tenant_id=t AND branch=b AND id=(c->>'id')::uuid AND version=(c->>'version')::bigint;
  PERFORM clinic_require(FOUND AND a.remaining=accounting_amount(c->>'remaining',a.currency) AND NOT EXISTS(
   SELECT FROM clinic_entries p WHERE p.tenant_id=t AND p.branch=b AND p.kind='payment' AND p.ref=a.invoice
    AND p.detail->>'method'='Insurance' AND NOT EXISTS(SELECT FROM operation_events x WHERE x.tenant_id=t AND x.branch=b
     AND x.kind='claimReceipt' AND x.link=p.id)),
   'Check prior insurance receipts and refresh this claim.','P4009','CLAIM_CHANGED');
  actual:=accounting_amount(c->>'amount',a.currency);
  PERFORM operation_require(actual<=a.remaining,'Payment exceeds the adjudicated balance.');
  result_id:=operation_new(t,u,'payment',jsonb_build_object('ref',a.invoice,'method','Insurance','amount',actual,'name',ref_text));
  PERFORM operation_log(t,b,u,'claimReceipt',a.id,result_id,jsonb_build_object('amount',actual,'reference',ref_text),result_id::text);
 ELSE PERFORM operation_require(false,'Choose a settlement action.'); END IF;
 RETURN jsonb_build_object('id',result_id);
END $$;

CREATE FUNCTION settlements_v2_rows(t uuid,b uuid,u uuid,c jsonb) RETURNS SETOF jsonb LANGUAGE plpgsql STABLE AS $$
DECLARE op text:=c->>'action'; r text:=desk_guard(t,b,u);
BEGIN
 PERFORM clinic_require(r='admin' OR (r='billing' AND op IN ('credits','claims','receivables','queue','refunds')),
  'Access denied.','P4003','SETTLEMENT_FORBIDDEN');
 IF op='credits' THEN
  RETURN QUERY SELECT jsonb_build_object('id',o.id,'invoice',i.label,'version',i.version,'total',o.data->>'amount',
    'currency',i.currency,'name',o.data->>'name','date',o.created,'payments',(
     SELECT coalesce(jsonb_agg(jsonb_build_object('id',p.id,'name',p.label,'method',p.detail->>'method','available',p.amount-a.used)
       ORDER BY p.created,p.id),'[]') FROM clinic_entries p CROSS JOIN LATERAL (
        SELECT coalesce(sum(amount),0) used FROM clinic_entries x WHERE x.tenant_id=t AND x.kind='refund' AND x.ref=p.id) a
      WHERE p.tenant_id=t AND p.branch=b AND p.ref=i.id AND p.kind='payment'
      AND p.detail->>'method' IN ('Cash','Card','Transfer','UPI') AND p.amount>a.used))
   FROM operation_events o JOIN clinic_entries i ON i.tenant_id=t AND i.branch=b AND i.id=(o.data->>'invoice')::uuid
    AND i.kind='invoice' AND i.state='paid'
   WHERE o.tenant_id=t AND o.branch=b AND o.kind='creditDue'
    AND NOT EXISTS(SELECT FROM operation_events x WHERE x.tenant_id=t AND x.branch=b AND x.kind='creditPaid' AND x.subject=o.id)
   ORDER BY o.created,o.id;
 ELSIF op='refunds' THEN
  RETURN QUERY SELECT x.data||jsonb_build_object('date',x.created,'invoice',i.label)
   FROM operation_events x JOIN operation_events y ON y.tenant_id=t AND y.id=x.subject
   JOIN clinic_entries i ON i.tenant_id=t AND i.id=(y.data->>'invoice')::uuid
   WHERE x.tenant_id=t AND x.branch=b AND x.kind='creditPaid' AND x.data?'split' ORDER BY x.created DESC,x.id;
 ELSIF op='claims' THEN
  RETURN QUERY SELECT jsonb_build_object('id',a.id,'version',a.version,'name',a.label,'invoice',i.label,
   'amount',a.amount,'currency',a.currency,'date',a.created)
   FROM clinic_entries a JOIN clinic_entries i ON i.tenant_id=t AND i.id=a.ref
   WHERE a.tenant_id=t AND a.branch=b AND a.kind='claim' AND a.state='authorised'
    AND NOT EXISTS(SELECT FROM settlement_queue q WHERE q.tenant_id=t AND q.branch=b AND q.subject=a.id AND q.outcome IS NULL)
   ORDER BY a.created DESC,a.id;
 ELSIF op='receivables' THEN
  RETURN QUERY SELECT jsonb_build_object('id',a.id,'version',a.version,'name',a.label,'invoice',a.bill,
    'approved',a.approved,'received',a.received,'remaining',a.remaining,'currency',a.currency)
   FROM settlement_receivables a WHERE a.tenant_id=t AND a.branch=b ORDER BY a.label,a.id;
 ELSIF op='queue' THEN
  RETURN QUERY SELECT jsonb_build_object('id',x.id,'date',x.created,'type',x.data->>'kind','reference',x.data->>'reference',
    'amount',x.data->>'amount','currency',x.data->>'currency','status',x.status,'result',x.outcome->>'reference')
   FROM settlement_queue x WHERE x.tenant_id=t AND x.branch=b AND (r='admin' OR x.data->>'kind'='claim') ORDER BY x.created DESC,x.id;
 ELSIF op IN ('transfers','payouts') THEN RETURN QUERY SELECT * FROM finance_v2_rows(t,b,u,c);
 ELSE PERFORM operation_require(false,'Choose a settlement view.'); END IF;
END $$;
