-- Preserve SQLSTATE for existing clients. Send explicit machine-readable rule
-- identifiers to the API. Display text is never used for classification.
CREATE FUNCTION clinic_require(ok boolean,reason text,sql_state text,rule_id text,field_name text DEFAULT NULL)
RETURNS void LANGUAGE plpgsql AS $$
BEGIN
 IF ok IS NOT TRUE THEN
  RAISE EXCEPTION USING ERRCODE=sql_state,MESSAGE=reason,
   DETAIL=jsonb_build_object('rule',rule_id,'field',field_name)::text;
 END IF;
END $$;

CREATE OR REPLACE FUNCTION clinic_guard_visit() RETURNS trigger LANGUAGE plpgsql AS $$
DECLARE d jsonb:=NEW.data; t uuid:=NEW.tenant_id; b uuid; p uuid; pet uuid; lo timestamptz; hi timestamptz;
BEGIN
 IF NEW.status IN ('cancelled','no_show') THEN RETURN NEW; END IF;
 IF TG_OP='UPDATE' AND OLD.status IN ('cancelled','no_show') AND EXISTS(
    SELECT FROM clinic_entries WHERE tenant_id=t AND kind='queue' AND detail->>'visit'=NEW.id::text) THEN
  PERFORM clinic_require(false,'Create a new visit after cancelling an arrival.','P4009','APPOINTMENT_CANCELLED','status');
 END IF;
 IF TG_OP='UPDATE' AND (d - ARRAY['service','preparation','booking_channel'])=(OLD.data - ARRAY['service','preparation','booking_channel'])
    AND OLD.status IN ('requested','arrived','confirmed') THEN RETURN NEW; END IF;
 PERFORM clinic_lock(t);
 b:=(d->>'branch_id')::uuid; p:=NULLIF(d->>'clinician_id','')::uuid; pet:=(d->>'patient_id')::uuid;
 PERFORM clinic_require(clinic_currency(t,b) IS NOT NULL AND EXISTS(SELECT 1 FROM animals WHERE tenant_id=t AND id=pet),'Select a patient and branch in this clinic.','P4000','VISIT_PATIENT_INVALID','data.patient_id');
 PERFORM clinic_require(p IS NULL OR EXISTS(SELECT 1 FROM app_users WHERE tenant_id=t AND id=p AND active AND role='vet'),'Select an active veterinarian.','P4000','CLINICIAN_INVALID','data.clinician_id');
 PERFORM clinic_require((d->>'duration_minutes') ~ '^[0-9]{1,4}(\.0+)?$' AND (d->>'duration_minutes')::numeric BETWEEN 1 AND 1440,'Use a duration of 1 to 1440 whole minutes.','P4000','DURATION_INVALID','data.duration_minutes');
 lo:=(d->>'starts_at')::timestamptz; hi:=lo+(d->>'duration_minutes')::numeric*interval '1 minute';
 PERFORM clinic_require(isfinite(lo) AND clinic_free(t,b,p,pet,lo,hi,d->>'resource_ids',NEW.id),'The patient, doctor, site or room is unavailable for this time.','P4009','APPT_SLOT_UNAVAILABLE','data.starts_at');
 IF EXISTS(SELECT 1 FROM clinic_entries WHERE tenant_id=t AND kind='shift' AND provider=p) THEN
  PERFORM clinic_require(EXISTS(SELECT 1 FROM clinic_entries WHERE tenant_id=t AND kind='shift' AND provider=p AND branch=b AND state='published' AND starts<=lo AND ends>=hi),
  'Choose a time within a published doctor shift at this branch.','P4009','OUTSIDE_DOCTOR_SHIFT','data.starts_at');
 END IF;
 RETURN NEW;
END $$;

CREATE OR REPLACE FUNCTION clinic_quote(e clinic_entries,day_of date) RETURNS clinic_entries LANGUAGE plpgsql AS $$
DECLARE
 item jsonb; m master_entries; policy clinic_entries; rule clinic_entries; rate clinic_entries; d jsonb:=e.detail;
 digits int:=clinic_digits(e.currency); species_id uuid; rows_json jsonb:='[]'; units int;
 price numeric; gross numeric; net numeric; tax numeric; reduction numeric; pct numeric; due numeric; fee numeric;
 total numeric:=0; taxes numeric:=0; owner uuid; tax_id uuid; discount_id uuid;
BEGIN
 PERFORM clinic_require(CASE WHEN jsonb_typeof(d->'lines')='array' THEN jsonb_array_length(d->'lines') BETWEEN 1 AND 50 ELSE false END,'Add 1 to 50 service lines.','P4000','LINES_REQUIRED','fields.lines');
 SELECT a.owner_id,s.id INTO owner,species_id FROM animals a LEFT JOIN master_entries s ON s.tenant_id=a.tenant_id AND s.kind='species' AND lower(s.name)=lower(a.species)
 WHERE a.tenant_id=e.tenant_id AND a.id=e.patient;
 SELECT * INTO policy FROM clinic_entries WHERE tenant_id=e.tenant_id AND kind='policy' AND branch=e.branch AND detail->>'effective'<=day_of::text
 ORDER BY detail->>'effective' DESC LIMIT 1;
 FOR item IN SELECT value FROM jsonb_array_elements(d->'lines') LOOP
  PERFORM clinic_require(jsonb_typeof(item)='object','Provide a service line.','P4000','INVALID_LINE','fields.lines');
  PERFORM clinic_require(item-ARRAY['tariff','qty']='{}'::jsonb,'Unknown service line field.','P4000','UNKNOWN_FIELD','fields.lines');
  PERFORM clinic_require(item->>'qty' ~ '^[1-9][0-9]{0,3}$','Select a quantity between 1 and 9999.','P4000','LINE_QUANTITY_INVALID','fields.lines');
  units:=(item->>'qty')::int;
  SELECT a.* INTO m FROM master_entries a JOIN master_entries b ON b.tenant_id=a.tenant_id AND b.id=a.parent_id AND b.active
   WHERE a.tenant_id=e.tenant_id AND a.kind='tariffs' AND a.active AND a.id=(item->>'tariff')::uuid;
  PERFORM clinic_require(FOUND,'Select an active service tariff.','P4000','TARIFF_INVALID','fields.lines');
  BEGIN
   SELECT r.* INTO STRICT rate FROM clinic_entries r WHERE r.tenant_id=e.tenant_id AND r.kind='rate' AND r.branch=e.branch AND r.state='active'
    AND r.detail->>'base'=m.id::text AND r.detail->>'effective'<=day_of::text AND coalesce(r.detail->>'through','9999-12-31')>=day_of::text
    AND (r.provider IS NULL OR r.provider=e.provider) AND (NOT r.detail?'species' OR r.detail->>'species'=species_id::text)
    AND (NOT r.detail?'payer' OR r.detail->>'payer'=d->>'payer')
    ORDER BY ((r.provider IS NOT NULL)::int+(r.detail?'species')::int+(r.detail?'payer')::int) DESC,r.detail->>'effective' DESC FETCH FIRST ROW WITH TIES;
  EXCEPTION WHEN no_data_found THEN rate:=NULL;
   WHEN too_many_rows THEN PERFORM clinic_require(false,'Two prices have equal priority. Deactivate the conflicting rate.','P4009','RATE_AMBIGUOUS','fields.lines');
  END;
  PERFORM clinic_require(rate.id IS NOT NULL OR e.currency=clinic_currency(e.tenant_id,e.tenant_id),'Configure a local rate for this service and currency first.','P4000','LOCAL_RATE_REQUIRED','fields.lines');
  price:=coalesce(rate.amount,m.amount);
  tax_id:=coalesce(d->>'tax',rate.detail->>'tax')::uuid; discount_id:=coalesce(d->>'discount',rate.detail->>'discount')::uuid;
  SELECT amount INTO pct FROM master_entries WHERE tenant_id=e.tenant_id AND kind='taxes' AND active AND id=tax_id;
  PERFORM clinic_require(pct IS NOT NULL OR tax_id IS NULL,'Recheck the tax configured on this rate.','P4000','RATE_TAX_INVALID','fields.tax');
  SELECT amount INTO reduction FROM master_entries WHERE tenant_id=e.tenant_id AND kind='discounts' AND active AND id=discount_id;
  PERFORM clinic_require(reduction IS NOT NULL OR discount_id IS NULL,'Recheck the discount configured on this rate.','P4000','RATE_DISCOUNT_INVALID','fields.discount');
  gross:=price*units; reduction:=round(gross*coalesce(reduction,0)/100,digits); net:=gross-reduction;
  IF policy.detail->>'taxMode'='Inclusive' THEN
    tax:=round(net*coalesce(pct,0)/(100+coalesce(pct,0)),digits); net:=net-tax;
  ELSE tax:=round(net*coalesce(pct,0)/100,digits); END IF;
  due:=net+tax; total:=total+due; taxes:=taxes+tax;
  SELECT * INTO rule FROM clinic_entries WHERE tenant_id=e.tenant_id AND branch=e.branch AND kind='rule' AND state='active' AND provider=e.provider
   AND detail->>'effective'<=day_of::text AND (NOT detail?'service' OR detail->>'service'=m.parent_id::text)
   ORDER BY (detail?'service') DESC, detail->>'effective' DESC LIMIT 1;
  fee:=round((rule.detail->>'value')::numeric * CASE WHEN rule.detail->>'method'='Fixed' THEN units
     WHEN rule.detail->>'calculation'='Net' THEN net/100 ELSE gross/100 END,digits);
  rows_json:=rows_json||jsonb_build_object('tariff',m.id,'name',m.name,'qty',units,'price',price,'rate',rate.id,'discount',reduction,
    'tax',tax,'net',net,'total',due,'rule',rule.id,'basis',rule.detail->>'basis','commission',coalesce(fee,0));
 END LOOP;
 PERFORM clinic_require(total>0,'The invoice must have a positive total.','P4000','INVOICE_TOTAL_INVALID','fields.lines');
 e.amount:=total;
 e.detail:=d||jsonb_build_object('lines',rows_json,'taxTotal',taxes,'prefix',coalesce(policy.detail->>'prefix','INV'),'footer',policy.detail->>'footer','owner',owner,'paid',0,'refunded',0);
 RETURN e;
END $$;

CREATE OR REPLACE FUNCTION clinic_bill(e clinic_entries) RETURNS void LANGUAGE plpgsql AS $$
DECLARE bill clinic_entries; receipt clinic_entries; dep clinic_entries; t uuid:=e.tenant_id;
 inv numeric; collected numeric; earn numeric:=0; n int:=clinic_digits(e.currency); paid numeric; refunded numeric; credit numeric; tax numeric;
BEGIN
 IF e.kind='invoice' THEN bill:=e;
 ELSIF e.kind='payment' THEN SELECT * INTO STRICT bill FROM clinic_entries WHERE tenant_id=t AND id=e.ref FOR UPDATE;
 ELSE
  SELECT * INTO STRICT receipt FROM clinic_entries WHERE tenant_id=t AND id=e.ref FOR UPDATE;
  SELECT * INTO STRICT bill FROM clinic_entries WHERE tenant_id=t AND id=receipt.ref FOR UPDATE;
 END IF;
 SELECT coalesce(sum((l->>'commission')::numeric) FILTER(WHERE l->>'basis'='Invoices'),0),
        coalesce(sum((l->>'commission')::numeric) FILTER(WHERE l->>'basis'='Collections'),0)
 INTO inv,collected FROM jsonb_array_elements(bill.detail->'lines') l;
 tax:=(bill.detail->>'taxTotal')::numeric;
 paid:=(bill.detail->>'paid')::numeric; refunded:=(bill.detail->>'refunded')::numeric;
 IF e.kind='invoice' THEN
  PERFORM clinic_post(e,'Receivables','Service revenue',e.amount-tax);
  PERFORM clinic_post(e,'Receivables','Tax payable',tax);
  earn:=inv;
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
  earn:=round(collected*(paid+e.amount-refunded)/bill.amount,n)-round(collected*(paid-refunded)/bill.amount,n);
  UPDATE clinic_entries SET detail=detail||jsonb_build_object('paid',paid+e.amount),state=CASE WHEN paid+e.amount=amount THEN 'paid' ELSE 'partial' END WHERE tenant_id=t AND id=bill.id;
 ELSE
  PERFORM clinic_require((SELECT sum(amount) FROM clinic_entries WHERE tenant_id=t AND kind='refund' AND ref=receipt.id)<=receipt.amount,'This receipt has insufficient refundable balance.','P4009','REFUND_EXCEEDS_BALANCE','fields.amount');
  credit:=round(tax*(refunded+e.amount)/bill.amount,n)-round(tax*refunded/bill.amount,n);
  PERFORM clinic_post(e,'Service revenue','Cash',e.amount-credit);
  PERFORM clinic_post(e,'Tax payable','Cash',credit);
  earn:=round(inv*refunded/bill.amount,n)-round(inv*(refunded+e.amount)/bill.amount,n)
   +round(collected*(paid-refunded-e.amount)/bill.amount,n)-round(collected*(paid-refunded)/bill.amount,n);
  UPDATE clinic_entries SET detail=detail||jsonb_build_object('refunded',refunded+e.amount),
   state=CASE WHEN refunded+e.amount=amount THEN 'refunded' ELSE state END WHERE tenant_id=t AND id=bill.id;
 END IF;
 IF earn<>0 THEN
  INSERT INTO clinic_entries(tenant_id,kind,state,label,branch,patient,provider,ref,amount,currency,actor,detail)
  VALUES(t,'earning','pending',bill.label||' · '||e.label,bill.branch,bill.patient,bill.provider,bill.id,earn,bill.currency,
    current_setting('app.actor_id')::uuid,jsonb_build_object('source',e.id));
 END IF;
END $$;

CREATE OR REPLACE FUNCTION clinic_save_v11(t uuid,who uuid,k text,cmd jsonb) RETURNS jsonb LANGUAGE plpgsql AS $$
DECLARE
 s jsonb:=clinic_form()->k; role_name text; zone text; today date; f jsonb; x text; typ text; v text; dest text:=cmd->>'move';
 d jsonb:=cmd->'fields'; e clinic_entries; parent clinic_entries; linked clinic_entries; a animals; day_from date; day_to date;
 actor_name text; n numeric; total numeric; r uuid; result jsonb; j int; start_local timestamp; end_local timestamp; next_status text;
BEGIN
 PERFORM clinic_lock(t);
 SELECT u.role,u.name,c.time_zone INTO role_name,actor_name,zone FROM app_users u JOIN tenants c ON c.id=u.tenant_id WHERE u.tenant_id=t AND u.id=who AND u.active;
 PERFORM clinic_require(current_setting('app.tenant_id',true)=t::text AND s->'read'?role_name,'Access denied.','P4003','FORBIDDEN');
 PERFORM set_config('app.actor_id',who::text,true);
 today:=(now() AT TIME ZONE zone)::date;
 IF dest IS NOT NULL THEN
  PERFORM clinic_require(cmd-ARRAY['move','id','version']='{}','Unexpected action fields.','P4000','UNKNOWN_FIELD','request');
  SELECT * INTO e FROM clinic_entries WHERE tenant_id=t AND id=(cmd->>'id')::uuid AND kind=k FOR UPDATE;
  PERFORM clinic_require(FOUND,'The requested record was not found.','P4004','NOT_FOUND','id');
  PERFORM clinic_require(e.version=(cmd->>'version')::bigint,'This record changed. Refresh before continuing.','P4009','VERSION_CONFLICT','version');
  PERFORM clinic_require(EXISTS(SELECT 1 FROM jsonb_array_elements(s->'moves') m WHERE m->>'to'=dest AND m->'from'?e.state AND m->'roles'?role_name),'Action unavailable.','P4003','ACTION_FORBIDDEN','move');
  d:=e.detail;
  IF k='shift' THEN
   PERFORM clinic_require(NOT EXISTS(SELECT FROM clinic_visits WHERE tenant_id=t AND doctor=e.provider::text AND begins<e.ends AND begins+duration>e.starts AND begins>=now()),'Move existing bookings before withdrawing this shift.','P4009','SHIFT_HAS_BOOKINGS','move');
  ELSIF k='offer' AND dest='booked' THEN
   PERFORM clinic_require((d->>'expires')::timestamptz>now() AND e.starts>now(),'This offer expired.','P4009','OFFER_EXPIRED','move');
   r:=gen_random_uuid();
   INSERT INTO module_records(tenant_id,id,module_id,title,status,data) VALUES(t,r,'appointments',e.label,'confirmed',
    jsonb_build_object('branch_id',e.branch,'patient_id',e.patient,'clinician_id',e.provider,'starts_at',e.starts,'duration_minutes',(d->>'minutes')::int,'service',e.label,'booking_channel','Reception'));
   d:=d||jsonb_build_object('visit',r);
  ELSIF k='ownership' AND dest='transferred' THEN
   UPDATE animals SET owner_id=(d->>'owner')::uuid,version=version+1 WHERE tenant_id=t AND id=e.patient AND owner_id=(d->>'previous')::uuid;
   PERFORM clinic_require(FOUND,'Ownership changed. Recheck this request.','P4009','OWNERSHIP_CHANGED','move');
  ELSIF k='treatment' AND dest='quoted' THEN
   result:=clinic_save(t,who,'invoice',jsonb_build_object('fields',jsonb_build_object('patient',e.patient,'provider',e.provider,'branch',e.branch,
     'lines',jsonb_build_array(jsonb_build_object('tariff',d->>'base','qty',1)),'notes','From treatment '||e.label)));
   d:=d||jsonb_build_object('invoice',result->>'id');
  ELSIF k='claim' AND dest='draft' THEN
   PERFORM clinic_require(EXISTS(SELECT 1 FROM clinic_entries b WHERE b.tenant_id=t AND b.id=e.ref AND b.state IN ('issued','partial')
     AND b.amount-(b.detail->>'paid')::numeric>=e.amount+coalesce((SELECT sum(amount) FROM clinic_entries c WHERE c.tenant_id=t AND c.kind='claim' AND c.ref=b.id AND c.state<>'denied'),0)),'Recheck the invoice balance before reopening the claim.','P4009','CLAIM_BALANCE_CHANGED','move');
  ELSIF k='transfusion' THEN
   PERFORM clinic_require(dest='discarded' OR EXISTS(SELECT FROM clinic_entries WHERE tenant_id=t AND id=e.ref AND (detail->>'through')::date>=today),'The reserved unit expired.','P4000','UNIT_EXPIRED','move');
   UPDATE clinic_entries SET state=dest WHERE tenant_id=t AND id=e.ref AND kind='blood' AND state='allocated';
   PERFORM clinic_require(FOUND,'Recheck the reserved unit.','P4009','UNIT_UNAVAILABLE','move');
  ELSIF k='result' THEN
   UPDATE clinic_entries SET state=CASE WHEN dest='signed' THEN 'reported' WHEN kind='lab' THEN 'processing' ELSE 'acquired' END WHERE tenant_id=t AND id=e.ref AND state='review';
   PERFORM clinic_require(FOUND,'The order has changed.','P4009','ORDER_CHANGED','move');
  ELSIF k='payroll' THEN
   UPDATE clinic_entries SET state=CASE WHEN dest='posted' THEN 'paid' ELSE 'approved' END,detail=detail-'reserved'
    WHERE tenant_id=t AND kind='timecard' AND detail->>'reserved'=e.id::text;
   PERFORM clinic_require(FOUND,'No reserved hours remain.','P4009','NO_RESERVED_HOURS','move');
  ELSIF k IN ('blood','lot') AND dest='available' THEN
   PERFORM clinic_require((d->>'through')::date>=today,'This item expired.','P4000','ITEM_EXPIRED','move');
  ELSIF k='invoice' AND dest='issued' THEN
   e.label:=(d->>'prefix')||'-'||lpad((1+(SELECT count(*) FROM clinic_entries WHERE tenant_id=t AND kind='invoice' AND branch=e.branch AND state NOT IN ('quoted','cancelled')))::text,9,'0');
  END IF;
  UPDATE clinic_entries SET state=dest,label=e.label,detail=d WHERE tenant_id=t AND id=e.id RETURNING * INTO e;
  IF k='invoice' AND dest='issued' THEN PERFORM clinic_bill(e);
  ELSIF k='earning' AND dest='approved' THEN PERFORM clinic_post(e,'Commission expense','Commission payable',e.amount);
  ELSIF k='earning' AND dest='settled' THEN PERFORM clinic_post(e,'Commission payable','Payroll clearing',e.amount);
  ELSIF k='payroll' AND dest='posted' THEN PERFORM clinic_post(e,'Wages','Payroll clearing',e.amount);
  ELSIF k='expense' AND dest='posted' THEN PERFORM clinic_post(e,'Expenses','Cash',e.amount);
  END IF;
  RETURN jsonb_build_object('id',e.id,'state',dest,'label',e.label);
 END IF;
 PERFORM clinic_require(s->'write'?role_name,'Access denied.','P4003','FORBIDDEN');
 PERFORM clinic_require(cmd-'fields'='{}' AND jsonb_typeof(d)='object','Enter the requested fields.','P4000','INVALID_FIELDS','fields');
 PERFORM clinic_require(NOT EXISTS(SELECT 1 FROM jsonb_object_keys(d) name WHERE NOT EXISTS(SELECT 1 FROM jsonb_array_elements(s->'fields') z WHERE z->>'key'=name)),'Unknown field.','P4000','UNKNOWN_FIELD','fields');
 FOR f IN SELECT value FROM jsonb_array_elements(s->'fields') LOOP
  x:=f->>'key'; typ:=f->>'type'; v:=nullif(btrim(d->>x),'');
  IF v IS NULL THEN
   PERFORM clinic_require(NOT (f->>'required')::boolean,(f->>'label')||' is required.','P4000','REQUIRED','fields.'||x); d:=d-x; CONTINUE;
  END IF;
  IF typ='lines' THEN CONTINUE; END IF;
  PERFORM clinic_require(jsonb_typeof(d->x) IN ('string','number') AND length(v)<=CASE WHEN typ='memo' THEN 8000 WHEN typ='url' THEN 1500 ELSE 180 END,'Check the length or type of '||(f->>'label')||'.','P4000','INVALID_VALUE','fields.'||x);
  d:=jsonb_set(d,ARRAY[x],to_jsonb(v));
  IF typ IN ('branch','staff','vet','patient','owner') OR left(typ,1) IN ('#','@') THEN
   PERFORM clinic_require(pg_input_is_valid(v,'uuid'),'Select a valid reference.','P4000','INVALID_ID','fields.'||x);
  END IF;
  IF typ LIKE '%/%' THEN PERFORM clinic_require(v=ANY(string_to_array(typ,'/')),'Choose a listed option.','P4000','INVALID_OPTION','fields.'||x);
  ELSIF typ IN ('int','positive','money') THEN
   PERFORM clinic_require(v ~ '^[0-9]{1,10}(\.[0-9]{1,3})?$' AND (typ='money' OR v::numeric>0) AND (typ<>'int' OR v ~ '^[0-9]{1,7}$'),'Enter a valid number for '||(f->>'label')||'.','P4000','INVALID_NUMBER','fields.'||x);
  ELSIF typ='time' THEN PERFORM clinic_require(v ~ '^\d{4}-\d\d-\d\dT\d\d:\d\d.*(Z|[+-]\d\d:\d\d)$' AND CASE WHEN pg_input_is_valid(v,'timestamptz') THEN isfinite(v::timestamptz) ELSE false END,'Use an exact date and time with time zone.','P4000','INVALID_TIMESTAMP','fields.'||x);
  ELSIF typ='date' THEN PERFORM clinic_require(v ~ '^\d{4}-\d\d-\d\d$' AND CASE WHEN pg_input_is_valid(v,'date') THEN isfinite(v::date) ELSE false END,'Use a valid date.','P4000','INVALID_DATE','fields.'||x);
  ELSIF typ='url' THEN PERFORM clinic_require(v ~ '^https://[^[:space:]]+$','Use an HTTPS link.','P4000','INVALID_URL','fields.'||x);
  ELSIF typ='branch' THEN PERFORM clinic_require(clinic_currency(t,v::uuid) IS NOT NULL,'Choose a branch in this clinic.','P4000','INVALID_BRANCH','fields.'||x);
  ELSIF typ IN ('staff','vet') THEN PERFORM clinic_require(EXISTS(SELECT FROM app_users WHERE tenant_id=t AND active AND id=v::uuid AND (typ='staff' OR role='vet')),'Select an active team member.','P4000','INVALID_STAFF','fields.'||x);
  ELSIF typ='patient' THEN PERFORM clinic_require(EXISTS(SELECT FROM animals WHERE tenant_id=t AND id=v::uuid),'Select a patient in this clinic.','P4000','INVALID_PATIENT','fields.'||x);
  ELSIF typ='owner' THEN PERFORM clinic_require(EXISTS(SELECT FROM owners WHERE tenant_id=t AND id=v::uuid),'Select an owner in this clinic.','P4000','INVALID_OWNER','fields.'||x);
  ELSIF left(typ,1)='#' THEN PERFORM clinic_require(EXISTS(SELECT FROM master_entries WHERE tenant_id=t AND active AND id=v::uuid AND kind=substr(typ,2)),'Select an active '||(f->>'label')||'.','P4000','INVALID_MASTER','fields.'||x);
  ELSIF left(typ,1)='@' THEN
   SELECT * INTO linked FROM clinic_entries WHERE tenant_id=t AND id=v::uuid AND kind=ANY(string_to_array(split_part(substr(typ,2),':',1),',')) AND state=ANY(string_to_array(split_part(typ,':',2),',')) FOR UPDATE;
   PERFORM clinic_require(FOUND,'The linked record is unavailable. Refresh and retry.','P4009','LINK_UNAVAILABLE','fields.'||x);
   IF x='ref' THEN parent:=linked; END IF;
  END IF;
 END LOOP;
 e.id:=gen_random_uuid(); e.tenant_id:=t; e.actor:=who; e.kind:=k; e.state:=s->>'initial'; e.ref:=parent.id;
 e.branch:=coalesce((d->>'branch')::uuid,parent.branch,t); e.currency:=clinic_currency(t,e.branch);
 e.patient:=coalesce((d->>'patient')::uuid,parent.patient); e.provider:=coalesce((d->>'provider')::uuid,parent.provider);
 e.starts:=(d->>'start')::timestamptz; e.ends:=(d->>'end')::timestamptz; e.quantity:=(d->>'quantity')::numeric;
 e.amount:=coalesce(d->>'amount',d->>'price')::numeric;
 e.label:=coalesce(d->>'name',parent.label,(s->>'title')||' · '||upper(left(e.id::text,8)));
 IF e.patient IS NOT NULL THEN SELECT * INTO a FROM animals WHERE tenant_id=t AND id=e.patient FOR UPDATE; END IF;
 IF e.amount IS NOT NULL THEN
  PERFORM clinic_require(e.amount=round(e.amount,clinic_digits(e.currency)) AND (NOT d?'amount' OR e.amount>0),'Check the amount and decimal places for '||e.currency||'.','P4000','INVALID_MONEY',CASE WHEN d?'price' THEN 'fields.price' ELSE 'fields.amount' END);
 END IF;
 day_from:=coalesce(d->>'period',d->>'effective')::date; day_to:=(d->>'through')::date;
 PERFORM clinic_require(day_to IS NULL OR day_from IS NULL OR day_to>=day_from,'The end date precedes the start date.','P4000','INVALID_DATE_RANGE','fields.through');
 PERFORM clinic_require(e.ends IS NULL OR e.starts IS NULL OR e.ends>e.starts,'The end time must follow the start time.','P4000','INVALID_TIME_RANGE','fields.end');
 IF k='branch' THEN
  PERFORM clinic_require((jsonb_build_object('IN','INR','AE','AED','SA','SAR','GB','GBP','KW','KWD','BH','BHD','OM','OMR','QA','QAR','US','USD','CA','CAD','AU','AUD','NZ','NZD','JP','JPY','SG','SGD','FR','EUR','DE','EUR','BR','BRL','ZA','ZAR')->>(d->>'country'))=d->>'currency','Choose the local currency for this country.','P4000','CURRENCY_MISMATCH','fields.currency');
  e.currency:=d->>'currency';
 ELSIF k IN ('policy','rule') THEN
  PERFORM clinic_require(NOT EXISTS(SELECT FROM clinic_entries WHERE tenant_id=t AND branch=e.branch AND kind=k AND state='active' AND provider IS NOT DISTINCT FROM e.provider AND detail->>'service' IS NOT DISTINCT FROM d->>'service' AND detail->>'effective'=d->>'effective'),'That effective date is already in use.','P4009','RATE_DATE_DUPLICATE','fields.effective');
  IF k='rule' THEN
   n:=(d->>'value')::numeric;
   PERFORM clinic_require(CASE WHEN d->>'method'='Fixed' THEN n=round(n,clinic_digits(e.currency)) ELSE n<=100 END,'Check the commission rate.','P4000','COMMISSION_INVALID','fields.value');
  END IF;
 ELSIF k='ownership' THEN
  PERFORM clinic_require(a.owner_id<>(d->>'owner')::uuid,'Select a different owner.','P4000','SAME_OWNER','fields.owner'); d:=d||jsonb_build_object('previous',a.owner_id);
 ELSIF k='duplicate' THEN PERFORM clinic_require(e.patient<>(d->>'other')::uuid,'Choose two different patients.','P4000','SAME_PATIENT','fields.other');
 ELSIF k='chip' THEN
  PERFORM clinic_require(a.microchip='' AND NOT EXISTS(SELECT FROM animals WHERE tenant_id=t AND lower(microchip)=lower(e.label)),'The animal or chip already has an assignment.','P4009','MICROCHIP_ASSIGNED','fields.name');
  UPDATE animals SET microchip=e.label,version=version+1 WHERE tenant_id=t AND id=e.patient;
 ELSIF k='shift' THEN
  PERFORM clinic_require((d->>'weeks')::int<=52 AND (d->>'minutes')::int BETWEEN 5 AND 480 AND e.ends-e.starts BETWEEN (d->>'minutes')::int*interval '1 minute' AND interval '24 hours','Use 1–52 weeks and slots of 5–480 minutes within a single day.','P4000','SHIFT_DURATION_INVALID','fields.minutes');
  start_local:=e.starts AT TIME ZONE zone; end_local:=e.ends AT TIME ZONE zone;
  FOR j IN 1..(d->>'weeks')::int-1 LOOP
   PERFORM clinic_save(t,who,k,jsonb_build_object('fields',d||jsonb_build_object('weeks',1,'start',(start_local+j*interval '7 days') AT TIME ZONE zone,'end',(end_local+j*interval '7 days') AT TIME ZONE zone)));
  END LOOP;
  PERFORM clinic_require(NOT EXISTS(SELECT FROM clinic_entries WHERE tenant_id=t AND kind='shift' AND provider=e.provider AND state='published' AND starts<e.ends AND ends>e.starts),'This doctor already has a shift during these hours.','P4009','SHIFT_OVERLAP','fields.start');
 ELSIF k IN ('block','surgery','field','video','stay','offer') THEN
  IF k='offer' THEN
   PERFORM clinic_require((d->>'minutes')::int<=1440 AND (d->>'expires')::timestamptz BETWEEN now() AND e.starts,'Choose an expiry before the proposed visit.','P4000','OFFER_EXPIRY_INVALID','fields.expires');
   e.ends:=e.starts+(d->>'minutes')::int*interval '1 minute';
  END IF;
  PERFORM clinic_require(clinic_free(t,e.branch,e.provider,e.patient,e.starts,e.ends,d->>'resource',NULL,k='block'),'This time is already occupied.','P4009','RESOURCE_UNAVAILABLE','fields.start');
 ELSIF k='queue' THEN e.label:=clinic_token(t,e.branch);
 ELSIF k='invoice' THEN
  e.detail:=d; e:=clinic_quote(e,today); d:=e.detail;
 ELSIF k='deposit' THEN d:=d||jsonb_build_object('owner',a.owner_id);
 ELSIF k='claim' THEN
  PERFORM clinic_require(e.amount+coalesce((SELECT sum(amount) FROM clinic_entries WHERE tenant_id=t AND ref=e.ref AND kind='claim' AND state<>'denied'),0)<=parent.amount-(parent.detail->>'paid')::numeric,'Claims exceed the balance.','P4000','CLAIM_EXCEEDS_BALANCE','fields.amount');
 ELSIF k='equine' THEN
  n:=(d->>'value')::numeric;
  PERFORM clinic_require(n<100 AND lower(a.species)='horse' AND d->>'owner'<>parent.detail->>'owner','Choose a horse, a second payer and a share below 100%.','P4000','SHARED_PAYER_INVALID','fields.owner');
  e.amount:=round(parent.amount*n/100,clinic_digits(e.currency)); d:=d||jsonb_build_object('primaryAmount',parent.amount-e.amount,'primaryOwner',parent.detail->>'owner');
 ELSIF k IN ('redeem','campaign') THEN
  e.quantity:=coalesce(e.quantity,1);
  n:=coalesce((SELECT sum(quantity) FROM clinic_entries WHERE tenant_id=t AND ref=e.ref AND kind=k),0)+e.quantity;
  PERFORM clinic_require(n<=parent.quantity AND (parent.detail->>'through')::date>=today,'Limit exceeded or expired.','P4009','PLAN_UNAVAILABLE','fields.quantity');
  UPDATE clinic_entries SET detail=detail||jsonb_build_object('used',n),state=CASE WHEN n=quantity THEN 'completed' ELSE state END WHERE tenant_id=t AND id=e.ref;
 ELSIF k='timecard' THEN
  PERFORM clinic_require(e.ends<=now() AND e.ends-e.starts<=interval '24 hours' AND NOT EXISTS(SELECT FROM clinic_entries WHERE tenant_id=t AND kind=k AND provider=e.provider AND state<>'rejected' AND starts<e.ends AND ends>e.starts),'Check for overlapping, future or excessively long hours.','P4000','TIMECARD_INVALID','fields.start');
 ELSIF k='payroll' THEN
  WITH reserved AS (
   UPDATE clinic_entries SET state='reserved',detail=detail||jsonb_build_object('reserved',e.id)
   WHERE tenant_id=t AND kind='timecard' AND state='approved' AND provider=e.provider AND branch=e.branch
     AND (starts AT TIME ZONE zone)::date BETWEEN day_from AND day_to RETURNING ends-starts AS worked
  ) SELECT sum(extract(epoch FROM worked))/3600 INTO n FROM reserved;
  total:=n*e.amount+coalesce((d->>'bonus')::numeric,0)-coalesce((d->>'deduction')::numeric,0);
  PERFORM clinic_require(total>=0 AND (d->>'bonus' IS NULL OR (d->>'bonus')::numeric=round((d->>'bonus')::numeric,clinic_digits(e.currency))) AND (d->>'deduction' IS NULL OR (d->>'deduction')::numeric=round((d->>'deduction')::numeric,clinic_digits(e.currency))),'Check approved hours and pay adjustments.','P4000','PAYROLL_INVALID','fields.amount');
  e.quantity:=round(n,3); e.amount:=round(total,clinic_digits(e.currency));
 ELSIF k='purchase' THEN e.amount:=e.amount*e.quantity;
 ELSIF k='lot' THEN
  n:=coalesce((parent.detail->>'received')::numeric,0)+e.quantity;
  PERFORM clinic_require(n<=parent.quantity AND day_to>=today,'Check remaining order units and expiry.','P4009','ORDER_BALANCE_INVALID','fields.quantity');
  UPDATE clinic_entries SET detail=detail||jsonb_build_object('received',n),state=CASE WHEN n=quantity THEN 'received' ELSE 'partial' END WHERE tenant_id=t AND id=e.ref;
  d:=d||jsonb_build_object('product',parent.detail->>'product'); e.amount:=e.quantity*(parent.detail->>'price')::numeric;
 ELSIF k IN ('movement','dispense') THEN
  IF k='movement' THEN
   linked:=parent;
   PERFORM clinic_require((d->>'method'='Transfer')=(d?'destination') AND (NOT d?'destination' OR (d->>'destination')::uuid<>e.branch),'For transfers choose a different destination.','P4000','TRANSFER_DESTINATION_INVALID','fields.destination');
  ELSE
   PERFORM clinic_require(linked.detail->>'product'=parent.detail->>'product','The batch does not match the prescription.','P4000','BATCH_MISMATCH','fields.lot');
   n:=coalesce((parent.detail->>'filled')::numeric,0)+e.quantity;
   PERFORM clinic_require(n<=parent.quantity,'Quantity exceeds the authorised balance.','P4009','DISPENSE_EXCEEDS_ORDER','fields.quantity');
   UPDATE clinic_entries SET detail=detail||jsonb_build_object('filled',n),state=CASE WHEN n=quantity THEN 'filled' ELSE 'partial' END WHERE tenant_id=t AND id=e.ref;
  END IF;
  PERFORM clinic_require((linked.detail->>'through')::date>=today AND
   (SELECT available FROM clinic_stock WHERE tenant_id=t AND branch=e.branch AND lot=linked.id)>=e.quantity,'Batch expired or insufficient stock at this site.','P4009','INSUFFICIENT_STOCK','fields.quantity');
  d:=d||jsonb_build_object('product',linked.detail->>'product');
 ELSIF k='return' THEN
  PERFORM clinic_require(e.quantity+coalesce((SELECT sum(quantity) FROM clinic_entries WHERE tenant_id=t AND ref=e.ref AND kind=k),0)<=parent.quantity,'Returns exceed quantity dispensed.','P4009','RETURN_EXCEEDS_DISPENSED','fields.quantity');
  d:=d||jsonb_build_object('lot',parent.detail->>'lot');
 ELSIF k='anaesthesia' THEN
  PERFORM clinic_require(e.starts>=parent.starts,'Observation precedes the start of the case.','P4000','OBSERVATION_TOO_EARLY','fields.start');
 ELSIF k='result' THEN UPDATE clinic_entries SET state='review' WHERE tenant_id=t AND id=e.ref;
 ELSIF k='transfusion' THEN
  PERFORM clinic_require(e.patient<>parent.patient AND (parent.detail->>'through')::date>=today,'Check unit expiry and recipient.','P4000','BLOOD_UNIT_INVALID','fields.ref');
  UPDATE clinic_entries SET state='allocated' WHERE tenant_id=t AND id=e.ref;
 ELSIF k IN ('plan','blood','herd') THEN PERFORM clinic_require(day_to>=today,'Check the expiry date.','P4000','EXPIRED','fields.through');
 ELSIF k='share' THEN PERFORM clinic_require(e.ends>now() AND e.ends<=now()+interval '30 days','Set an expiry within 30 days.','P4000','SHARE_EXPIRY_INVALID','fields.end');
 END IF;
 INSERT INTO clinic_entries(id,tenant_id,kind,state,label,branch,patient,provider,ref,starts,ends,quantity,amount,currency,detail,actor,share_hash)
 VALUES(e.id,t,k,e.state,e.label,e.branch,e.patient,e.provider,e.ref,e.starts,e.ends,e.quantity,e.amount,e.currency,d,who,CASE WHEN k='share' THEN nullif(current_setting('app.share_hash',true),'') END);
 e.detail:=d;
 IF k IN ('payment','refund') THEN PERFORM clinic_bill(e);
 ELSIF k='deposit' THEN PERFORM clinic_post(e,'Cash','Owner deposits',e.amount);
 ELSIF k='lot' THEN PERFORM clinic_post(e,'Inventory','Supplier payable',e.amount);
 END IF;
 RETURN jsonb_build_object('id',e.id,'state',e.state,'label',e.label);
END $$;

CREATE OR REPLACE FUNCTION clinic_link_visit() RETURNS trigger LANGUAGE plpgsql AS $$
DECLARE v module_records; parent_visit uuid; explicit_visit uuid;
BEGIN
 IF NEW.ref IS NOT NULL THEN
  SELECT visit_id INTO parent_visit FROM clinic_entries WHERE tenant_id=NEW.tenant_id AND id=NEW.ref;
 END IF;
 IF NEW.kind='queue' THEN
  explicit_visit:=(NEW.detail->>'visit')::uuid;
 ELSIF NEW.kind IN ('encounter','lab','imaging','prescription','treatment','invoice','surgery','prevention','message','share') THEN
  explicit_visit:=NULLIF(current_setting('app.visit_id',true),'')::uuid;
 END IF;
 IF parent_visit IS NOT NULL AND explicit_visit IS NOT NULL THEN
  PERFORM clinic_require(parent_visit=explicit_visit,'The source belongs to another visit.','P4009','VISIT_SOURCE_MISMATCH','visitId');
 END IF;
 NEW.visit_id:=coalesce(explicit_visit,parent_visit);
 IF NEW.visit_id IS NULL THEN RETURN NEW; END IF;
 SELECT * INTO v FROM module_records WHERE tenant_id=NEW.tenant_id AND id=NEW.visit_id AND module_id='appointments';
 PERFORM clinic_require(FOUND AND v.data->>'patient_id'=NEW.patient::text
    AND v.data->>'branch_id'=NEW.branch::text AND v.status IN ('arrived','completed'),
    'Choose a visit for this patient and branch.','P4009','VISIT_PATIENT_MISMATCH','visitId');
 IF NEW.kind='encounter' THEN
  PERFORM clinic_require(NOT EXISTS(SELECT FROM clinic_entries WHERE tenant_id=NEW.tenant_id AND visit_id=NEW.visit_id AND kind='encounter' AND state<>'cancelled'),'This visit already has an encounter. Refresh to open it.','P4009','ENCOUNTER_ALREADY_EXISTS','visitId');
  PERFORM clinic_require(v.status='arrived','Check in the patient before starting an encounter.','P4009','CHECK_IN_REQUIRED','visitId');
 END IF;
 RETURN NEW;
END $$;

CREATE OR REPLACE FUNCTION clinic_save(t uuid,who uuid,k text,cmd jsonb) RETURNS jsonb LANGUAGE plpgsql AS $$
DECLARE v uuid; old_link text:=current_setting('app.visit_id',true); out_doc jsonb;
BEGIN
 PERFORM clinic_lock(t);
 IF cmd?'visitId' THEN
  PERFORM clinic_require(cmd?'fields' AND NOT cmd?'id' AND NOT cmd?'move' AND k IN ('encounter','lab','imaging','prescription','treatment','invoice','surgery','prevention','message','share')
   AND pg_input_is_valid(cmd->>'visitId','uuid'),'This action cannot change the visit.','P4000','INVALID_VISIT_LINK','visitId');
  v:=(cmd->>'visitId')::uuid;
 ELSIF k='treatment' AND cmd->>'move'='quoted' THEN
  SELECT visit_id INTO v FROM clinic_entries WHERE tenant_id=t AND id=(cmd->>'id')::uuid AND kind=k;
 ELSIF k='invoice' AND pg_trigger_depth()=0 AND cmd?'fields' THEN
  v:=nullif(old_link,'')::uuid;
 END IF;
 PERFORM set_config('app.visit_id',coalesce(v::text,''),true);
 out_doc:=clinic_save_v11(t,who,k,cmd-'visitId');
 PERFORM set_config('app.visit_id',coalesce(old_link,''),true);
 RETURN out_doc;
END $$;

CREATE OR REPLACE FUNCTION clinic_visit_change() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
 IF OLD.status='completed' THEN
  PERFORM clinic_require(false,'A completed visit cannot be edited.','P4009','VISIT_COMPLETED','status');
 ELSIF OLD.status='arrived' THEN
  PERFORM clinic_require(NEW.data->>'patient_id'=OLD.data->>'patient_id'
   AND NEW.data->>'branch_id'=OLD.data->>'branch_id'
   AND (NEW.data->>'clinician_id') IS NOT DISTINCT FROM (OLD.data->>'clinician_id')
   AND NEW.status IN ('arrived','cancelled','no_show','completed'),
   'Do not change the patient, branch or clinician after check-in.','P4009','VISIT_IDENTITY_LOCKED','data');
  IF NEW.status IN ('cancelled','no_show') THEN
   PERFORM clinic_require(NOT EXISTS(SELECT FROM clinic_entries WHERE tenant_id=NEW.tenant_id AND
    ((kind='queue' AND detail->>'visit'=NEW.id::text AND state IN ('consulting','completed')) OR
      (visit_id=NEW.id AND kind<>'queue' AND state<>'cancelled'))),
     'Active work is linked to this visit. Complete it through the queue.','P4009','VISIT_HAS_WORK','status');
  END IF;
 END IF;
 IF NEW.status='completed' THEN
  PERFORM clinic_require(EXISTS(SELECT FROM clinic_entries WHERE tenant_id=NEW.tenant_id AND kind='queue' AND detail->>'visit'=NEW.id::text AND state='completed'),
   'Complete the linked queue token first.','P4009','QUEUE_NOT_COMPLETED','status');
 END IF;
 RETURN NEW;
END $$;

CREATE OR REPLACE FUNCTION clinic_visit_effects() RETURNS trigger LANGUAGE plpgsql AS $$
DECLARE t uuid:=NEW.tenant_id;
BEGIN
 IF NEW.kind='queue' AND NEW.detail?'visit' AND NEW.state IN ('completed','cancelled') THEN
  IF NEW.state='cancelled' THEN
   PERFORM clinic_require(NOT EXISTS(SELECT FROM clinic_entries WHERE tenant_id=t AND visit_id=(NEW.detail->>'visit')::uuid AND kind<>'queue' AND state<>'cancelled'),
    'Finish the visit instead of cancelling linked work.','P4009','VISIT_HAS_WORK','move');
  END IF;
  UPDATE module_records SET status=NEW.state,updated_at=now(),version=version+1
   WHERE tenant_id=t AND module_id='appointments' AND id=(NEW.detail->>'visit')::uuid AND status='arrived';
 ELSIF NEW.kind='ownership' AND NEW.state='transferred' THEN
  UPDATE clinic_entries SET state='revoked' WHERE tenant_id=t AND kind='share' AND patient=NEW.patient AND state='published';
  UPDATE clinic_entries SET state='cancelled' WHERE tenant_id=t AND kind='message' AND patient=NEW.patient AND state IN ('queued','failed');
 ELSIF NEW.kind='aftercare' AND NEW.state='confirmed' THEN
  UPDATE clinic_entries SET state='cancelled' WHERE tenant_id=t AND patient=NEW.patient AND kind='message' AND state IN ('queued','failed');
 END IF;
 RETURN NEW;
END $$;

