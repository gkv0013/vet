-- Provisioned branch accounts can use only the scoped desk and self-service routes.
ALTER TABLE app_users
 ADD COLUMN desk_branch uuid,
 ADD COLUMN oidc_subject text,
 ADD COLUMN mfa_nonce uuid,
 ADD COLUMN mfa_step bigint,
 ADD COLUMN invite_hash text,
 ADD COLUMN invite_until timestamptz,
 ADD COLUMN account_version bigint NOT NULL DEFAULT 1,
 ADD CONSTRAINT scoped_desk_role CHECK(desk_branch IS NULL OR role IN ('billing','inventory'));
CREATE UNIQUE INDEX unique_invitation ON app_users(invite_hash) WHERE invite_hash IS NOT NULL;
CREATE UNIQUE INDEX unique_federation ON app_users(tenant_id,oidc_subject) WHERE oidc_subject IS NOT NULL;
CREATE INDEX sessions_account ON sessions(user_id,expires_at);
CREATE INDEX staff_listing ON app_users(tenant_id,lower(name),id);
CREATE INDEX posting_ledger ON clinic_journal(tenant_id,branch,currency,created,id);
CREATE INDEX desk_work ON clinic_entries(tenant_id,branch,kind,created DESC,id);
CREATE INDEX dated_tariffs ON clinic_entries(tenant_id,branch,(detail->>'base'),(detail->>'effective') DESC) WHERE kind='rate';
ALTER TABLE app_users ADD COLUMN pending_factor uuid, ADD COLUMN pending_until timestamptz;

-- Append-only evidence for payer allocations, business days, market profiles and filing reviews.
CREATE TABLE desk_records(
 id uuid PRIMARY KEY DEFAULT gen_random_uuid(),tenant_id uuid NOT NULL, branch uuid NOT NULL, kind text NOT NULL,
 source_id uuid, actor uuid NOT NULL, created timestamptz NOT NULL DEFAULT now(),
 business_day date NOT NULL, amount numeric(18,3), detail jsonb NOT NULL,
 FOREIGN KEY (tenant_id,actor) REFERENCES app_users(tenant_id,id),
 FOREIGN KEY (tenant_id,source_id) REFERENCES clinic_entries(tenant_id,id)
);
CREATE UNIQUE INDEX closed_business_day ON desk_records(tenant_id,branch,business_day) WHERE kind='close';
CREATE UNIQUE INDEX unique_cost_basis ON desk_records(tenant_id,branch,source_id) WHERE kind='cost';
CREATE UNIQUE INDEX reviewed_document ON desk_records(tenant_id,source_id,(detail->>'version')) WHERE kind='review';
CREATE INDEX desk_source ON desk_records(tenant_id,branch,kind,source_id,created DESC);
CREATE INDEX desk_date ON desk_records(tenant_id,branch,kind,business_day DESC,created DESC);
CREATE TRIGGER preserve_desk BEFORE UPDATE OR DELETE OR TRUNCATE ON desk_records FOR EACH STATEMENT EXECUTE FUNCTION reject_audit_mutation();

CREATE TABLE exchange_jobs(
 id uuid PRIMARY KEY DEFAULT gen_random_uuid(),tenant_id uuid NOT NULL,branch uuid NOT NULL,
 source_id uuid NOT NULL,source_version bigint NOT NULL,kind text NOT NULL,actor uuid NOT NULL,
 state text NOT NULL DEFAULT 'queued' CHECK(state IN ('queued','working','ready','completed','failed','cancelled','uncertain')),
 version bigint NOT NULL DEFAULT 1, attempts integer NOT NULL DEFAULT 0, lease uuid,
 available_at timestamptz NOT NULL DEFAULT now(),created timestamptz NOT NULL DEFAULT now(),
 updated timestamptz NOT NULL DEFAULT now(),result jsonb NOT NULL DEFAULT '{}',reason text,
 FOREIGN KEY(tenant_id,source_id) REFERENCES clinic_entries(tenant_id,id),
 FOREIGN KEY(tenant_id,actor) REFERENCES app_users(tenant_id,id)
);
CREATE INDEX exchange_source ON exchange_jobs(tenant_id,source_id,source_version) WHERE state<>'cancelled';
CREATE UNIQUE INDEX one_submission ON exchange_jobs(tenant_id,kind,source_id,source_version) WHERE state<>'cancelled';
CREATE UNIQUE INDEX exchange_external_ref ON exchange_jobs(tenant_id,kind,(result->>'reference')) WHERE result?'reference';
CREATE INDEX exchange_pick ON exchange_jobs(tenant_id,kind,available_at,id) WHERE state IN ('queued','working','ready');
CREATE INDEX exchange_list ON exchange_jobs(tenant_id,branch,created DESC,id);
DO $$
DECLARE tab text;
BEGIN
 FOREACH tab IN ARRAY ARRAY['desk_records','exchange_jobs'] LOOP
   EXECUTE format('ALTER TABLE %I ENABLE ROW LEVEL SECURITY',tab);
   EXECUTE format('ALTER TABLE %I FORCE ROW LEVEL SECURITY',tab);
   EXECUTE format('CREATE POLICY tenant_only ON %I USING(tenant_id=nullif(current_setting(''app.tenant_id'',true),'''')::uuid) WITH CHECK(tenant_id=nullif(current_setting(''app.tenant_id'',true),'''')::uuid)',tab);
 END LOOP;
END $$;

CREATE FUNCTION desk_country(t uuid,b uuid) RETURNS text LANGUAGE sql STABLE AS $$
 SELECT CASE WHEN t=b THEN (SELECT country FROM tenants WHERE id=t) ELSE
 (SELECT detail->>'country' FROM clinic_entries WHERE tenant_id=t AND id=b AND kind='branch') END
$$;
CREATE FUNCTION desk_zone(t uuid,b uuid) RETURNS text LANGUAGE sql STABLE AS $$
 SELECT CASE desk_country(t,b) WHEN 'IN' THEN 'Asia/Kolkata' WHEN 'AE' THEN 'Asia/Dubai'
 WHEN 'SA' THEN 'Asia/Riyadh' WHEN 'GB' THEN 'Europe/London' ELSE (SELECT time_zone FROM tenants WHERE id=t) END
$$;

CREATE FUNCTION desk_guard(t uuid,b uuid,who uuid) RETURNS text LANGUAGE plpgsql STABLE AS $$
DECLARE r text;
BEGIN
 SELECT role INTO r FROM app_users WHERE id=who AND tenant_id=t AND active AND (desk_branch IS NULL OR desk_branch=b);
 PERFORM clinic_require(r IS NOT NULL AND current_setting('app.tenant_id',true)=t::text AND clinic_currency(t,b) IS NOT NULL,
 'Access denied.','P4003','BRANCH_FORBIDDEN','branch');
 RETURN r;
END $$;

-- Exact payer shares are checked even if payment is posted from the older workflow.
CREATE VIEW desk_balances WITH(security_invoker=true) AS
 SELECT i.tenant_id,i.branch,i.id,i.label,i.version,i.state,i.currency,i.created,i.amount,
 i.amount-(i.detail->>'paid')::numeric AS due,
 a.amount AS insurer_share,
 coalesce(p.insurer,0) AS insurer_paid,
 coalesce(a.amount-p.insurer,i.amount-(i.detail->>'paid')::numeric) AS insurer_due,
 i.amount-(i.detail->>'paid')::numeric-coalesce(a.amount-p.insurer,0) AS owner_due
 FROM clinic_entries i
 LEFT JOIN LATERAL (SELECT amount FROM desk_records d WHERE d.tenant_id=i.tenant_id AND d.branch=i.branch AND d.kind='allocation'
 AND d.source_id=i.id ORDER BY created DESC,id LIMIT 1) a ON true
 CROSS JOIN LATERAL (SELECT coalesce(sum(amount),0) AS insurer FROM clinic_entries p WHERE p.tenant_id=i.tenant_id AND p.ref=i.id AND p.kind='payment' AND p.detail->>'method'='Insurance') p
 WHERE i.kind='invoice' AND i.state NOT IN ('quoted','cancelled');

CREATE FUNCTION desk_payment_guard() RETURNS trigger LANGUAGE plpgsql AS $$
DECLARE row_balance desk_balances;
BEGIN
 SELECT * INTO row_balance FROM desk_balances WHERE tenant_id=NEW.tenant_id AND id=NEW.ref;
 IF row_balance.insurer_share IS NOT NULL THEN
   PERFORM clinic_require(NEW.amount<=CASE WHEN NEW.detail->>'method'='Insurance' THEN row_balance.insurer_due ELSE row_balance.owner_due END,
    'Amount exceeds this payer balance.','P4009','PAYER_BALANCE_EXCEEDED','fields.amount');
 END IF;
 RETURN NEW;
END $$;
CREATE TRIGGER check_payment_split BEFORE INSERT ON clinic_entries FOR EACH ROW WHEN (NEW.kind='payment') EXECUTE FUNCTION desk_payment_guard();

CREATE FUNCTION desk_price(t uuid,b uuid,lot_id uuid) RETURNS numeric LANGUAGE sql STABLE AS $$
 SELECT CASE WHEN l.currency=clinic_currency(t,b) THEN l.amount/nullif(l.quantity,0)
   ELSE (SELECT amount FROM desk_records d WHERE d.tenant_id=t AND d.branch=b AND d.kind='cost' AND d.source_id=l.id) END
 FROM clinic_entries l WHERE l.tenant_id=t AND l.id=lot_id AND l.kind='lot'
$$;

-- A received lot is valued at actual cost. Never relabel a foreign price in local currency.
CREATE FUNCTION desk_stock_issue() RETURNS trigger LANGUAGE plpgsql AS $$
DECLARE l uuid:=coalesce((NEW.detail->>'lot')::uuid,NEW.ref); price numeric; target uuid;
 local_price numeric; posting clinic_entries:=NEW;
BEGIN
 price:=desk_price(NEW.tenant_id,NEW.branch,l);
 PERFORM clinic_require(price IS NOT NULL,'Record the local cost before issuing this lot.','P4009','LOT_COST_REQUIRED','lot');
 target:=(NEW.detail->>'destination')::uuid;
 PERFORM clinic_post(posting,CASE WHEN NEW.kind='dispense' THEN 'Cost of goods sold' WHEN target IS NOT NULL THEN 'Transfers clearing'
  WHEN NEW.detail->>'method'='Return to supplier' THEN 'Supplier payable' ELSE 'Stock consumed' END,'Inventory',price*NEW.quantity);
 IF target IS NOT NULL THEN
   local_price:=desk_price(NEW.tenant_id,target,l);
   IF local_price IS NOT NULL THEN
     posting.branch:=target; posting.currency:=clinic_currency(NEW.tenant_id,target);
     PERFORM clinic_post(posting,'Inventory','Transfers clearing',local_price*NEW.quantity);
   END IF;
 END IF;
 RETURN NEW;
END $$;
CREATE TRIGGER stock_expense AFTER INSERT ON clinic_entries FOR EACH ROW WHEN (NEW.kind IN ('movement','dispense')) EXECUTE FUNCTION desk_stock_issue();

CREATE FUNCTION desk_posting() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
 PERFORM clinic_require(NOT EXISTS(SELECT FROM desk_records WHERE tenant_id=NEW.tenant_id AND branch=NEW.branch AND kind='close'
 AND business_day=(NEW.created AT TIME ZONE desk_zone(NEW.tenant_id,NEW.branch))::date),
 'The business day is closed.','P4009','PERIOD_CLOSED','day');
 IF NEW.credit='Cash' AND EXISTS(SELECT FROM clinic_entries x JOIN clinic_entries p ON p.tenant_id=x.tenant_id AND p.id=x.ref
   WHERE x.tenant_id=NEW.tenant_id AND x.id=NEW.source_id AND x.kind='refund' AND p.detail->>'method' IN ('Card','Transfer','Insurance','UPI')) THEN
    NEW.credit:='Bank';
 END IF;
 RETURN NEW;
END $$;
CREATE TRIGGER check_period BEFORE INSERT ON clinic_journal FOR EACH ROW EXECUTE FUNCTION desk_posting();

CREATE FUNCTION desk_summary(t uuid,b uuid,lo date,hi date) RETURNS jsonb LANGUAGE sql STABLE AS $$
 WITH period AS (SELECT lo::timestamp AT TIME ZONE desk_zone(t,b) AS start_at,(hi+1)::timestamp AT TIME ZONE desk_zone(t,b) AS end_at),
 j AS (SELECT * FROM clinic_journal,period WHERE tenant_id=t AND branch=b AND created>=start_at AND created<end_at)
 SELECT jsonb_build_object('cash',coalesce(sum(CASE WHEN debit='Cash' THEN amount WHEN credit='Cash' THEN -amount ELSE 0 END),0)::text,
 'billed',coalesce(sum(amount) FILTER(WHERE debit='Receivables'),0)::text,
 'collected',coalesce(sum(amount) FILTER(WHERE credit='Receivables'),0)::text,
 'credits',coalesce(sum(amount) FILTER(WHERE debit IN ('Service revenue','Tax payable')),0)::text,
 'due',(SELECT coalesce(sum(due),0)::text FROM desk_balances WHERE tenant_id=t AND branch=b AND due>0),
 'postings',count(*)) FROM j
$$;

CREATE FUNCTION desk_finance(t uuid,b uuid,who uuid,cmd jsonb) RETURNS jsonb LANGUAGE plpgsql AS $$
DECLARE
 op text:=cmd->>'action'; r text:=desk_guard(t,b,who); e clinic_entries; j clinic_entries;
 id_new uuid:=gen_random_uuid(); n numeric; note text:=btrim(cmd->>'note'); d date:=(now() AT TIME ZONE desk_zone(t,b))::date;
 c text:=clinic_currency(t,b); meta jsonb:='{}'; snap jsonb; v numeric;
BEGIN
 PERFORM clinic_lock(t);
 PERFORM set_config('app.actor_id',who::text,true);
 PERFORM clinic_require(CASE WHEN op='cost' THEN r IN ('admin','inventory') WHEN op IN ('close','approve') THEN r='admin' ELSE r IN ('admin','billing') END,
  'Access denied.','P4003','FORBIDDEN','action');
 IF op<>'close' THEN
   SELECT * INTO e FROM clinic_entries WHERE tenant_id=t AND id=(cmd->>'id')::uuid AND
     (branch=b OR (op='cost' AND kind='lot' AND EXISTS(SELECT FROM clinic_stock s WHERE s.tenant_id=t AND s.branch=b AND s.lot=clinic_entries.id AND s.available>0))) FOR UPDATE;
   PERFORM clinic_require(FOUND AND e.version=(cmd->>'version')::bigint,'Reload this entry.','P4009','VERSION_CONFLICT','version');
 END IF;
 IF op IN ('allocate','cost','close','collect') THEN
   PERFORM clinic_require(cmd->>'amount' ~ '^[0-9]{1,12}([.][0-9]{1,3})?$','Enter a non-negative amount.','P4000','INVALID_MONEY','amount');
   n:=(cmd->>'amount')::numeric;
   PERFORM clinic_require(n=round(n,clinic_digits(c)) AND length(note) BETWEEN 1 AND 300,'Check the reference and currency.','P4000','INVALID_MONEY','amount');
 END IF;
 IF op='allocate' THEN
   PERFORM clinic_require(e.kind='invoice' AND e.state IN ('issued','partial') AND EXISTS(SELECT FROM desk_balances z
   WHERE z.tenant_id=t AND z.id=e.id AND n BETWEEN insurer_paid AND insurer_paid+due),
   'Allocation conflicts with receipts.','P4009','ALLOCATION_INVALID','amount');
   UPDATE clinic_entries SET detail=detail||jsonb_build_object('insuredAmount',n) WHERE tenant_id=t AND id=e.id;
   op:='allocation';
 ELSIF op='collect' THEN
   PERFORM clinic_require(e.kind='invoice' AND e.state IN ('issued','partial') AND cmd->>'method' IN ('Cash','Card','UPI','Transfer','Insurance'),
     'Check invoice and method.','P4000','PAYMENT_METHOD_INVALID','method');
   RETURN clinic_save(t,who,'payment',jsonb_build_object('fields',jsonb_build_object('ref',e.id,'method',cmd->>'method','amount',n,'name',note)));
 ELSIF op IN ('approve','settle') THEN
   PERFORM clinic_require(e.kind='earning','Select a commission.','P4000','INVALID_ACTION','id');
   RETURN clinic_save(t,who,'earning',jsonb_build_object('id',e.id,'version',e.version,'move',CASE WHEN op='approve' THEN 'approved' ELSE 'settled' END));
 ELSIF op='cost' THEN
   PERFORM clinic_require(e.kind='lot' AND desk_price(t,b,e.id) IS NULL AND n>0,'This lot has already been valued.','P4009','LOT_ALREADY_VALUED','amount');
   SELECT available INTO v FROM clinic_stock WHERE tenant_id=t AND branch=b AND lot=e.id;
   PERFORM clinic_require(v>0,'No available units.','P4009','INSUFFICIENT_STOCK','id');
   j:=e;j.branch:=b;j.currency:=c;PERFORM clinic_post(j,'Inventory','Transfers clearing',n*v);
   meta:=jsonb_build_object('quantity',v);
 ELSIF op='close' THEN
   PERFORM clinic_require((cmd->>'day')::date<d,'Close only a finished local day.','P4000','INVALID_DAY','day');
   d:=(cmd->>'day')::date;
   PERFORM clinic_require(NOT EXISTS(SELECT FROM desk_records WHERE tenant_id=t AND branch=b AND kind='close' AND business_day=d),
     'Day already closed.','P4009','PERIOD_CLOSED','day');
   snap:=desk_summary(t,b,d,d);
   PERFORM clinic_require(cmd->>'opening' ~ '^[0-9]{1,12}([.][0-9]{1,3})?$' AND (cmd->>'opening')::numeric=round((cmd->>'opening')::numeric,clinic_digits(c)),
     'Enter the opening cash amount.','P4000','INVALID_MONEY','opening');
   v:=(cmd->>'opening')::numeric+(snap->>'cash')::numeric;
   meta:=snap||jsonb_build_object('opening',cmd->>'opening','expected',v,'variance',n-v);
 ELSE PERFORM clinic_require(false,'Invalid action.','P4000','INVALID_ACTION','action');
 END IF;
 INSERT INTO desk_records(id,tenant_id,branch,kind,source_id,actor,business_day,amount,detail)
 VALUES(id_new,t,b,op,e.id,who,d,n,meta||jsonb_build_object('note',note));
 RETURN jsonb_build_object('id',id_new,'state',op);
END $$;

-- Effective-dated setup and human evidence. Recording evidence never files a tax return.
CREATE FUNCTION desk_profile(t uuid,b uuid,d date) RETURNS jsonb LANGUAGE sql STABLE AS $$
 SELECT detail||jsonb_build_object('effective',business_day,'id',id) FROM desk_records
 WHERE tenant_id=t AND branch=b AND kind='profile' AND business_day<=d ORDER BY business_day DESC,created DESC,id LIMIT 1
$$;
-- UBL review copy only. Keep the captured decimal amounts and exclude owner and patient data.
CREATE FUNCTION desk_invoice_xml(doc clinic_entries,profile jsonb,issue date) RETURNS text LANGUAGE sql STABLE AS $$
 WITH invoice AS (
   SELECT doc.currency AS cur, doc.detail AS data, doc.amount AS gross,
     (doc.detail->>'taxTotal')::numeric AS tax, (doc.detail->>'paid')::numeric AS paid)
 SELECT xmlelement(name "Invoice",
  xmlattributes('urn:oasis:names:specification:ubl:schema:xsd:Invoice-2' AS "xmlns",
   'urn:oasis:names:specification:ubl:schema:xsd:CommonBasicComponents-2' AS "xmlns:cbc",
   'urn:oasis:names:specification:ubl:schema:xsd:CommonAggregateComponents-2' AS "xmlns:cac"),
  xmlelement(name "cbc:UBLVersionID",'2.1'),
  xmlelement(name "cbc:ID",doc.label),xmlelement(name "cbc:UUID",doc.id),
  xmlelement(name "cbc:IssueDate",issue),xmlelement(name "cbc:InvoiceTypeCode",'380'),
  xmlelement(name "cbc:Note",'Fictional data. Internal review only.'),
  xmlelement(name "cbc:DocumentCurrencyCode",cur),
  xmlelement(name "cac:AccountingSupplierParty",xmlelement(name "cac:Party",
   xmlelement(name "cac:PartyName",xmlelement(name "cbc:Name",profile->>'legalName')),
   xmlelement(name "cac:PostalAddress",
    xmlelement(name "cac:AddressLine",xmlelement(name "cbc:Line",profile->>'address')),
    xmlelement(name "cac:Country",xmlelement(name "cbc:IdentificationCode",profile->>'market'))),
   xmlelement(name "cac:PartyTaxScheme",xmlelement(name "cbc:CompanyID",profile->>'taxId'),
    xmlelement(name "cac:TaxScheme",xmlelement(name "cbc:ID",CASE WHEN profile->>'market'='IN' THEN 'GST' ELSE 'VAT' END))))),
  xmlelement(name "cac:AccountingCustomerParty",xmlelement(name "cac:Party",
    xmlelement(name "cac:PartyName",xmlelement(name "cbc:Name",'Fictional customer')))),
  xmlelement(name "cac:TaxTotal",xmlelement(name "cbc:TaxAmount",xmlattributes(cur AS "currencyID"),tax)),
  xmlelement(name "cac:LegalMonetaryTotal",
   xmlelement(name "cbc:LineExtensionAmount",xmlattributes(cur AS "currencyID"),gross-tax),
   xmlelement(name "cbc:TaxExclusiveAmount",xmlattributes(cur AS "currencyID"),gross-tax),
   xmlelement(name "cbc:TaxInclusiveAmount",xmlattributes(cur AS "currencyID"),gross),
   xmlelement(name "cbc:PrepaidAmount",xmlattributes(cur AS "currencyID"),paid),
   xmlelement(name "cbc:PayableAmount",xmlattributes(cur AS "currencyID"),gross-paid)),
  (SELECT xmlagg(xmlelement(name "cac:InvoiceLine",
    xmlelement(name "cbc:ID",pos),xmlelement(name "cbc:InvoicedQuantity",xmlattributes('C62' AS "unitCode"),line->>'qty'),
    xmlelement(name "cbc:LineExtensionAmount",xmlattributes(cur AS "currencyID"),line->>'net'),
    xmlelement(name "cac:TaxTotal",xmlelement(name "cbc:TaxAmount",xmlattributes(cur AS "currencyID"),line->>'tax')),
    xmlelement(name "cac:Item",xmlelement(name "cbc:Name",line->>'name')),
    xmlelement(name "cac:Price",xmlelement(name "cbc:PriceAmount",xmlattributes(cur AS "currencyID"),
     round((line->>'net')::numeric/(line->>'qty')::numeric,6)))) ORDER BY pos)
    FROM jsonb_array_elements(data->'lines') WITH ORDINALITY AS lines(line,pos)))::text
 FROM invoice
$$;

CREATE FUNCTION desk_documents(t uuid,b uuid,who uuid,cmd jsonb) RETURNS jsonb LANGUAGE plpgsql AS $$
DECLARE
 role_name text:=desk_guard(t,b,who); market text:=desk_country(t,b); zone text:=desk_zone(t,b);
 action text:=cmd->>'action'; payload jsonb:=cmd-ARRAY['action','branch','id'];
 document clinic_entries; tax_id text:=cmd->>'taxId'; d date; record_id uuid;
BEGIN
 PERFORM clinic_lock(t);
 PERFORM clinic_require(market IN ('IN','SA','AE','GB'),'Select a supported jurisdiction.','P4000','MARKET_UNSUPPORTED','branch');
 IF action='profile' THEN
   PERFORM clinic_require(role_name='admin','Access denied.','P4003','FORBIDDEN');
   PERFORM clinic_require(CASE market
     WHEN 'IN' THEN tax_id ~ '^[0-9]{2}[A-Z]{5}[0-9]{4}[A-Z][0-9A-Z]Z[0-9A-Z]$'
     WHEN 'SA' THEN tax_id ~ '^3[0-9]{13}3$'
     WHEN 'AE' THEN tax_id ~ '^[0-9]{15}$'
     ELSE tax_id ~ '^(GB)?([0-9]{9}|[0-9]{12})$' END,
     'Check the registration number format for this market.','P4000','REGISTRATION_FORMAT','taxId');
   PERFORM clinic_require(cmd->>'locale' IN ('en','ar') AND length(btrim(cmd->>'legalName'))>=2 AND length(btrim(cmd->>'address'))>=3,
     'Check legal name, address and document language.','P4000','PROFILE_INCOMPLETE','legalName');
   d:=(cmd->>'day')::date;
   PERFORM clinic_require(NOT EXISTS(SELECT FROM desk_records WHERE tenant_id=t AND branch=b AND kind='profile' AND business_day>=d),
     'Choose a later effective date.','P4009','PROFILE_DATE_CONFLICT','day');
   payload:=payload||jsonb_build_object('market',market,'currency',clinic_currency(t,b),'zone',zone);
 ELSE
   SELECT * INTO document FROM clinic_entries WHERE tenant_id=t AND branch=b AND id=(cmd->>'id')::uuid FOR UPDATE;
   PERFORM clinic_require(FOUND AND document.version=(cmd->>'version')::bigint,
     'Reload this document.','P4009','VERSION_CONFLICT','version');
   d:=(document.created AT TIME ZONE zone)::date;
   PERFORM clinic_require(desk_profile(t,b,d) IS NOT NULL,'Set up this branch first.','P4009','PROFILE_REQUIRED','branch');
   IF action='invoiceXml' THEN
     PERFORM clinic_require(document.kind='invoice' AND role_name IN ('admin','billing'),'Select a billing document.','P4003','FORBIDDEN');
     SELECT detail->'profile' INTO payload FROM desk_records WHERE tenant_id=t AND branch=b AND source_id=document.id
       AND kind='review' AND detail->>'version'=document.version::text;
     PERFORM clinic_require(FOUND,'Review this invoice version first.','P4009','REVIEW_MISSING','id');
     RETURN jsonb_build_object('id',document.id,'xml',desk_invoice_xml(document,payload,d));
   END IF;
   IF document.kind='prescription' THEN
     PERFORM clinic_require(role_name='vet' AND document.provider=who AND document.state IN ('authorised','partial','filled'),'Prescriber review required.','P4003','FORBIDDEN');
     PERFORM clinic_require(cmd->>'route'='Prescriber' AND length(btrim(document.detail->>'route'))>0 AND length(btrim(document.detail->>'frequency'))>0
        AND document.detail?'through' AND length(btrim(cmd->>'licence'))>1,
        'Enter professional registration and review route, frequency and validity.','P4000','PRESCRIPTION_REVIEW_REQUIRED','licence');
   ELSE
     PERFORM clinic_require(role_name IN ('admin','billing') AND ((document.kind='invoice' AND document.state NOT IN ('quoted','cancelled')) OR document.kind='refund'),
       'Choose an issued invoice or credit.','P4003','FORBIDDEN');
     PERFORM clinic_require(CASE market WHEN 'IN' THEN cmd->>'route' IN ('IRN','GST review')
       WHEN 'SA' THEN cmd->>'route' IN ('Clearance','Reporting')
       WHEN 'AE' THEN cmd->>'route' IN ('ASP','VAT review') ELSE cmd->>'route'='VAT review' END,
       'Choose a review path for this country.','P4000','FILING_ROUTE_INVALID','route');
     IF cmd->>'route'='IRN' THEN
       PERFORM clinic_require(cmd->>'reference' ~ '^[a-fA-F0-9]{64}$','Enter the IRN from the external system.','P4000','INVALID_IRN','reference');
     END IF;
   END IF;
   PERFORM clinic_require(length(btrim(cmd->>'reference'))>1 AND length(btrim(cmd->>'note'))>1,'Enter a reference and review notes.','P4000','REVIEW_REQUIRED','note');
   PERFORM clinic_require(NOT EXISTS(SELECT FROM desk_records WHERE tenant_id=t AND kind='review' AND source_id=document.id AND detail->>'version'=document.version::text),
     'This version has already been reviewed.','P4009','ALREADY_REVIEWED','id');
   payload:=payload||jsonb_build_object('profile',desk_profile(t,b,d),'market',market,'label',document.label,'currency',document.currency,
     'amount',document.amount,'sourceState',document.state,'snapshot',document.detail-ARRAY['commission','notes','patientAlerts','weightKg']);
 END IF;
 INSERT INTO desk_records(tenant_id,branch,kind,source_id,actor,business_day,detail)
 VALUES(t,b,action,document.id,who,d,payload) RETURNING id INTO record_id;
 RETURN jsonb_build_object('id',record_id,'state',action);
END $$;

-- One branch and one role-visible section per request. Each result is bounded in PostgreSQL.
CREATE FUNCTION desk_rows(t uuid,b uuid,who uuid,section text,lo date,hi date,search text,skip_rows bigint,take_rows bigint)
RETURNS SETOF jsonb LANGUAGE plpgsql STABLE AS $$
DECLARE r text:=desk_guard(t,b,who); zone text:=desk_zone(t,b);
 floor_at timestamptz:=lo::timestamp AT TIME ZONE zone; ceil_at timestamptz:=(hi+1)::timestamp AT TIME ZONE zone;
BEGIN
 PERFORM clinic_require(CASE
  WHEN section IN ('balances','rates','earnings','trial','closings') THEN r IN ('admin','billing')
  WHEN section='stock' THEN r IN ('admin','inventory')
  WHEN section='documents' THEN r IN ('admin','billing','vet')
  WHEN section IN ('sources','jobs') THEN true
  ELSE false END,'Unavailable section.','P4003','FORBIDDEN','section');
 IF section='balances' THEN
    RETURN QUERY SELECT jsonb_build_object('id',x.id,'label',x.label,'state',x.state,'version',x.version,'amount',x.due::text,
       'owner',x.owner_due::text,'insurer',CASE WHEN x.insurer_share IS NOT NULL THEN x.insurer_due::text END,
       'share',x.insurer_share::text,'at',x.created,'total',x.amount::text)
    FROM desk_balances x WHERE x.tenant_id=t AND x.branch=b AND x.due>0 AND strpos(lower(x.label),search)>0
    ORDER BY x.created,x.id LIMIT take_rows OFFSET skip_rows;
 ELSIF section='trial' THEN
   RETURN QUERY WITH parts AS (
     SELECT p.account,p.dr,p.cr FROM clinic_journal j CROSS JOIN LATERAL
       (VALUES(j.debit,j.amount,0::numeric),(j.credit,0::numeric,j.amount)) AS p(account,dr,cr)
     WHERE j.tenant_id=t AND j.branch=b AND j.created>=floor_at AND j.created<ceil_at)
   SELECT jsonb_build_object('id',account,'label',account,'debit',sum(dr)::text,'credit',sum(cr)::text,'amount',(sum(dr)-sum(cr))::text)
    FROM parts WHERE strpos(lower(account),search)>0 GROUP BY account ORDER BY account LIMIT take_rows OFFSET skip_rows;
 ELSIF section='stock' THEN
   RETURN QUERY SELECT jsonb_build_object('id',e.id,'label',e.label,'version',e.version,'product',p.name,'quantity',s.available,
     'state',CASE WHEN e.state='recalled' THEN 'recalled' WHEN (e.detail->>'through')::date<(now() AT TIME ZONE zone)::date THEN 'expired' ELSE e.state END,
     'expiry',e.detail->>'through','unit',desk_price(t,b,e.id)::text,'amount',(desk_price(t,b,e.id)*s.available)::text)
    FROM clinic_stock s JOIN clinic_entries e ON e.tenant_id=s.tenant_id AND e.id=s.lot
    JOIN master_entries p ON p.tenant_id=t AND p.id=(e.detail->>'product')::uuid
    WHERE s.tenant_id=t AND s.branch=b AND s.available>0 AND strpos(lower(e.label||' '||p.name),search)>0
    ORDER BY e.detail->>'through',e.id LIMIT take_rows OFFSET skip_rows;
 ELSIF section='closings' THEN
   RETURN QUERY SELECT jsonb_build_object('id',d.id,'label',d.business_day,'actor',u.name,'amount',d.amount::text,
    'expected',d.detail->>'expected','variance',d.detail->>'variance','note',d.detail->>'note')
   FROM desk_records d JOIN app_users u ON u.tenant_id=t AND u.id=d.actor
   WHERE d.tenant_id=t AND d.branch=b AND d.kind='close' AND d.business_day BETWEEN lo AND hi
     AND strpos(lower(d.detail->>'note'||' '||u.name),search)>0
   ORDER BY d.business_day DESC LIMIT take_rows OFFSET skip_rows;
 ELSIF section='jobs' THEN
   RETURN QUERY SELECT jsonb_build_object('id',j.id,'label',e.label,'kind',j.kind,'state',j.state,'version',j.version,'at',j.updated,
     'attempts',j.attempts,'reference',j.result->>'reference','url',j.result->>'url','reason',j.reason,'outcome',j.result#>>'{record,outcome}','providerStatus',j.result->>'status')
   FROM exchange_jobs j JOIN clinic_entries e ON e.tenant_id=t AND e.id=j.source_id
   WHERE j.tenant_id=t AND j.branch=b AND j.created>=floor_at AND j.created<ceil_at
    AND (clinic_form()->e.kind->'read')?r AND (r NOT IN ('billing','inventory') OR j.kind IN ('payment','claim'))
    AND strpos(lower(e.label||' '||j.kind||' '||j.state),search)>0
   ORDER BY j.created DESC,j.id LIMIT take_rows OFFSET skip_rows;
 ELSE
   RETURN QUERY SELECT jsonb_build_object('id',e.id,'label',e.label,'state',e.state,'version',e.version,'kind',e.kind,'at',e.created,
      'provider',u.name,'amount',CASE WHEN e.kind='invoice' AND section='sources' THEN (e.amount-(e.detail->>'paid')::numeric)::text ELSE e.amount::text END)
     || CASE section
       WHEN 'rates' THEN jsonb_build_object('category',e.detail->>'category','effective',e.detail->>'effective','through',e.detail->>'through','base',m.name,
         'payer',payer.name,'species',sp.name)
       WHEN 'earnings' THEN jsonb_build_object('invoice',i.label)
       WHEN 'documents' THEN jsonb_build_object('review',report.detail->>'reference','route',report.detail->>'route','reviewer',reviewer.name,
         'profile',coalesce(report.detail->'profile',desk_profile(t,b,(e.created AT TIME ZONE zone)::date)),'tax',e.detail->>'taxTotal',
         'validUntil',e.detail->>'through','administration',e.detail->>'route','frequency',e.detail->>'frequency','licence',report.detail->>'licence','lines',(SELECT jsonb_agg(line-ARRAY['commission','rule','basis']) FROM jsonb_array_elements(e.detail->'lines') line),
         'note',report.detail->>'note')
       ELSE jsonb_build_object('channel',e.detail->>'method','due',e.starts) END
   FROM clinic_entries e
   LEFT JOIN app_users u ON u.tenant_id=t AND u.id=e.provider
   LEFT JOIN master_entries m ON m.tenant_id=t AND m.id::text=e.detail->>'base'
   LEFT JOIN master_entries payer ON payer.tenant_id=t AND payer.id::text=e.detail->>'payer'
   LEFT JOIN master_entries sp ON sp.tenant_id=t AND sp.id::text=e.detail->>'species'
   LEFT JOIN clinic_entries i ON i.tenant_id=t AND i.id=e.ref
   LEFT JOIN desk_records report ON report.tenant_id=t AND report.source_id=e.id AND report.kind='review' AND report.detail->>'version'=e.version::text
   LEFT JOIN app_users reviewer ON reviewer.tenant_id=t AND reviewer.id=report.actor
   WHERE e.tenant_id=t AND e.branch=b AND strpos(lower(concat_ws(' ',e.label,u.name,m.name,i.label)),search)>0
   AND (section<>'sources' OR NOT EXISTS (SELECT FROM exchange_jobs j WHERE j.tenant_id=t AND j.source_id=e.id AND j.source_version=e.version AND j.state<>'cancelled'))
   AND (section='rates' OR (e.created>=floor_at AND e.created<ceil_at))
   AND CASE section
      WHEN 'earnings' THEN e.kind='earning'
      WHEN 'rates' THEN e.kind='rate' AND e.detail->>'effective'<=hi::text AND coalesce(e.detail->>'through','9999-12-31')>=lo::text
      WHEN 'documents' THEN CASE WHEN r='vet' THEN e.kind='prescription' AND e.provider=who AND e.state IN ('authorised','partial','filled')
        ELSE (e.kind='invoice' AND e.state NOT IN ('quoted','cancelled')) OR e.kind='refund' END
      WHEN 'sources' THEN (clinic_form()->e.kind->'read')?r AND (
       (r IN ('billing','admin') AND ((e.kind='invoice' AND e.state IN ('issued','partial')) OR (e.kind='claim' AND e.state='authorised')))
       OR (r IN ('vet','nurse','admin') AND e.kind='lab' AND e.state='processing')
       OR (r IN ('reception','vet','nurse','admin') AND e.kind='message' AND e.state='queued' AND e.detail->>'method'='WhatsApp'))
      ELSE false END
   ORDER BY e.created DESC,e.id LIMIT take_rows OFFSET skip_rows;
 END IF;
END $$;

-- Standard exchange uses opaque identifiers. No owner contacts or free-text histories leave the clinic.
CREATE FUNCTION desk_exchange(t uuid,b uuid,who uuid,cmd jsonb) RETURNS jsonb LANGUAGE plpgsql AS $$
DECLARE r text:=desk_guard(t,b,who); action text:=cmd->>'action'; e clinic_entries; job exchange_jobs;
 kind_name text; packet jsonb:=cmd->'resource'; output jsonb; ref text; patient text; order_ref text;
BEGIN
 PERFORM clinic_lock(t);
 IF action='queue' THEN
   SELECT * INTO e FROM clinic_entries WHERE tenant_id=t AND branch=b AND id=(cmd->>'id')::uuid FOR UPDATE;
   PERFORM clinic_require(FOUND AND e.version=(cmd->>'version')::bigint,'Reload the source.','P4009','VERSION_CONFLICT','version');
   kind_name:=CASE
    WHEN e.kind='lab' AND e.state='processing' AND r IN ('admin','vet','nurse') THEN 'diagnostic'
    WHEN e.kind='claim' AND e.state='authorised' AND r IN ('admin','billing') THEN 'claim'
    WHEN e.kind='message' AND e.state='queued' AND e.detail->>'method'='WhatsApp' AND length(e.detail->>'authority')>0 AND r IN ('admin','vet','nurse','reception') THEN 'whatsapp'
    WHEN e.kind='invoice' AND e.state IN ('issued','partial') AND r IN ('admin','billing') THEN 'payment' END;
   PERFORM clinic_require(kind_name IS NOT NULL,'Check role and source status.','P4003','ACTION_FORBIDDEN','id');
   IF kind_name='payment' THEN
     PERFORM clinic_require(e.currency IN ('INR','AED','SAR','GBP') AND EXISTS(SELECT FROM desk_balances WHERE tenant_id=t AND id=e.id AND owner_due>0),
       'There is no supported outstanding owner balance.','P4009','NO_OWNER_BALANCE','id');
   END IF;
   PERFORM clinic_require(NOT EXISTS(SELECT FROM exchange_jobs WHERE tenant_id=t AND source_id=e.id AND source_version=e.version AND state<>'cancelled'),
     'This version is already queued.','P4009','EXCHANGE_EXISTS','id');
   INSERT INTO exchange_jobs(tenant_id,branch,source_id,source_version,kind,actor,state,available_at)
    VALUES(t,b,e.id,e.version,kind_name,who,CASE WHEN kind_name IN ('claim','diagnostic') THEN 'ready' ELSE 'queued' END,
    CASE WHEN kind_name='whatsapp' THEN greatest(now(),e.starts) ELSE now() END) RETURNING * INTO job;
 ELSE
   SELECT * INTO job FROM exchange_jobs WHERE tenant_id=t AND branch=b AND id=(cmd->>'id')::uuid FOR UPDATE;
   PERFORM clinic_require(FOUND AND job.version=(cmd->>'version')::bigint,'Reload the exchange.','P4009','VERSION_CONFLICT','version');
   PERFORM clinic_require(CASE WHEN job.kind='diagnostic' THEN r IN ('admin','vet','nurse')
      WHEN job.kind='whatsapp' THEN r IN ('admin','vet','nurse','reception') ELSE r IN ('admin','billing') END,'Access denied.','P4003','FORBIDDEN');
   SELECT * INTO STRICT e FROM clinic_entries WHERE tenant_id=t AND id=job.source_id FOR UPDATE;
   IF action='cancel' THEN
     PERFORM clinic_require(job.state IN ('queued','failed') OR (job.state='ready' AND job.kind IN ('diagnostic','claim')),
       'Only pending, unprocessed work can be cancelled.','P4009','ACTION_UNAVAILABLE','id');
     UPDATE exchange_jobs SET state='cancelled',version=version+1,updated=now() WHERE id=job.id RETURNING * INTO job;
   ELSIF action='retry' THEN
     PERFORM clinic_require(job.state='failed' AND e.version=job.source_version AND job.attempts<5,'Verify this exchange before retrying.','P4009','ACTION_UNAVAILABLE','id');
     UPDATE exchange_jobs SET state='queued',reason=NULL,version=version+1,updated=now(),available_at=now() WHERE id=job.id RETURNING * INTO job;
   ELSE
     PERFORM clinic_require(job.state='ready' AND job.kind IN ('diagnostic','claim') AND job.source_version=e.version,
       'Source changed or exchange already processed.','P4009','SOURCE_CHANGED','id');
     patient:='Patient/'||e.patient::text;
     IF action='export' THEN
       IF job.kind='diagnostic' THEN
          packet:=jsonb_build_object('resourceType','ServiceRequest','id',e.id,'status','active','intent','order',
            'identifier',jsonb_build_array(jsonb_build_object('system','urn:ietf:rfc:3986','value','urn:uuid:'||job.id::text)),
            'code',jsonb_build_object('text',(SELECT name FROM master_entries WHERE tenant_id=t AND id=(e.detail->>'test')::uuid)),
            'subject',jsonb_build_object('reference',patient),'authoredOn',e.created);
       ELSE
          packet:=jsonb_build_object('resourceType','Claim','id',e.id,'status','active','use','claim','created',e.created,
           'type',jsonb_build_object('coding',jsonb_build_array(jsonb_build_object('system','http://terminology.hl7.org/CodeSystem/claim-type','code','professional'))),
           'patient',jsonb_build_object('reference',patient),'provider',jsonb_build_object('reference','Organization/'||b::text),
           'priority',jsonb_build_object('coding',jsonb_build_array(jsonb_build_object('system','http://terminology.hl7.org/CodeSystem/processpriority','code','normal'))),
           'insurance',jsonb_build_array(jsonb_build_object('sequence',1,'focal',true,'coverage',jsonb_build_object('reference','Coverage/'||e.id::text))),
           'total',jsonb_build_object('currency',e.currency,'value',e.amount));
       END IF;
       RETURN jsonb_build_object('id',job.id,'state','exported','resource',packet);
     END IF;
     ref:=packet->>'id';
     PERFORM clinic_require(action='import' AND jsonb_typeof(packet)='object' AND ref ~ '^[A-Za-z0-9.-]{1,64}$'
       AND NOT EXISTS(SELECT FROM exchange_jobs WHERE tenant_id=t AND kind=job.kind AND result->>'reference'=ref),
       'Check the inbound resource ID and previous submissions.','P4000','RESOURCE_ID_INVALID','resource');
     IF job.kind='diagnostic' THEN
       order_ref:='ServiceRequest/'||e.id::text;
       PERFORM clinic_require(packet->>'resourceType'='DiagnosticReport' AND packet->>'status'='final' AND packet#>>'{subject,reference}'=patient
         AND jsonb_array_length(packet->'basedOn')=1 AND packet#>>'{basedOn,0,reference}'=order_ref AND jsonb_typeof(packet->'conclusion')='string'
         AND length(btrim(packet->>'conclusion')) BETWEEN 1 AND 8000,'Match the patient, order and final report.','P4000','REPORT_MISMATCH','resource');
       output:=hospital_command(t,who,'result',jsonb_build_object('fields',jsonb_build_object('ref',e.id,'name','Report '||ref,'externalId',ref,'body',packet->>'conclusion','flag',cmd->>'priority')));
     ELSE
       PERFORM clinic_require(packet->>'resourceType'='ClaimResponse' AND packet->>'status'='active' AND packet->>'outcome' IN ('complete','error')
         AND packet#>>'{patient,reference}'=patient AND packet#>>'{request,reference}'='Claim/'||e.id::text,
         'Match the patient and original claim.','P4000','CLAIM_MISMATCH','resource');
       output:=hospital_command(t,who,'claim',jsonb_build_object('id',e.id,'version',e.version,'move','submitted'));
       output:=output||jsonb_build_object('outcome',packet->>'outcome');
     END IF;
     UPDATE exchange_jobs SET state='completed',result=jsonb_build_object('reference',ref,'record',output),updated=now(),version=version+1 WHERE id=job.id RETURNING * INTO job;
   END IF;
 END IF;
 RETURN jsonb_build_object('id',job.id,'state',job.state,'kind',job.kind,'record',output);
END $$;

-- Only the private test bridge may claim work. A stale lease cannot post money.
CREATE FUNCTION desk_broker(t uuid,cmd jsonb) RETURNS jsonb LANGUAGE plpgsql AS $$
DECLARE j exchange_jobs; e clinic_entries; paid numeric; op text:=cmd->>'action'; ref text:=cmd->>'reference'; response jsonb; next_state text;
BEGIN
 PERFORM clinic_lock(t);
 IF op='take' THEN
   SELECT * INTO j FROM exchange_jobs WHERE tenant_id=t AND kind=cmd->>'kind' AND available_at<=now()
     AND (state='queued' OR state='working' OR (state='ready' AND kind='payment'))
    ORDER BY available_at,id LIMIT 1 FOR UPDATE SKIP LOCKED;
   IF NOT FOUND THEN RETURN '{}'::jsonb; END IF;
 ELSE
   SELECT * INTO j FROM exchange_jobs WHERE tenant_id=t AND id=(cmd->>'id')::uuid AND state='working' AND lease=(cmd->>'lease')::uuid AND available_at>now() FOR UPDATE;
   PERFORM clinic_require(FOUND,'Lease expired.','P4009','LEASE_EXPIRED','lease');
 END IF;
 SELECT * INTO STRICT e FROM clinic_entries WHERE tenant_id=t AND id=j.source_id FOR UPDATE;
 IF e.version<>j.source_version OR NOT EXISTS(SELECT FROM app_users WHERE tenant_id=t AND id=j.actor AND active AND (desk_branch IS NULL OR desk_branch=j.branch)) THEN
    next_state:=CASE WHEN j.attempts>0 THEN 'uncertain' ELSE 'cancelled' END;
 ELSIF op='take' AND j.state='working' AND j.kind='whatsapp' THEN next_state:='uncertain';
 ELSIF op='take' THEN
    UPDATE exchange_jobs SET state='working',lease=gen_random_uuid(),attempts=attempts+1,updated=now(),version=version+1,available_at=now()+interval '90 seconds'
      WHERE id=j.id RETURNING * INTO j;
    SELECT owner_due INTO paid FROM desk_balances WHERE tenant_id=t AND id=e.id;
    RETURN jsonb_build_object('id',j.id,'lease',j.lease,'kind',j.kind,'amountMinor',(paid*100)::bigint,'currency',e.currency,
       'reference',j.result->>'reference','testOnly',true);
 ELSIF op IN ('failed','uncertain') THEN
    next_state:=op;
 ELSIF op='accepted' AND j.kind='whatsapp' THEN
    PERFORM clinic_require(ref ~ '^wamid[.][A-Za-z0-9_+=/-]{1,240}$','Invalid provider acknowledgement.','P4000','INVALID_PROVIDER_RECEIPT','reference');
    next_state:='completed';j.result:=jsonb_build_object('reference',ref,'status','sandbox_accepted');
 ELSIF j.kind='payment' AND op IN ('ready','paid','expired') THEN
    SELECT owner_due INTO paid FROM desk_balances WHERE tenant_id=t AND id=e.id;
    PERFORM clinic_require(ref ~ '^cs_test_[a-zA-Z0-9_]+$' AND (j.result->>'reference' IS NULL OR j.result->>'reference'=ref)
      AND cmd->'live'='false'::jsonb AND cmd->>'client'=j.id::text AND cmd->>'currency'=e.currency AND (cmd->>'amountMinor')::bigint=paid*100,
      'Test checkout does not match the original balance.','P4009','CHECKOUT_MISMATCH','reference');
    IF op='ready' THEN
       PERFORM clinic_require(cmd->>'url' LIKE 'https://checkout.stripe.com/%','Invalid test checkout URL.','P4000','INVALID_CHECKOUT','url');
       j.result:=jsonb_build_object('reference',ref,'url',cmd->>'url');next_state:='ready';
    ELSIF op='expired' THEN
       next_state:='cancelled';j.result:=jsonb_build_object('reference',ref);
    ELSE
       -- Sandbox money never posts to the actual clinic journal.
       j.result:=jsonb_build_object('reference',ref,'status','test_payment_confirmed','amountMinor',cmd->'amountMinor','currency',e.currency);
       next_state:='completed';
    END IF;
 ELSE PERFORM clinic_require(false,'Unexpected provider action.','P4000','INVALID_ACTION','action');
 END IF;
 UPDATE exchange_jobs SET state=next_state,result=j.result,lease=NULL,updated=now(),version=version+1,available_at=now()+interval '30 seconds',
  reason=CASE next_state WHEN 'uncertain' THEN 'Review provider state before retrying' WHEN 'failed' THEN 'Provider rejected request' WHEN 'cancelled' THEN 'Source changed or checkout expired' END
  WHERE tenant_id=t AND id=j.id;
 INSERT INTO audit_events(tenant_id,actor,action,entity_type,entity_id,summary,request_id)
 VALUES(t,'Sandbox bridge','exchange.'||next_state,'exchange',j.id::text,'Sandbox exchange status recorded',nullif(current_setting('app.request_id',true),'')::uuid);
 PERFORM pg_notify('vet_changes',t::text);
 RETURN jsonb_build_object('state',next_state);
END $$;
