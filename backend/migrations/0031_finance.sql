-- Use one local calendar for selecting and reserving approved timecards.
-- Amend only the reservation predicate installed by 0013. Refuse to migrate
-- an unexpected definition rather than replacing a newer clinical workflow.
CREATE FUNCTION finance_midnight(t uuid,b uuid,d date) RETURNS timestamptz
 LANGUAGE sql STABLE AS $$ SELECT d::timestamp AT TIME ZONE desk_zone(t,b) $$;
DO $change$
DECLARE original text:=pg_get_functiondef('clinic_save_v11(uuid,uuid,text,jsonb)'::regprocedure);
 needle text:='(starts AT TIME ZONE zone)::date BETWEEN day_from AND day_to';
BEGIN
 IF cardinality(string_to_array(original,needle))<>2 THEN
  RAISE EXCEPTION 'Review clinic_save_v11 payroll reservation before upgrading';
 END IF;
 EXECUTE replace(original,needle,
   'starts>=finance_midnight(t,e.branch,day_from) AND starts<finance_midnight(t,e.branch,day_to+1)');
END $change$;

CREATE INDEX finance_timecards ON clinic_entries(tenant_id,branch,provider,starts)
 WHERE kind='timecard' AND state='approved';
CREATE INDEX finance_feed_batch ON clinic_entries(tenant_id,branch,(detail->>'batch'))
 WHERE kind='statement';

CREATE FUNCTION finance_account_cutoff(t uuid,b uuid,account_id uuid) RETURNS date LANGUAGE sql STABLE AS $$
 SELECT coalesce(max((data->>'day')::date),'-infinity'::date) FROM operation_events
 WHERE tenant_id=t AND branch=b AND kind='accountClose' AND subject=account_id
$$;

-- A bank account owns its imported statement lines, including historical
-- batches from 0027. Never infer the account by splitting an alias string.
CREATE VIEW finance_bank_lines WITH(security_invoker=true) AS
 SELECT l.tenant_id,l.branch,l.id,l.label,l.state,l.starts,l.version,l.amount,l.currency,
        f.subject account_id,(rowdata->>'original')::numeric original,(rowdata->>'rate')::numeric rate
 FROM operation_events f
 JOIN clinic_entries l ON l.tenant_id=f.tenant_id AND l.branch=f.branch AND l.kind='statement'
   AND l.detail->>'batch'=f.link::text
 CROSS JOIN LATERAL jsonb_array_elements(f.data->'lines') rowdata
 WHERE f.kind='feed' AND l.label=rowdata->>'reference';

CREATE VIEW finance_bank_book WITH(security_invoker=true) AS
 SELECT k.*,m.line,coalesce(l.starts,offset_entry.starts) statement_at,
        coalesce(a.link,l.account_id,offset_account.link) account_id,a.id assignment,
        e.label,e.kind,e.version
 FROM bank_book k JOIN clinic_entries e ON e.tenant_id=k.tenant_id AND e.id=k.source_id
 LEFT JOIN bank_matches m ON m.tenant_id=k.tenant_id AND m.branch=k.branch AND m.source_id=k.source_id
 LEFT JOIN finance_bank_lines l ON l.tenant_id=m.tenant_id AND l.id=m.line AND l.branch=m.branch
 LEFT JOIN clinic_entries offset_entry ON offset_entry.tenant_id=m.tenant_id
   AND offset_entry.id=m.line AND offset_entry.kind='reversal'
 LEFT JOIN LATERAL (
   SELECT x.link FROM operation_events x WHERE x.tenant_id=k.tenant_id AND x.branch=k.branch
    AND x.kind='bankAssignment' AND x.subject IN (offset_entry.id,offset_entry.ref)
   ORDER BY x.created DESC,x.id DESC LIMIT 1
 ) offset_account ON true
 LEFT JOIN LATERAL (
   SELECT x.id,x.link FROM operation_events x WHERE x.tenant_id=k.tenant_id AND x.branch=k.branch
     AND x.kind='bankAssignment' AND x.subject=k.source_id ORDER BY x.created DESC,x.id DESC LIMIT 1
 ) a ON true;

-- Protect the existing accounting desk too. Prior-period imports are checked
-- when the immutable batch-account link is inserted, inside the same transaction.
CREATE FUNCTION finance_guard_feed() RETURNS trigger LANGUAGE plpgsql AS $$
DECLARE d date:=finance_account_cutoff(NEW.tenant_id,NEW.branch,NEW.subject);
BEGIN
 PERFORM clinic_require(NOT EXISTS(SELECT FROM jsonb_array_elements(NEW.data->'lines') x
   WHERE (x->>'day')::date<=d),'This account has closed the statement day.','P4009','ACCOUNT_CLOSED');
 RETURN NEW;
END $$;
CREATE TRIGGER finance_feed_open BEFORE INSERT ON operation_events FOR EACH ROW
 WHEN (NEW.kind='feed') EXECUTE FUNCTION finance_guard_feed();

CREATE FUNCTION finance_guard_statement() RETURNS trigger LANGUAGE plpgsql AS $$
DECLARE account_id uuid;
BEGIN
 SELECT f.subject INTO account_id FROM operation_events f WHERE f.tenant_id=OLD.tenant_id
   AND f.branch=OLD.branch AND f.kind='feed' AND f.link::text=OLD.detail->>'batch';
 IF FOUND THEN
  PERFORM clinic_require((OLD.starts AT TIME ZONE desk_zone(OLD.tenant_id,OLD.branch))::date>
    finance_account_cutoff(OLD.tenant_id,OLD.branch,account_id),
    'This account has closed the statement day.','P4009','ACCOUNT_CLOSED');
 END IF;
 RETURN NEW;
END $$;
CREATE TRIGGER finance_statement_open BEFORE UPDATE ON clinic_entries FOR EACH ROW
 WHEN (OLD.kind='statement') EXECUTE FUNCTION finance_guard_statement();

CREATE FUNCTION finance_guard_match() RETURNS trigger LANGUAGE plpgsql AS $$
DECLARE a uuid; target uuid; d date; posted_at timestamptz; event bank_matches;
BEGIN
 IF TG_OP='DELETE' THEN event:=OLD; ELSE event:=NEW; END IF;
 SELECT f.account_id INTO target FROM finance_bank_lines f WHERE f.tenant_id=event.tenant_id
   AND f.branch=event.branch AND f.id=event.line;
 SELECT k.account_id,k.posted INTO a,posted_at FROM finance_bank_book k WHERE k.tenant_id=event.tenant_id
   AND k.branch=event.branch AND k.source_id=event.source_id;
 IF target IS NULL THEN
  -- Cleared reversal pairs must stay in one account, even if only one
  -- of their postings was explicitly assigned before the offset.
  SELECT assignment.link INTO target FROM clinic_entries r
   JOIN operation_events assignment ON assignment.tenant_id=r.tenant_id AND assignment.branch=r.branch
    AND assignment.kind='bankAssignment'
    AND assignment.subject=CASE WHEN event.source_id=r.id THEN r.ref ELSE r.id END
   WHERE r.tenant_id=event.tenant_id AND r.branch=event.branch AND r.id=event.line AND r.kind='reversal'
   ORDER BY assignment.created DESC,assignment.id DESC LIMIT 1;
  PERFORM clinic_require(a IS NULL OR target IS NULL OR target=a,
    'Assign the offset pair to one account before clearing it.','P4009','ACCOUNT_MISMATCH');
 END IF;
 IF a IS NOT NULL AND target IS DISTINCT FROM a AND EXISTS(SELECT FROM clinic_entries e
     WHERE e.tenant_id=event.tenant_id AND e.id=event.line AND e.kind='statement') THEN
  PERFORM clinic_require(false,'The posting belongs to another bank account.','P4009','ACCOUNT_MISMATCH');
 END IF;
 IF coalesce(target,a) IS NOT NULL THEN
  d:=finance_account_cutoff(event.tenant_id,event.branch,coalesce(target,a));
  PERFORM clinic_require((posted_at AT TIME ZONE desk_zone(event.tenant_id,event.branch))::date>d,
   'This account has closed the posting day.','P4009','ACCOUNT_CLOSED');
 END IF;
 RETURN event;
END $$;
CREATE TRIGGER finance_match_open BEFORE INSERT OR DELETE ON bank_matches FOR EACH ROW EXECUTE FUNCTION finance_guard_match();

CREATE FUNCTION finance_position(t uuid,b uuid,account_id uuid,until_day date) RETURNS jsonb LANGUAGE sql STABLE AS $$
 WITH boundary AS (SELECT finance_midnight(t,b,until_day+1) AS exclusive_end),
 statements AS (
  SELECT coalesce(sum(s.amount),0) local_balance,coalesce(sum(s.original),0) original,
    count(*) FILTER(WHERE s.state='open') pending
  FROM finance_bank_lines s,boundary WHERE s.tenant_id=t AND s.branch=b AND s.account_id=$3
    AND s.starts<exclusive_end AND s.state<>'void'
 ), book AS (
  SELECT coalesce(sum(k.movement) FILTER(WHERE k.posted<exclusive_end),0) booked,
   count(*) FILTER(WHERE (k.posted<exclusive_end AND (k.line IS NULL OR k.statement_at>=exclusive_end))
     OR (k.posted>=exclusive_end AND k.statement_at<exclusive_end)) pending
   FROM finance_bank_book k,boundary WHERE k.tenant_id=t AND k.branch=b AND k.account_id=$3
 )
 SELECT jsonb_build_object('day',until_day,'statement',s.local_balance,'original',s.original,'book',k.booked,
   'difference',s.local_balance-k.booked,'unmatched',s.pending+k.pending,'currency',clinic_currency(t,b))
 FROM statements s,book k
$$;

-- Payroll revisions and contribution rules are append-only. A pay period
-- spanning a rate change must be split so one rule set describes each slip.
ALTER FUNCTION operation_finance(uuid,uuid,uuid,jsonb) RENAME TO operation_finance_v27;
CREATE FUNCTION operation_finance(t uuid,b uuid,u uuid,c jsonb) RETURNS uuid LANGUAGE plpgsql AS $$
DECLARE
 k text:=c->>'action'; staff_id uuid:=(c->>'staff')::uuid; lo date:=(c->>'period')::date; hi date:=(c->>'through')::date;
 cur text:=clinic_currency(t,b); digits int:=clinic_digits(cur); base operation_events; revision operation_events;
 r operation_events; terms jsonb; rates jsonb:='[]'; basis numeric; hrs numeric; hourly numeric; bonus numeric;
 gross numeric; tax numeric; employee numeric:=0; employer numeric:=0; part numeric; cost numeric; pay uuid;
 prev text:=current_setting('app.finance_contract',true); role_name text;
BEGIN
 PERFORM clinic_lock(t);
 role_name:=desk_guard(t,b,u);
 PERFORM clinic_require(role_name='admin' OR (k='feed' AND role_name='billing'),'Access denied.','P4003','FINANCE_FORBIDDEN');
 IF k IN ('account','fx','feed','contract') THEN RETURN operation_finance_v27(t,b,u,c); END IF;
 PERFORM operation_require(k='payslip' AND isfinite(lo) AND isfinite(hi) AND lo<=hi
  AND hi<=(now() AT TIME ZONE desk_zone(t,b))::date AND EXISTS(SELECT FROM app_users
   WHERE tenant_id=t AND id=staff_id AND active AND (desk_branch IS NULL OR desk_branch=b)),
  'Select a current employee and a completed pay period.');
 SELECT * INTO base FROM operation_events WHERE tenant_id=t AND branch=b AND kind='contract' AND subject=staff_id
  AND (data->>'period')::date<=lo AND (data->>'through')::date>=hi;
 PERFORM operation_require(FOUND,'Select a period covered by one contract.');
 PERFORM clinic_require(NOT EXISTS(SELECT FROM clinic_entries e WHERE e.tenant_id=t AND e.branch=b
   AND e.kind='payroll' AND e.provider=staff_id AND e.state IN ('draft','posted')
   AND (e.detail->>'period')::date<=hi AND (e.detail->>'through')::date>=lo),
   'This employee already has a payroll draft or posting in that period.','P4009','PAYROLL_OVERLAP');
 SELECT * INTO revision FROM operation_events WHERE tenant_id=t AND branch=b AND kind='amendContract'
  AND subject=base.id AND (data->>'period')::date<=lo ORDER BY (data->>'period')::date DESC LIMIT 1;
 terms:=coalesce(revision.data,base.data);
 PERFORM operation_require(NOT EXISTS(SELECT FROM operation_events WHERE tenant_id=t AND branch=b
   AND ((kind='amendContract' AND subject=base.id) OR kind='contribution')
   AND (data->>'period')::date>lo AND (data->>'period')::date<=hi),
   'Split the period at the contract or contribution change.');
 SELECT sum(extract(epoch FROM ends-starts))/3600 INTO hrs FROM clinic_entries
  WHERE tenant_id=t AND branch=b AND provider=staff_id AND kind='timecard' AND state='approved'
   AND starts>=finance_midnight(t,b,lo) AND starts<finance_midnight(t,b,hi+1);
 PERFORM operation_require(hrs>0,'Approve time for this employee before preparing payroll.');
 hourly:=(terms->>'price')::numeric;
 bonus:=round(greatest(hrs-(terms->>'hours')::numeric,0)*hourly*((terms->>'factor')::numeric-1),digits);
 gross:=round(hrs*hourly+bonus,digits);
 tax:=round(gross*(terms->>'withhold')::numeric/100,digits);
 FOR r IN SELECT DISTINCT ON(data->>'code') * FROM operation_events
   WHERE tenant_id=t AND branch=b AND kind='contribution' AND (data->>'period')::date<=lo
   ORDER BY data->>'code',(data->>'period')::date DESC LOOP
   basis:=greatest(0,least(gross,(r.data->>'ceiling')::numeric)-(r.data->>'floor')::numeric);
   part:=round(basis*(r.data->>'employee')::numeric/100,digits);
   cost:=round(basis*(r.data->>'employer')::numeric/100,digits);
   employee:=employee+part; employer:=employer+cost;
   rates:=rates||jsonb_build_object('rule',r.id,'code',r.data->>'code','basis',basis,'employee',part,'employer',cost);
 END LOOP;
 PERFORM operation_require(tax+employee<=gross,'Deductions exceed gross pay. Review the rules.');
 PERFORM set_config('app.finance_contract',base.id::text,true);
 pay:=operation_new(t,u,'payroll',jsonb_build_object('branch',b,'provider',staff_id,'period',lo,'through',hi,
   'price',hourly,'bonus',nullif(bonus,0),'deduction',nullif(tax+employee,0)));
 PERFORM set_config('app.finance_contract',coalesce(prev,''),true);
 PERFORM clinic_require((SELECT amount=gross-tax-employee FROM clinic_entries WHERE tenant_id=t AND id=pay),
   'Reserved hours changed. Recalculate the payslip.','P4009','PAY_CHANGED');
 PERFORM operation_log(t,b,u,k,staff_id,pay,jsonb_build_object('period',lo,'through',hi,'contract',base.id,
  'revision',revision.id,'hours',round(hrs,3),'rate',hourly,'premium',bonus,'gross',gross,'tax',tax,
  'employee',employee,'employer',employer,'withheld',tax+employee,'net',gross-tax-employee,
  'currency',cur,'country',desk_country(t,b),'rules',rates,'zone',desk_zone(t,b)));
 RETURN pay;
END $$;

CREATE FUNCTION finance_require_contract() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
 IF nullif(current_setting('app.finance_contract',true),'') IS NULL THEN
  PERFORM clinic_require(NOT EXISTS(SELECT FROM operation_events WHERE tenant_id=NEW.tenant_id
   AND branch=NEW.branch AND (data->>'period')::date<=(NEW.detail->>'through')::date
   AND (kind='contribution' OR (kind='contract' AND subject=NEW.provider
     AND (data->>'through')::date>=(NEW.detail->>'period')::date))),
   'Prepare this payroll from the contract workspace.','P4009','CONTRACT_REQUIRED');
 END IF;
 RETURN NEW;
END $$;
CREATE TRIGGER finance_contract_only BEFORE INSERT ON clinic_entries FOR EACH ROW
 WHEN (NEW.kind='payroll') EXECUTE FUNCTION finance_require_contract();

-- The existing payroll move posts net wages to Payroll clearing. Add the
-- employee deductions and employer expense exactly once on the same move.
CREATE FUNCTION finance_post_deductions() RETURNS trigger LANGUAGE plpgsql AS $$
DECLARE slip operation_events; payroll clinic_entries:=NEW;
BEGIN
 SELECT * INTO slip FROM operation_events WHERE tenant_id=NEW.tenant_id AND branch=NEW.branch AND kind='payslip' AND link=NEW.id;
 IF FOUND THEN
  PERFORM clinic_post(payroll,'Wages','Payroll deductions payable',(slip.data->>'withheld')::numeric);
  PERFORM clinic_post(payroll,'Employer contributions','Employer contributions payable',(slip.data->>'employer')::numeric);
 END IF;
 RETURN NEW;
END $$;
CREATE TRIGGER finance_payroll_expense AFTER UPDATE ON clinic_entries FOR EACH ROW
 WHEN (NEW.kind='payroll' AND NEW.state='posted' AND OLD.state='draft') EXECUTE FUNCTION finance_post_deductions();

ALTER FUNCTION account_class(text) RENAME TO account_class_v19;
CREATE FUNCTION account_class(account text) RETURNS text LANGUAGE sql IMMUTABLE AS $$
 SELECT CASE WHEN account IN ('Payroll deductions payable','Employer contributions payable','Interbranch payable') THEN 'Liability'
  WHEN account IN ('Employer contributions','Realized FX loss') THEN 'Expense'
  WHEN account='Realized FX gain' THEN 'Income' WHEN account='Interbranch receivable' THEN 'Asset'
  ELSE account_class_v19(account) END
$$;

-- Reverse an erroneous payout only when the original was never settled.
-- Both sides remain in the ledger and clear together as an internal offset.
CREATE FUNCTION finance_correct_payment(t uuid,b uuid,u uuid,original_id uuid,ref text) RETURNS uuid LANGUAGE plpgsql AS $$
DECLARE source clinic_entries; opposite clinic_entries; posted clinic_journal; account_row finance_bank_book;
BEGIN
 PERFORM clinic_require(desk_guard(t,b,u)='admin','Access denied.','P4003','FINANCE_FORBIDDEN');
 PERFORM clinic_lock(t);
 SELECT * INTO source FROM clinic_entries WHERE tenant_id=t AND branch=b AND id=original_id
   AND kind IN ('financePayment','financeReceipt') AND state='posted' FOR UPDATE;
 PERFORM clinic_require(FOUND,'Refresh outstanding payments.','P4009','PAYMENT_CHANGED');
 SELECT * INTO account_row FROM finance_bank_book k WHERE k.tenant_id=t AND k.branch=b AND k.source_id=source.id;
 PERFORM clinic_require(FOUND AND account_row.line IS NULL AND account_row.account_id IS NOT NULL AND
   (account_row.posted AT TIME ZONE desk_zone(t,b))::date>greatest(bank_cutoff(t,b),
    finance_account_cutoff(t,b,account_row.account_id)),
   'A settled or closed bank movement cannot be offset.','P4009','PAYMENT_SETTLED');
 SELECT * INTO STRICT posted FROM clinic_journal WHERE tenant_id=t AND branch=b AND source_id=source.id;
 UPDATE clinic_entries SET state='reversed' WHERE tenant_id=t AND id=source.id;
 INSERT INTO clinic_entries(tenant_id,branch,kind,state,label,actor,ref,amount,currency,starts,detail)
  VALUES(t,b,'reversal','offset',ref,u,source.id,posted.amount,posted.currency,now(),
   jsonb_build_object('note','Unsettled transfer correction','account',account_row.account_id)) RETURNING * INTO opposite;
 PERFORM clinic_post(opposite,posted.credit,posted.debit,posted.amount);
 INSERT INTO bank_matches(tenant_id,branch,line,source_id) VALUES
   (t,b,opposite.id,source.id),(t,b,opposite.id,opposite.id);
 PERFORM operation_log(t,b,u,'correctPayment',source.id,opposite.id,jsonb_build_object('reference',ref),source.id::text);
 RETURN opposite.id;
END $$;

CREATE FUNCTION finance_v2_command(t uuid,b uuid,u uuid,c jsonb) RETURNS jsonb LANGUAGE plpgsql AS $$
DECLARE k text:=c->>'action'; ref text:=btrim(c->>'reference'); cur text:=clinic_currency(t,b);
 d date:=(c->>'day')::date; today date:=(now() AT TIME ZONE desk_zone(t,b))::date;
 account_id uuid:=(c->>'account')::uuid; target uuid:=(c->>'id')::uuid; acct operation_events;
 ac operation_events; x operation_events; snap jsonb; cmd jsonb; result_id uuid; role_name text;
 book finance_bank_book; line finance_bank_lines; delta numeric; amount numeric; entry clinic_entries;
 rate numeric; code text:=upper(btrim(c->>'code')); floor_amount numeric; ceiling numeric;
 other uuid:=(c->>'destination')::uuid; debit_account text;
BEGIN
 PERFORM clinic_lock(t);
 role_name:=desk_guard(t,b,u);
 PERFORM clinic_require(role_name='admin' OR (role_name='billing' AND k IN ('assign','match')),
  'Access denied.','P4003','FINANCE_FORBIDDEN');
 PERFORM set_config('app.actor_id',u::text,true);
 PERFORM operation_require(length(ref) BETWEEN 2 AND 80 AND ref !~ '[[:cntrl:]]','Provide a reference of 2 to 80 characters.');
 IF k='correctPayment' THEN
  SELECT * INTO entry FROM clinic_entries WHERE tenant_id=t AND branch=b AND id=target
    AND kind='financePayment' AND state='posted' AND version=(c->>'version')::bigint;
  PERFORM clinic_require(FOUND AND c->'confirmed'='true','Verify the transfer was never settled.','P4009','PAYMENT_CHANGED');
  IF entry.detail->>'purpose'='interbranch' THEN
   SELECT * INTO x FROM operation_events WHERE tenant_id=t AND branch=b AND kind='interbranch' AND subject=target;
   other:=(x.data->>'destination')::uuid;
   PERFORM operation_require((now() AT TIME ZONE desk_zone(t,other))::date=today,
    'Both branches must be in the same business day.');
   PERFORM finance_correct_payment(t,other,u,x.link,ref);
  END IF;
  result_id:=finance_correct_payment(t,b,u,target,ref);
 ELSIF k='amendContract' THEN
  SELECT * INTO ac FROM operation_events WHERE tenant_id=t AND branch=b AND kind='contract' AND id=target;
  PERFORM operation_require(FOUND AND d>(ac.data->>'period')::date AND d<=(ac.data->>'through')::date
   AND (c->>'hours')::numeric BETWEEN 1 AND 744 AND (c->>'factor')::numeric BETWEEN 1 AND 10
   AND (c->>'withhold')::numeric BETWEEN 0 AND 100,'Check the contract, effective date, regular hours, premium and withholding.');
  rate:=accounting_amount(c->>'price',cur);
  SELECT * INTO x FROM operation_events WHERE tenant_id=t AND branch=b AND kind=k AND subject=target
    ORDER BY (data->>'period')::date DESC LIMIT 1;
  PERFORM clinic_require(coalesce(x.id,ac.id)=(c->>'revision')::uuid AND coalesce((x.data->>'period')::date,d-1)<d
   AND NOT EXISTS(SELECT FROM clinic_entries e WHERE e.tenant_id=t AND e.branch=b AND e.kind='payroll'
    AND e.provider=ac.subject AND e.state<>'cancelled' AND (e.detail->>'through')::date>=d
    AND (e.detail->>'period')::date<=(ac.data->>'through')::date),
   'Refresh the contract. Dates already included in payroll cannot change.','P4009','REVISION_CONFLICT');
  result_id:=operation_log(t,b,u,k,ac.id,ac.subject,jsonb_build_object('period',d,'through',ac.data->>'through',
    'price',rate,'hours',(c->>'hours')::numeric,'factor',(c->>'factor')::numeric,'withhold',(c->>'withhold')::numeric,
    'previous',coalesce(x.id,ac.id),'reference',ref),lower(ref));
 ELSIF k='contribution' THEN
  floor_amount:=accounting_amount(c->>'floor',cur,true);
  ceiling:=accounting_amount(c->>'ceiling',cur);
  PERFORM operation_require(code ~ '^[A-Z0-9_-]{1,24}$' AND isfinite(d) AND floor_amount>=0 AND ceiling>floor_amount
   AND (c->>'employee')::numeric BETWEEN 0 AND 100 AND (c->>'employer')::numeric BETWEEN 0 AND 100,
   'Choose a rule code, effective date, lower and upper limits and rates.');
  PERFORM clinic_require(NOT EXISTS(SELECT FROM clinic_entries e WHERE e.tenant_id=t AND e.branch=b AND e.kind='payroll'
    AND e.state<>'cancelled' AND (e.detail->>'through')::date>=d),
   'Existing payroll covers that date. Choose a later effective date.','P4009','REVISION_CONFLICT');
  result_id:=operation_log(t,b,u,k,NULL,NULL,jsonb_build_object('period',d,'code',code,'floor',floor_amount,
   'ceiling',ceiling,'employee',(c->>'employee')::numeric,'employer',(c->>'employer')::numeric,
   'country',desk_country(t,b),'reference',ref),code||'/'||d);
 ELSE
  SELECT * INTO acct FROM operation_events WHERE tenant_id=t AND branch=b AND kind='account' AND id=account_id;
  PERFORM operation_require(FOUND,'Choose a bank account at this branch.');
  IF k='accountClose' THEN
   PERFORM clinic_require(d<today AND d>finance_account_cutoff(t,b,account_id),
    'Choose a completed day after the previous account close.','P4009','ACCOUNT_CLOSED');
   snap:=finance_position(t,b,account_id,d);
   PERFORM clinic_require((snap->>'unmatched')::int=0 AND (snap->>'difference')::numeric=0
    AND c->>'balance' ~ '^-?[0-9]{1,14}([.][0-9]{1,4})?$' AND (c->>'balance')::numeric=(snap->>'original')::numeric,
    'Match account lines and postings, then confirm the native statement balance.','P4009','ACCOUNT_UNBALANCED');
   result_id:=operation_log(t,b,u,k,account_id,NULL,snap||jsonb_build_object('reference',ref),account_id||'/'||d);
  ELSIF k IN ('assign','match','realize') THEN
   SELECT * INTO book FROM finance_bank_book z WHERE z.tenant_id=t AND z.branch=b AND z.source_id=(c->>'source')::uuid;
   PERFORM clinic_require(FOUND AND book.line IS NULL AND book.version=(c->>'version')::bigint AND
    book.assignment IS NOT DISTINCT FROM (c->>'assignment')::uuid,
    'Refresh the available bank postings.','P4009','BOOK_CHANGED');
   PERFORM clinic_require((book.posted AT TIME ZONE desk_zone(t,b))::date>greatest(bank_cutoff(t,b),
      finance_account_cutoff(t,b,account_id),finance_account_cutoff(t,b,book.account_id)),
    'This bank posting belongs to a closed period.','P4009','ACCOUNT_CLOSED');
   IF k='assign' THEN
    PERFORM operation_require(book.account_id IS DISTINCT FROM account_id,'Choose a different bank account.');
    result_id:=operation_log(t,b,u,'bankAssignment',book.source_id,account_id,jsonb_build_object('reference',ref,'previous',book.account_id));
   ELSE
    SELECT * INTO line FROM finance_bank_lines z WHERE z.tenant_id=t AND z.branch=b AND z.account_id=acct.id AND z.id=target;
    PERFORM clinic_require(FOUND AND line.state='open' AND line.version=(c->>'lineVersion')::bigint
      AND (book.account_id IS NULL OR book.account_id=acct.id),'Refresh the open statement lines.','P4009','LINE_CHANGED');
    cmd:=jsonb_build_object('action','match','id',target,'version',line.version,'currency',cur,'note',ref,'sources',jsonb_build_array(book.source_id));
    IF k='realize' THEN
     delta:=line.amount-book.movement;
     PERFORM clinic_require(NOT EXISTS(SELECT FROM clinic_entries j WHERE j.tenant_id=t AND j.branch=b
       AND j.kind='adjustment' AND j.state='posted' AND j.detail?'statement'
       AND (j.detail->>'statement'=target::text OR j.detail->>'source'=book.source_id::text)),
       'Reverse the previous FX adjustment before recalculating.','P4009','FX_ALREADY_RECORDED');
     PERFORM operation_require(acct.data->>'currency'<>cur AND delta<>0 AND sign(line.amount)=sign(book.movement)
       AND (c->>'foreignAmount')::numeric=line.original AND accounting_amount(c->>'difference',cur,true)=delta,
       'Check the signed original amount and the exact local exchange difference.');
     INSERT INTO clinic_entries(tenant_id,branch,kind,state,label,actor,amount,currency,detail)
      VALUES(t,b,'adjustment','posted',ref,u,abs(delta),cur,jsonb_build_object('note','Realized foreign exchange',
        'statement',target,'original',line.original,'rate',line.rate,'source',book.source_id)) RETURNING * INTO entry;
     IF delta>0 THEN PERFORM clinic_post(entry,'Bank','Realized FX gain',delta);
     ELSE PERFORM clinic_post(entry,'Realized FX loss','Bank',-delta); END IF;
     cmd:=cmd||jsonb_build_object('sources',jsonb_build_array(book.source_id,entry.id));
     PERFORM operation_log(t,b,u,'realize',target,entry.id,jsonb_build_object('account',account_id,'amount',delta,'reference',ref));
    END IF;
    result_id:=(accounting_save(t,b,u,cmd)->>'id')::uuid;
   END IF;
  ELSIF k IN ('payNet','payDeductions','payEmployer','interbranch') THEN
   PERFORM operation_require(acct.data->>'currency'=cur AND c->'confirmed'='true',
    'Choose a local-currency account and confirm the external transfer.');
   amount:=accounting_amount(c->>'amount',cur);
   IF k='interbranch' THEN
    PERFORM clinic_require(other<>b AND desk_guard(t,other,u)='admin' AND clinic_currency(t,other)=cur
     AND (now() AT TIME ZONE desk_zone(t,other))::date=today,
     'Choose a different authorized branch with the same currency and business day.','P4003','TRANSFER_FORBIDDEN');
    SELECT * INTO x FROM operation_events WHERE tenant_id=t AND branch=other AND kind='account'
      AND id=(c->>'destinationAccount')::uuid AND data->>'currency'=cur;
    PERFORM operation_require(FOUND,'Choose the receiving branch account.');
    debit_account:='Interbranch receivable';
   ELSE
    SELECT z.* INTO ac FROM operation_events z JOIN clinic_entries e ON e.tenant_id=t AND e.branch=b AND e.id=z.link
      WHERE z.tenant_id=t AND z.branch=b AND z.kind='payslip' AND z.id=target AND e.kind='payroll' AND e.state='posted';
    PERFORM operation_require(FOUND AND amount=(ac.data->>(CASE k WHEN 'payNet' THEN 'net' WHEN 'payDeductions' THEN 'withheld' ELSE 'employer' END))::numeric,
     'Choose a posted slip and confirm the outstanding amount exactly.');
    debit_account:=CASE k WHEN 'payNet' THEN 'Payroll clearing' WHEN 'payDeductions' THEN 'Payroll deductions payable' ELSE 'Employer contributions payable' END;
   END IF;
   INSERT INTO clinic_entries(tenant_id,branch,kind,state,label,actor,ref,amount,currency,detail)
    VALUES(t,b,'financePayment','posted',ref,u,ac.link,amount,cur,jsonb_build_object('purpose',k,'account',acct.id))
    RETURNING * INTO entry;
   PERFORM clinic_post(entry,debit_account,'Bank',amount);
   result_id:=entry.id;
   PERFORM operation_log(t,b,u,'bankAssignment',entry.id,acct.id,jsonb_build_object('reference',ref));
   IF k='interbranch' THEN
    INSERT INTO clinic_entries(tenant_id,branch,kind,state,label,actor,amount,currency,detail)
     VALUES(t,other,'financeReceipt','posted',ref,u,amount,cur,jsonb_build_object('purpose',k,'account',x.id,'source',result_id))
     RETURNING * INTO entry;
    PERFORM clinic_post(entry,'Bank','Interbranch payable',amount);
    PERFORM operation_log(t,other,u,'bankAssignment',entry.id,x.id,jsonb_build_object('reference',ref));
    PERFORM operation_log(t,b,u,k,result_id,entry.id,jsonb_build_object('reference',ref,'destination',other,'amount',amount),lower(ref));
   ELSE
    PERFORM operation_log(t,b,u,k,target,result_id,jsonb_build_object('amount',amount,'reference',ref),result_id::text);
   END IF;
  ELSE PERFORM operation_require(false,'Unknown financial action.'); END IF;
 END IF;
 RETURN jsonb_build_object('id',result_id,'action',k);
END $$;

CREATE UNIQUE INDEX finance_reference ON clinic_entries(tenant_id,branch,lower(label))
 WHERE kind IN ('financePayment','financeReceipt');
CREATE UNIQUE INDEX finance_unreversed_payout ON clinic_entries(tenant_id,branch,ref,(detail->>'purpose'))
 WHERE kind='financePayment' AND state='posted' AND ref IS NOT NULL;

-- Eliminate reciprocal balances only for the dedicated, atomically paired
-- transfer accounts. Both legs have the same currency, date and translation rate.
ALTER FUNCTION operation_report(uuid,uuid,uuid,jsonb) RENAME TO operation_report_v29;
CREATE FUNCTION operation_report(t uuid,b uuid,u uuid,c jsonb) RETURNS SETOF jsonb LANGUAGE sql STABLE AS $$
 SELECT CASE WHEN c->>'action'='consolidate' AND x->>'account' IN ('Interbranch receivable','Interbranch payable')
    AND x->>'missing'='' THEN x||jsonb_build_object('eliminatedDebit',x->'debit','eliminatedCredit',x->'credit',
      'eliminatedClosing',x->'closing','debit',0,'credit',0,'closing',0) ELSE x END
 FROM operation_report_v29(t,b,u,c) x
$$;

CREATE FUNCTION finance_v2_rows(t uuid,b uuid,u uuid,c jsonb) RETURNS SETOF jsonb LANGUAGE plpgsql STABLE AS $$
DECLARE k text:=c->>'action'; role_name text:=desk_guard(t,b,u); aid uuid:=(c->>'account')::uuid;
 d date:=coalesce((c->>'day')::date,(now() AT TIME ZONE desk_zone(t,b))::date);
BEGIN
 PERFORM clinic_require(role_name='admin' OR (role_name='billing' AND k IN ('accounts','postings','statements','closings')),
  'Access denied.','P4003','FINANCE_FORBIDDEN');
 IF k='accounts' THEN
  PERFORM operation_require(isfinite(d) AND d<=(now() AT TIME ZONE desk_zone(t,b))::date,'Select a reporting day through today.');
  RETURN QUERY SELECT x.data||jsonb_build_object('id',x.id,'closed',nullif(finance_account_cutoff(t,b,x.id),'-infinity'::date),
   'bankCurrency',x.data->>'currency')||finance_position(t,b,x.id,d) FROM operation_events x
    WHERE x.tenant_id=t AND x.branch=b AND x.kind='account' ORDER BY x.data->>'name',x.id;
 ELSIF k='postings' THEN
  RETURN QUERY SELECT jsonb_build_object('id',k1.source_id,'name',k1.label,'amount',k1.movement,'day',(k1.posted AT TIME ZONE desk_zone(t,b))::date,
   'currency',k1.currency,'version',k1.version,'assignment',k1.assignment,'account',a.data->>'name')
   FROM finance_bank_book k1 LEFT JOIN operation_events a ON a.tenant_id=t AND a.id=k1.account_id
   WHERE k1.tenant_id=t AND k1.branch=b AND k1.line IS NULL ORDER BY k1.posted DESC,k1.source_id;
 ELSIF k='statements' THEN
  RETURN QUERY SELECT jsonb_build_object('id',s.id,'name',s.label,'amount',s.amount,'original',s.original,'rate',s.rate,
    'day',(s.starts AT TIME ZONE desk_zone(t,b))::date,'version',s.version)
    FROM finance_bank_lines s WHERE s.tenant_id=t AND s.branch=b AND s.account_id=aid AND s.state='open'
    ORDER BY s.starts DESC,s.id;
 ELSIF k='closings' THEN
  RETURN QUERY SELECT x.data||jsonb_build_object('name',a.data->>'name','date',x.created)
   FROM operation_events x JOIN operation_events a ON a.tenant_id=t AND a.id=x.subject
   WHERE x.tenant_id=t AND x.branch=b AND x.kind='accountClose' ORDER BY x.created DESC,x.id;
 ELSIF k='contracts' THEN
  RETURN QUERY SELECT coalesce(r.data,x.data)||jsonb_build_object('id',x.id,'name',s.name,'revision',coalesce(r.id,x.id),
    'contract',x.data->>'reference','currency',x.data->>'currency')
   FROM operation_events x JOIN app_users s ON s.tenant_id=t AND s.id=x.subject
   LEFT JOIN LATERAL (SELECT y.data,y.id FROM operation_events y WHERE y.tenant_id=t AND y.branch=b AND y.kind='amendContract'
    AND y.subject=x.id ORDER BY (y.data->>'period')::date DESC LIMIT 1) r ON true
   WHERE x.tenant_id=t AND x.branch=b AND x.kind='contract' ORDER BY s.name,x.id;
 ELSIF k='contributions' THEN
  RETURN QUERY SELECT x.data FROM operation_events x WHERE x.tenant_id=t AND x.branch=b AND x.kind='contribution'
    ORDER BY x.data->>'code',x.data->>'period' DESC;
 ELSIF k='payouts' THEN
  RETURN QUERY SELECT x.data||jsonb_build_object('id',x.id,'name',s.name,'status',p.state,
   'settled',(SELECT string_agg(y.kind,', ' ORDER BY y.kind) FROM operation_events y
     JOIN clinic_entries e ON e.tenant_id=t AND e.id=y.link AND e.state='posted' WHERE y.tenant_id=t AND y.branch=b
     AND y.kind IN ('payNet','payDeductions','payEmployer') AND y.subject=x.id))
   FROM operation_events x JOIN app_users s ON s.tenant_id=t AND s.id=x.subject JOIN clinic_entries p ON p.tenant_id=t AND p.id=x.link
   WHERE x.tenant_id=t AND x.branch=b AND x.kind='payslip' ORDER BY x.created DESC,x.id;
 ELSIF k='payments' THEN
  RETURN QUERY SELECT jsonb_build_object('id',e.id,'version',e.version,'date',e.created,'name',e.label,'type',e.detail->>'purpose',
   'status',e.state,'amount',e.amount,'currency',e.currency,'account',ac.data->>'name','matched',k1.line IS NOT NULL)
   FROM clinic_entries e JOIN finance_bank_book k1 ON k1.tenant_id=t AND k1.branch=b AND k1.source_id=e.id
   JOIN operation_events ac ON ac.tenant_id=t AND ac.id=k1.account_id
   WHERE e.tenant_id=t AND e.branch=b AND e.kind='financePayment' ORDER BY e.created DESC,e.id;
 ELSIF k='transfers' THEN
  RETURN QUERY SELECT x.data||jsonb_build_object('date',x.created,'to',coalesce(y.label,a.name),'status',e.state)
   FROM operation_events x JOIN tenants a ON a.id=t LEFT JOIN clinic_entries y ON y.tenant_id=t AND y.id=(x.data->>'destination')::uuid
   JOIN clinic_entries e ON e.tenant_id=t AND e.id=x.subject
   WHERE x.tenant_id=t AND x.branch=b AND x.kind='interbranch' ORDER BY x.created DESC,x.id;
 ELSE PERFORM operation_require(false,'Unknown finance view.'); END IF;
END $$;
