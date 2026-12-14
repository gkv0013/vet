-- Branch books. Amounts are decimal units of the existing branch currency.
-- Group the tax and revenue legs of one refund into one bank movement.
CREATE INDEX bank_source ON clinic_journal(tenant_id,branch,source_id)
 WHERE debit='Bank' OR credit='Bank';
CREATE UNIQUE INDEX accounting_reference ON clinic_entries(tenant_id,branch,lower(label))
 WHERE kind IN ('adjustment','supplier_payment','reversal');
CREATE UNIQUE INDEX bank_reference ON clinic_entries(tenant_id,branch,lower(label))
 WHERE kind='statement' AND state<>'void';
CREATE UNIQUE INDEX reversed_once ON clinic_entries(tenant_id,ref) WHERE kind='reversal';
CREATE UNIQUE INDEX bank_close_day ON desk_records(tenant_id,branch,business_day) WHERE kind='bank_close';

-- Active associations are separate from their immutable event trail in desk_records.
CREATE TABLE bank_matches(
 tenant_id uuid NOT NULL, branch uuid NOT NULL, line uuid NOT NULL, source_id uuid NOT NULL,
 PRIMARY KEY(tenant_id,branch,source_id),
 FOREIGN KEY(tenant_id,line) REFERENCES clinic_entries(tenant_id,id),
 FOREIGN KEY(tenant_id,source_id) REFERENCES clinic_entries(tenant_id,id)
);
CREATE INDEX statement_match ON bank_matches(tenant_id,branch,line);
ALTER TABLE bank_matches ENABLE ROW LEVEL SECURITY;
ALTER TABLE bank_matches FORCE ROW LEVEL SECURITY;
CREATE POLICY tenant_only ON bank_matches USING(tenant_id=nullif(current_setting('app.tenant_id',true),'')::uuid)
 WITH CHECK(tenant_id=nullif(current_setting('app.tenant_id',true),'')::uuid);

CREATE VIEW bank_book WITH(security_invoker=true) AS
 SELECT tenant_id,branch,source_id,currency,max(created) AS posted,
 sum(CASE WHEN debit='Bank' THEN amount ELSE -amount END) AS movement
 FROM clinic_journal WHERE debit='Bank' OR credit='Bank'
 GROUP BY tenant_id,branch,source_id,currency;

-- Apply credits from returns to the originating order. A return at a different
-- branch stays in that branch's ledger and must not reduce the original order.
CREATE VIEW order_balances WITH(security_invoker=true) AS
 WITH effects AS (
  SELECT j.tenant_id,j.branch,e.id AS source,
   CASE e.kind WHEN 'lot' THEN e.ref WHEN 'movement' THEN parent.ref
     WHEN 'supplier_payment' THEN e.ref WHEN 'reversal' THEN parent.ref END AS purchase,
   CASE WHEN j.credit='Supplier payable' THEN j.amount ELSE -j.amount END AS change,
   e.kind IN ('supplier_payment','reversal') AS paid
  FROM clinic_journal j
  JOIN clinic_entries e ON (e.tenant_id,e.id)=(j.tenant_id,j.source_id)
  LEFT JOIN clinic_entries parent ON (parent.tenant_id,parent.id)=(e.tenant_id,e.ref)
  WHERE j.credit='Supplier payable' OR j.debit='Supplier payable'
 )
 SELECT p.tenant_id,p.branch,p.id,p.label,p.created,p.version,p.currency,s.name AS supplier,
 sum(x.change) AS due,coalesce(sum(x.change) FILTER(WHERE NOT x.paid),0) AS received,
 coalesce(-sum(x.change) FILTER(WHERE x.paid),0) AS paid
 FROM effects x JOIN clinic_entries p ON (p.tenant_id,p.branch,p.id)=(x.tenant_id,x.branch,x.purchase) AND p.kind='purchase'
 JOIN master_entries s ON (s.tenant_id,s.id)=(p.tenant_id,(p.detail->>'supplier')::uuid)
 GROUP BY p.id,s.id;

CREATE FUNCTION bank_cutoff(t uuid,b uuid) RETURNS date LANGUAGE sql STABLE AS $$
 SELECT coalesce(max(business_day),'-infinity'::date) FROM desk_records
 WHERE tenant_id=t AND branch=b AND kind='bank_close'
$$;
CREATE FUNCTION bank_period_guard() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
 PERFORM clinic_lock(NEW.tenant_id);
 PERFORM clinic_require((NEW.created AT TIME ZONE desk_zone(NEW.tenant_id,NEW.branch))::date>bank_cutoff(NEW.tenant_id,NEW.branch),
  'This bank period is signed off.','P4009','BANK_PERIOD_CLOSED','day');
 RETURN NEW;
END $$;
-- Run after check_period, which also normalizes non-cash refunds.
CREATE TRIGGER enforce_bank_period BEFORE INSERT ON clinic_journal FOR EACH ROW
 WHEN (NEW.debit='Bank' OR NEW.credit='Bank') EXECUTE FUNCTION bank_period_guard();

CREATE FUNCTION bank_position(t uuid,b uuid,hi date) RETURNS jsonb LANGUAGE sql STABLE AS $$
 WITH boundary AS (SELECT (hi+1)::timestamp AT TIME ZONE desk_zone(t,b) AS until),
 statement AS (
  SELECT coalesce(sum(amount),0) AS balance,count(*) FILTER(WHERE state='open') AS unmatched
  FROM clinic_entries,boundary WHERE tenant_id=t AND branch=b AND kind='statement' AND state<>'void' AND starts<until
 ), book AS (
  SELECT coalesce(sum(k.movement),0) AS balance,count(*) FILTER(WHERE l.id IS NULL OR l.starts>=until) AS unmatched
  FROM bank_book k CROSS JOIN boundary
  LEFT JOIN bank_matches m ON (m.tenant_id,m.branch,m.source_id)=(k.tenant_id,k.branch,k.source_id)
  LEFT JOIN clinic_entries l ON l.tenant_id=m.tenant_id AND l.id=m.line
  WHERE k.tenant_id=t AND k.branch=b AND k.posted<until
 ), future AS (
  SELECT count(*) AS crossing FROM bank_matches m JOIN clinic_entries l ON l.tenant_id=m.tenant_id AND l.id=m.line
  JOIN bank_book k ON (m.tenant_id,m.branch,m.source_id)=(k.tenant_id,k.branch,k.source_id)
  CROSS JOIN boundary WHERE m.tenant_id=t AND m.branch=b AND l.starts<until AND k.posted>=until
 )
 SELECT jsonb_build_object('statement',s.balance::text,'book',k.balance::text,'difference',(s.balance-k.balance)::text,
  'openLines',s.unmatched,'openBooks',k.unmatched+future.crossing,
  'closedThrough',nullif(bank_cutoff(t,b),'-infinity'::date))
 FROM statement s,book k,future
$$;

CREATE FUNCTION account_class(account text) RETURNS text LANGUAGE sql IMMUTABLE AS $$
 SELECT CASE WHEN account IN ('Bank','Cash','Receivables','Inventory') THEN 'Asset'
 WHEN account IN ('Supplier payable','Tax payable','Commission payable','Payroll clearing','Owner deposits') THEN 'Liability'
 WHEN account IN ('Service revenue','Interest income','Other income') THEN 'Income'
 WHEN account IN ('Commission expense','Cost of goods sold','Stock consumed','Wages','Expenses','Bank fees') THEN 'Expense'
 WHEN account='Opening equity' THEN 'Equity' ELSE 'Clearing' END
$$;
CREATE FUNCTION account_totals(t uuid,b uuid,lo date,hi date)
 RETURNS TABLE(account text,category text,opening numeric,dr numeric,cr numeric,closing numeric) LANGUAGE sql STABLE AS $$
 WITH bounds AS (SELECT lo::timestamp AT TIME ZONE desk_zone(t,b) AS since,(hi+1)::timestamp AT TIME ZONE desk_zone(t,b) AS until)
 SELECT p.name,account_class(p.name),coalesce(sum(p.d-p.c) FILTER(WHERE created<since),0),
 coalesce(sum(p.d) FILTER(WHERE created>=since),0),coalesce(sum(p.c) FILTER(WHERE created>=since),0),sum(p.d-p.c)
 FROM clinic_journal j CROSS JOIN bounds CROSS JOIN LATERAL
 (VALUES(j.debit,j.amount,0::numeric),(j.credit,0::numeric,j.amount)) p(name,d,c)
 WHERE tenant_id=t AND branch=b AND created<until GROUP BY p.name
$$;

CREATE FUNCTION accounting_summary(t uuid,b uuid,section text,lo date,hi date) RETURNS jsonb LANGUAGE plpgsql STABLE AS $$
DECLARE result jsonb;
BEGIN
 IF section IN ('bank','unmatched','bankHistory') THEN
  RETURN bank_position(t,b,hi);
 ELSIF section='payables' THEN
  SELECT jsonb_build_object('received',coalesce(sum(received),0)::text,'paid',coalesce(sum(paid),0)::text,
   'payable',coalesce(sum(greatest(due,0)),0)::text,'supplierCredit',coalesce(sum(greatest(-due,0)),0)::text)
   INTO result FROM order_balances WHERE tenant_id=t AND branch=b;
 ELSE
  WITH totals AS (SELECT coalesce(sum(cr-dr) FILTER(WHERE category='Income'),0) AS income,
   coalesce(sum(dr-cr) FILTER(WHERE category='Expense'),0) AS expenses,coalesce(sum(dr),0) AS debit,
   coalesce(sum(cr),0) AS credit FROM account_totals(t,b,lo,hi))
  SELECT jsonb_build_object('income',income::text,'expenses',expenses::text,'profit',(income-expenses)::text,
   'debit',debit::text,'credit',credit::text) INTO result FROM totals;
 END IF;
 RETURN result;
END $$;

CREATE FUNCTION accounting_rows(t uuid,b uuid,who uuid,section text,lo date,hi date,search text,skip_rows bigint,take_rows bigint)
RETURNS SETOF jsonb LANGUAGE plpgsql STABLE AS $$
DECLARE zone text:=desk_zone(t,b); start_at timestamptz:=lo::timestamp AT TIME ZONE zone;
 end_at timestamptz:=(hi+1)::timestamp AT TIME ZONE zone; cutoff date:=bank_cutoff(t,b);
BEGIN
 PERFORM clinic_require(desk_guard(t,b,who) IN ('admin','billing'),'Access denied.','P4003','FORBIDDEN','section');
 IF section='accounts' THEN
  RETURN QUERY SELECT jsonb_build_object('id',account,'label',account,'kind',category,
   'opening',opening::text,'debit',dr::text,'credit',cr::text,'amount',closing::text)
  FROM account_totals(t,b,lo,hi) WHERE strpos(lower(category||' '||account),search)>0
  ORDER BY category,account LIMIT take_rows OFFSET skip_rows;
 ELSIF section='ledger' THEN
  RETURN QUERY SELECT jsonb_build_object('id',j.id::text,'source',e.id,'version',e.version,'at',j.created,'label',e.label,
   'kind',e.kind,'actor',a.name,'debit',j.debit,'credit',j.credit,'amount',j.amount::text,
   'note',CASE WHEN e.kind IN ('adjustment','supplier_payment','reversal') THEN e.detail->>'note' END,
   'reference',original.label,'state',CASE WHEN e.kind IN ('adjustment','supplier_payment','reversal') THEN e.state END)
  FROM clinic_journal j JOIN clinic_entries e ON e.tenant_id=j.tenant_id AND e.id=j.source_id
  JOIN app_users a ON a.tenant_id=e.tenant_id AND a.id=e.actor
  LEFT JOIN clinic_entries original ON original.tenant_id=e.tenant_id AND original.id=e.ref AND original.branch=b
  WHERE j.tenant_id=t AND j.branch=b AND j.created>=start_at AND j.created<end_at
   AND strpos(lower(concat_ws(' ',e.label,e.kind,j.debit,j.credit,original.label,e.id)),search)>0
  ORDER BY j.created DESC,j.id DESC LIMIT take_rows OFFSET skip_rows;
 ELSIF section='payables' THEN
  RETURN QUERY SELECT jsonb_build_object('id',id,'version',version,'label',label,'at',created,'provider',supplier,
   'total',received::text,'paid',paid::text,'amount',due::text,
   'state',CASE WHEN due>0 THEN 'due' WHEN due=0 THEN 'settled' ELSE 'credit' END)
  FROM order_balances WHERE tenant_id=t AND branch=b AND strpos(lower(label||' '||supplier),search)>0
  ORDER BY (due<>0) DESC,created,id LIMIT take_rows OFFSET skip_rows;
 ELSIF section='unmatched' THEN
  RETURN QUERY SELECT jsonb_build_object('id',k.source_id,'at',k.posted,'label',e.label,'kind',e.kind,
   'method',e.detail->>'method','amount',k.movement::text)
  FROM bank_book k JOIN clinic_entries e ON e.tenant_id=k.tenant_id AND e.id=k.source_id
  WHERE k.tenant_id=t AND k.branch=b AND k.posted<end_at
   AND NOT EXISTS(SELECT FROM bank_matches m WHERE m.tenant_id=t AND m.branch=b AND m.source_id=k.source_id)
   AND strpos(lower(concat_ws(' ',e.label,e.kind,e.detail->>'method',trim_scale(k.movement)::text,k.source_id)),search)>0
  ORDER BY k.posted DESC,k.source_id LIMIT take_rows OFFSET skip_rows;
 ELSIF section='bank' THEN
  RETURN QUERY SELECT jsonb_build_object('id',e.id,'label',e.label,'version',e.version,'at',e.starts,
   'amount',e.amount::text,'state',e.state,'locked',(e.starts AT TIME ZONE zone)::date<=cutoff,
   'reference',(SELECT string_agg(src.label,', ' ORDER BY src.label) FROM bank_matches m
    JOIN clinic_entries src ON src.tenant_id=m.tenant_id AND src.id=m.source_id
    WHERE m.tenant_id=t AND m.branch=b AND m.line=e.id))
  FROM clinic_entries e WHERE e.tenant_id=t AND e.branch=b AND e.kind='statement'
   AND e.starts>=start_at AND e.starts<end_at AND strpos(lower(e.label||' '||e.state),search)>0
  ORDER BY (e.state='open') DESC,e.starts DESC,e.id LIMIT take_rows OFFSET skip_rows;
 ELSIF section='bankHistory' THEN
  RETURN QUERY SELECT jsonb_build_object('id',d.id,'label',coalesce(e.label,d.business_day::text),
   'kind',d.kind,'at',d.created,'actor',a.name,'amount',d.amount::text,'note',d.detail->>'note',
   'reference',d.detail->>'references')
  FROM desk_records d JOIN app_users a ON a.tenant_id=d.tenant_id AND a.id=d.actor
  LEFT JOIN clinic_entries e ON e.tenant_id=d.tenant_id AND e.id=d.source_id
  WHERE d.tenant_id=t AND d.branch=b AND d.kind IN ('bank_import','bank_close','match','unmatch','voidLine')
   AND d.created>=start_at AND d.created<end_at
   AND strpos(lower(concat_ws(' ',e.label,d.kind,a.name,d.detail->>'references')),search)>0
  ORDER BY d.created DESC,d.id LIMIT take_rows OFFSET skip_rows;
 ELSE PERFORM clinic_require(false,'Select an accounting page.','P4000','INVALID_OPTION','section');
 END IF;
END $$;

CREATE FUNCTION accounting_amount(raw text,c text,signed_amount boolean DEFAULT false) RETURNS numeric LANGUAGE plpgsql IMMUTABLE AS $$
DECLARE v numeric;
BEGIN
 PERFORM clinic_require(raw ~ '^-?[0-9]{1,12}([.][0-9]{1,3})?$','Check the decimal amount.','P4000','INVALID_MONEY','amount');
 v:=raw::numeric;
 PERFORM clinic_require((signed_amount OR v>0) AND v=round(v,clinic_digits(c)),
  'Check the sign and currency precision.','P4000','INVALID_MONEY','amount');
 RETURN v;
END $$;

CREATE FUNCTION accounting_save(t uuid,b uuid,who uuid,cmd jsonb) RETURNS jsonb LANGUAGE plpgsql AS $$
DECLARE
 op text:=cmd->>'action'; r text:=desk_guard(t,b,who); zone text:=desk_zone(t,b);
 today date:=(now() AT TIME ZONE zone)::date; c text:=clinic_currency(t,b);
 identifier uuid:=gen_random_uuid(); target clinic_entries; entry clinic_entries;
 note text:=btrim(cmd->>'note'); reference text:=btrim(cmd->>'reference'); d date:=today;
 n numeric; balance numeric; selected uuid[]; refs text; snap jsonb; item jsonb;
 dr text; cr text; parent uuid; event_id uuid; meta jsonb:='{}'; cutoff date;
BEGIN
 PERFORM clinic_require(CASE WHEN op IN ('importBank','match','unmatch','voidLine','paySupplier')
  THEN r IN ('billing','admin') ELSE r='admin' END,'Access denied.','P4003','FORBIDDEN','action');
 PERFORM clinic_lock(t);
 PERFORM set_config('app.actor_id',who::text,true);
 cutoff:=bank_cutoff(t,b);
 PERFORM clinic_require(cmd->>'currency'=c,'Reload the branch currency.','P4009','CURRENCY_MISMATCH','currency');
 PERFORM clinic_require(length(note) BETWEEN 2 AND 300,'Enter a reason or source.','P4000','INVALID_NOTE','note');
 IF op IN ('match','unmatch','voidLine','paySupplier','reverse') THEN
  SELECT * INTO target FROM clinic_entries WHERE tenant_id=t AND branch=b AND id=(cmd->>'id')::uuid FOR UPDATE;
  PERFORM clinic_require(FOUND AND target.version=(cmd->>'version')::bigint AND target.currency=c,
   'The entry has changed. Refresh before continuing.','P4009','VERSION_CONFLICT','version');
 END IF;
 IF op='importBank' THEN
  PERFORM clinic_require(jsonb_array_length(cmd->'lines') BETWEEN 1 AND 200,
   'Import 1 to 200 statement lines at a time.','P4000','INVALID_STATEMENT','lines');
  FOR item IN SELECT value FROM jsonb_array_elements(cmd->'lines') LOOP
   d:=(item->>'day')::date;
   reference:=btrim(item->>'reference');
   n:=accounting_amount(item->>'amount',c,true);
   PERFORM clinic_require(n<>0 AND length(reference) BETWEEN 1 AND 100 AND reference !~ '[[:cntrl:]]',
    'Use a nonzero amount and a reference.','P4000','INVALID_STATEMENT','lines');
   PERFORM clinic_require(d>cutoff AND d<=today,'Choose an open statement date through today.','P4009','INVALID_BANK_DAY','lines');
   PERFORM clinic_require(NOT EXISTS(SELECT FROM clinic_entries WHERE tenant_id=t AND branch=b AND kind='statement'
    AND state<>'void' AND lower(label)=lower(reference)),
    'This bank reference already exists. No lines were imported.','P4009','DUPLICATE_STATEMENT','lines');
   INSERT INTO clinic_entries(tenant_id,branch,kind,state,label,starts,amount,currency,actor,detail)
    VALUES(t,b,'statement','open',reference,d::timestamp AT TIME ZONE zone,n,c,who,jsonb_build_object('batch',identifier))
    RETURNING id INTO event_id;
   INSERT INTO desk_records(tenant_id,branch,kind,source_id,actor,business_day,amount,detail)
    VALUES(t,b,'bank_import',event_id,who,d,n,jsonb_build_object('note',note,'batch',identifier));
  END LOOP;
  RETURN jsonb_build_object('id',identifier,'state','imported','count',jsonb_array_length(cmd->'lines'));
 ELSIF op IN ('match','unmatch','voidLine') THEN
  d:=(target.starts AT TIME ZONE zone)::date;
  PERFORM clinic_require(target.kind='statement' AND d>cutoff AND
    target.state=CASE WHEN op='unmatch' THEN 'matched' ELSE 'open' END,
   'Select a statement line in an open period.','P4009','BANK_LINE_LOCKED','id');
  IF op='match' THEN
   selected:=ARRAY(SELECT value::uuid FROM jsonb_array_elements_text(cmd->'sources'));
   PERFORM clinic_require(cardinality(selected) BETWEEN 1 AND 50,
    'Choose 1 to 50 bank entries.','P4000','INVALID_MATCH','sources');
   SELECT sum(k.movement),count(*) INTO balance,n FROM bank_book k
    WHERE k.tenant_id=t AND k.branch=b AND k.currency=c AND k.source_id=ANY(selected)
     AND (k.posted AT TIME ZONE zone)::date>cutoff
     AND NOT EXISTS(SELECT FROM bank_matches m WHERE m.tenant_id=t AND m.branch=b AND m.source_id=k.source_id);
   PERFORM clinic_require(n=cardinality(selected) AND balance=target.amount,
    'Select available postings whose signed total equals the statement line.','P4009','BANK_MATCH_MISMATCH','sources');
   INSERT INTO bank_matches(tenant_id,branch,line,source_id) SELECT t,b,target.id,unnest(selected);
  END IF;
  SELECT array_agg(src.id ORDER BY src.label),string_agg(src.label,', ' ORDER BY src.label) INTO selected,refs
   FROM bank_matches m JOIN clinic_entries src ON src.tenant_id=m.tenant_id AND src.id=m.source_id
   WHERE m.tenant_id=t AND m.branch=b AND m.line=target.id;
  IF op='unmatch' THEN DELETE FROM bank_matches WHERE tenant_id=t AND branch=b AND line=target.id; END IF;
  UPDATE clinic_entries SET state=CASE op WHEN 'match' THEN 'matched' WHEN 'unmatch' THEN 'open' ELSE 'void' END
   WHERE tenant_id=t AND id=target.id;
  event_id:=target.id; n:=target.amount;
  meta:=jsonb_build_object('sources',selected,'references',refs);
 ELSIF op='closeBank' THEN
  d:=(cmd->>'day')::date;
  PERFORM clinic_require(d>cutoff AND d<today,'Choose a completed day after the last sign-off.','P4009','INVALID_BANK_DAY','day');
  n:=accounting_amount(cmd->>'amount',c,true);
  snap:=bank_position(t,b,d);
  PERFORM clinic_require((snap->>'openLines')::int=0 AND (snap->>'openBooks')::int=0
   AND (snap->>'difference')::numeric=0 AND (snap->>'statement')::numeric=n,
   'Resolve all unmatched items and check the closing balance.','P4009','BANK_NOT_RECONCILED','amount');
  op:='bank_close'; meta:=snap;
 ELSIF op IN ('paySupplier','adjust','reverse') THEN
  PERFORM clinic_require(length(reference) BETWEEN 2 AND 100 AND reference !~ '[[:cntrl:]]',
   'Enter the transaction reference.','P4000','INVALID_REFERENCE','reference');
  PERFORM clinic_require(NOT EXISTS(SELECT FROM clinic_entries WHERE tenant_id=t AND branch=b AND
    kind IN ('adjustment','supplier_payment','reversal') AND lower(label)=lower(reference)),
    'Transaction reference already used.','P4009','DUPLICATE_POSTING','reference');
  IF op='reverse' THEN
   PERFORM clinic_require(target.kind IN ('adjustment','supplier_payment') AND target.state='posted',
    'Only posted adjustments and supplier payments can be reversed.','P4009','NOT_REVERSIBLE','id');
   SELECT credit,debit,amount INTO STRICT dr,cr,n FROM clinic_journal WHERE tenant_id=t AND branch=b AND source_id=target.id;
   parent:=target.id; op:='reversal';
   UPDATE clinic_entries SET state='reversed' WHERE tenant_id=t AND id=target.id;
   IF target.kind='supplier_payment' THEN
    UPDATE clinic_entries SET detail=detail||jsonb_build_object('lastSettlement',identifier) WHERE tenant_id=t AND id=target.ref;
   END IF;
  ELSIF op='paySupplier' THEN
   n:=accounting_amount(cmd->>'amount',c);
   SELECT due INTO balance FROM order_balances WHERE tenant_id=t AND branch=b AND id=target.id;
   PERFORM clinic_require(target.kind='purchase' AND n<=balance,'Check the remaining supplier balance.','P4009','SUPPLIER_BALANCE_EXCEEDED','amount');
   dr:='Supplier payable'; cr:='Bank'; parent:=target.id; op:='supplier_payment';
   UPDATE clinic_entries SET detail=detail||jsonb_build_object('lastSettlement',identifier) WHERE tenant_id=t AND id=target.id;
  ELSE
   n:=accounting_amount(cmd->>'amount',c); dr:=cmd->>'debit'; cr:=cmd->>'credit';
   PERFORM clinic_require(dr<>cr AND dr=ANY(ARRAY['Bank','Cash','Bank fees','Expenses','Opening equity','Interest income','Other income'])
    AND cr=ANY(ARRAY['Bank','Cash','Bank fees','Expenses','Opening equity','Interest income','Other income']),
    'Choose two different adjustment accounts.','P4000','INVALID_ACCOUNTS','credit');
   op:='adjustment';
  END IF;
  INSERT INTO clinic_entries(id,tenant_id,kind,state,label,branch,ref,amount,currency,actor,detail)
   VALUES(identifier,t,op,'posted',reference,b,parent,n,c,who,jsonb_build_object('note',note)) RETURNING * INTO entry;
  PERFORM clinic_post(entry,dr,cr,n);
  RETURN jsonb_build_object('id',identifier,'state',op);
 ELSE PERFORM clinic_require(false,'Invalid accounting action.','P4000','INVALID_ACTION','action');
 END IF;
 INSERT INTO desk_records(id,tenant_id,branch,kind,source_id,actor,business_day,amount,detail)
  VALUES(identifier,t,b,op,event_id,who,d,n,meta||jsonb_build_object('note',note));
 RETURN jsonb_build_object('id',identifier,'state',op);
END $$;
