CREATE FUNCTION clinic_save(t uuid,who uuid,k text,cmd jsonb) RETURNS jsonb LANGUAGE plpgsql AS $$
DECLARE
 s jsonb:=clinic_form()->k; role_name text; zone text; today date; f jsonb; x text; typ text; v text; dest text:=cmd->>'move';
 d jsonb:=cmd->'fields'; e clinic_entries; parent clinic_entries; linked clinic_entries; a animals; day_from date; day_to date;
 actor_name text; n numeric; total numeric; r uuid; result jsonb; j int; start_local timestamp; end_local timestamp; next_status text;
BEGIN
 PERFORM clinic_lock(t);
 SELECT u.role,u.name,c.time_zone INTO role_name,actor_name,zone FROM app_users u JOIN tenants c ON c.id=u.tenant_id WHERE u.tenant_id=t AND u.id=who AND u.active;
 PERFORM clinic_check(current_setting('app.tenant_id',true)=t::text AND s->'read'?role_name,'Access denied.','P4003');
 PERFORM set_config('app.actor_id',who::text,true);
 today:=(now() AT TIME ZONE zone)::date;
 IF dest IS NOT NULL THEN
  PERFORM clinic_check(cmd-ARRAY['move','id','version']='{}','Unexpected action fields.');
  SELECT * INTO e FROM clinic_entries WHERE tenant_id=t AND id=(cmd->>'id')::uuid AND kind=k FOR UPDATE;
  PERFORM clinic_check(e.version=(cmd->>'version')::bigint,'This record changed. Refresh before continuing.','P4009');
  PERFORM clinic_check(EXISTS(SELECT 1 FROM jsonb_array_elements(s->'moves') m WHERE m->>'to'=dest AND m->'from'?e.state AND m->'roles'?role_name),'Action unavailable.','P4003');
  d:=e.detail;
  IF k='shift' THEN
   PERFORM clinic_check(NOT EXISTS(SELECT FROM clinic_visits WHERE tenant_id=t AND doctor=e.provider::text AND begins<e.ends AND begins+duration>e.starts AND begins>=now()),'Move existing bookings before withdrawing this shift.','P4009');
  ELSIF k='offer' AND dest='booked' THEN
   PERFORM clinic_check((d->>'expires')::timestamptz>now() AND e.starts>now(),'This offer expired.','P4009');
   r:=gen_random_uuid();
   INSERT INTO module_records(tenant_id,id,module_id,title,status,data) VALUES(t,r,'appointments',e.label,'confirmed',
    jsonb_build_object('branch_id',e.branch,'patient_id',e.patient,'clinician_id',e.provider,'starts_at',e.starts,'duration_minutes',(d->>'minutes')::int,'service',e.label,'booking_channel','Reception'));
   d:=d||jsonb_build_object('visit',r);
  ELSIF k='ownership' AND dest='transferred' THEN
   UPDATE animals SET owner_id=(d->>'owner')::uuid,version=version+1 WHERE tenant_id=t AND id=e.patient AND owner_id=(d->>'previous')::uuid;
   PERFORM clinic_check(FOUND,'Ownership changed. Recheck this request.','P4009');
  ELSIF k='treatment' AND dest='quoted' THEN
   result:=clinic_save(t,who,'invoice',jsonb_build_object('fields',jsonb_build_object('patient',e.patient,'provider',e.provider,'branch',e.branch,
     'lines',jsonb_build_array(jsonb_build_object('tariff',d->>'base','qty',1)),'notes','From treatment '||e.label)));
   d:=d||jsonb_build_object('invoice',result->>'id');
  ELSIF k='claim' AND dest='draft' THEN
   PERFORM clinic_check(EXISTS(SELECT 1 FROM clinic_entries b WHERE b.tenant_id=t AND b.id=e.ref AND b.state IN ('issued','partial')
     AND b.amount-(b.detail->>'paid')::numeric>=e.amount+coalesce((SELECT sum(amount) FROM clinic_entries c WHERE c.tenant_id=t AND c.kind='claim' AND c.ref=b.id AND c.state<>'denied'),0)),'Recheck the invoice balance before reopening the claim.','P4009');
  ELSIF k='transfusion' THEN
   PERFORM clinic_check(dest='discarded' OR EXISTS(SELECT FROM clinic_entries WHERE tenant_id=t AND id=e.ref AND (detail->>'through')::date>=today),'The reserved unit expired.');
   UPDATE clinic_entries SET state=dest WHERE tenant_id=t AND id=e.ref AND kind='blood' AND state='allocated';
   PERFORM clinic_check(FOUND,'Recheck the reserved unit.','P4009');
  ELSIF k='result' THEN
   UPDATE clinic_entries SET state=CASE WHEN dest='signed' THEN 'reported' WHEN kind='lab' THEN 'processing' ELSE 'acquired' END WHERE tenant_id=t AND id=e.ref AND state='review';
   PERFORM clinic_check(FOUND,'The order has changed.','P4009');
  ELSIF k='payroll' THEN
   UPDATE clinic_entries SET state=CASE WHEN dest='posted' THEN 'paid' ELSE 'approved' END,detail=detail-'reserved'
    WHERE tenant_id=t AND kind='timecard' AND detail->>'reserved'=e.id::text;
   PERFORM clinic_check(FOUND,'No reserved hours remain.','P4009');
  ELSIF k IN ('blood','lot') AND dest='available' THEN
   PERFORM clinic_check((d->>'through')::date>=today,'This item expired.');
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
 PERFORM clinic_check(s->'write'?role_name,'Access denied.','P4003');
 PERFORM clinic_check(cmd-'fields'='{}' AND jsonb_typeof(d)='object','Enter the requested fields.');
 PERFORM clinic_check(NOT EXISTS(SELECT 1 FROM jsonb_object_keys(d) name WHERE NOT EXISTS(SELECT 1 FROM jsonb_array_elements(s->'fields') z WHERE z->>'key'=name)),'Unknown field.');
 FOR f IN SELECT value FROM jsonb_array_elements(s->'fields') LOOP
  x:=f->>'key'; typ:=f->>'type'; v:=nullif(btrim(d->>x),'');
  IF v IS NULL THEN
   PERFORM clinic_check(NOT (f->>'required')::boolean,(f->>'label')||' is required.'); d:=d-x; CONTINUE;
  END IF;
  IF typ='lines' THEN CONTINUE; END IF;
  PERFORM clinic_check(jsonb_typeof(d->x) IN ('string','number') AND length(v)<=CASE WHEN typ='memo' THEN 8000 WHEN typ='url' THEN 1500 ELSE 180 END,'Check the length or type of '||(f->>'label')||'.');
  d:=jsonb_set(d,ARRAY[x],to_jsonb(v));
  IF typ LIKE '%/%' THEN PERFORM clinic_check(v=ANY(string_to_array(typ,'/')),'Choose a listed option.');
  ELSIF typ IN ('int','positive','money') THEN
   PERFORM clinic_check(v ~ '^[0-9]{1,10}(\.[0-9]{1,3})?$' AND (typ='money' OR v::numeric>0) AND (typ<>'int' OR v ~ '^[0-9]{1,7}$'),'Enter a valid number for '||(f->>'label')||'.');
  ELSIF typ='time' THEN PERFORM clinic_check(v ~ '^\d{4}-\d\d-\d\dT\d\d:\d\d.*(Z|[+-]\d\d:\d\d)$' AND isfinite(v::timestamptz),'Use an exact date and time with time zone.');
  ELSIF typ='date' THEN PERFORM clinic_check(v ~ '^\d{4}-\d\d-\d\d$' AND isfinite(v::date),'Use a valid date.');
  ELSIF typ='url' THEN PERFORM clinic_check(v ~ '^https://[^[:space:]]+$','Use an HTTPS link.');
  ELSIF typ='branch' THEN PERFORM clinic_check(clinic_currency(t,v::uuid) IS NOT NULL,'Choose a branch in this clinic.');
  ELSIF typ IN ('staff','vet') THEN PERFORM clinic_check(EXISTS(SELECT FROM app_users WHERE tenant_id=t AND active AND id=v::uuid AND (typ='staff' OR role='vet')),'Select an active team member.');
  ELSIF typ='patient' THEN PERFORM clinic_check(EXISTS(SELECT FROM animals WHERE tenant_id=t AND id=v::uuid),'Select a patient in this clinic.');
  ELSIF typ='owner' THEN PERFORM clinic_check(EXISTS(SELECT FROM owners WHERE tenant_id=t AND id=v::uuid),'Select an owner in this clinic.');
  ELSIF left(typ,1)='#' THEN PERFORM clinic_check(EXISTS(SELECT FROM master_entries WHERE tenant_id=t AND active AND id=v::uuid AND kind=substr(typ,2)),'Select an active '||(f->>'label')||'.');
  ELSIF left(typ,1)='@' THEN
   SELECT * INTO linked FROM clinic_entries WHERE tenant_id=t AND id=v::uuid AND kind=ANY(string_to_array(split_part(substr(typ,2),':',1),',')) AND state=ANY(string_to_array(split_part(typ,':',2),',')) FOR UPDATE;
   PERFORM clinic_check(FOUND,'The linked record is unavailable. Refresh and retry.','P4009');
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
  PERFORM clinic_check(e.amount=round(e.amount,clinic_digits(e.currency)) AND (NOT d?'amount' OR e.amount>0),'Check the amount and decimal places for '||e.currency||'.');
 END IF;
 day_from:=coalesce(d->>'period',d->>'effective')::date; day_to:=(d->>'through')::date;
 PERFORM clinic_check(day_to IS NULL OR day_from IS NULL OR day_to>=day_from,'The end date precedes the start date.');
 PERFORM clinic_check(e.ends IS NULL OR e.starts IS NULL OR e.ends>e.starts,'The end time must follow the start time.');
 IF k='branch' THEN
  PERFORM clinic_check((jsonb_build_object('IN','INR','AE','AED','SA','SAR','GB','GBP','KW','KWD','BH','BHD','OM','OMR','QA','QAR','US','USD','CA','CAD','AU','AUD','NZ','NZD','JP','JPY','SG','SGD','FR','EUR','DE','EUR','BR','BRL','ZA','ZAR')->>(d->>'country'))=d->>'currency','Choose the local currency for this country.');
  e.currency:=d->>'currency';
 ELSIF k IN ('policy','rule') THEN
  PERFORM clinic_check(NOT EXISTS(SELECT FROM clinic_entries WHERE tenant_id=t AND branch=e.branch AND kind=k AND state='active' AND provider IS NOT DISTINCT FROM e.provider AND detail->>'service' IS NOT DISTINCT FROM d->>'service' AND detail->>'effective'=d->>'effective'),'That effective date is already in use.','P4009');
  IF k='rule' THEN
   n:=(d->>'value')::numeric;
   PERFORM clinic_check(CASE WHEN d->>'method'='Fixed' THEN n=round(n,clinic_digits(e.currency)) ELSE n<=100 END,'Check the commission rate.');
  END IF;
 ELSIF k='ownership' THEN
  PERFORM clinic_check(a.owner_id<>(d->>'owner')::uuid,'Select a different owner.'); d:=d||jsonb_build_object('previous',a.owner_id);
 ELSIF k='duplicate' THEN PERFORM clinic_check(e.patient<>(d->>'other')::uuid,'Choose two different patients.');
 ELSIF k='chip' THEN
  PERFORM clinic_check(a.microchip='' AND NOT EXISTS(SELECT FROM animals WHERE tenant_id=t AND lower(microchip)=lower(e.label)),'The animal or chip already has an assignment.','P4009');
  UPDATE animals SET microchip=e.label,version=version+1 WHERE tenant_id=t AND id=e.patient;
 ELSIF k='shift' THEN
  PERFORM clinic_check((d->>'weeks')::int<=52 AND (d->>'minutes')::int BETWEEN 5 AND 480 AND e.ends-e.starts BETWEEN (d->>'minutes')::int*interval '1 minute' AND interval '24 hours','Use 1–52 weeks and slots of 5–480 minutes within a single day.');
  start_local:=e.starts AT TIME ZONE zone; end_local:=e.ends AT TIME ZONE zone;
  FOR j IN 1..(d->>'weeks')::int-1 LOOP
   PERFORM clinic_save(t,who,k,jsonb_build_object('fields',d||jsonb_build_object('weeks',1,'start',(start_local+j*interval '7 days') AT TIME ZONE zone,'end',(end_local+j*interval '7 days') AT TIME ZONE zone)));
  END LOOP;
  PERFORM clinic_check(NOT EXISTS(SELECT FROM clinic_entries WHERE tenant_id=t AND kind='shift' AND provider=e.provider AND state='published' AND starts<e.ends AND ends>e.starts),'This doctor already has a shift during these hours.','P4009');
 ELSIF k IN ('block','surgery','field','video','stay','offer') THEN
  IF k='offer' THEN
   PERFORM clinic_check((d->>'minutes')::int<=1440 AND (d->>'expires')::timestamptz BETWEEN now() AND e.starts,'Choose an expiry before the proposed visit.');
   e.ends:=e.starts+(d->>'minutes')::int*interval '1 minute';
  END IF;
  PERFORM clinic_check(clinic_free(t,e.branch,e.provider,e.patient,e.starts,e.ends,d->>'resource',NULL,k='block'),'This time is already occupied.','P4009');
 ELSIF k='queue' THEN e.label:=clinic_token(t,e.branch);
 ELSIF k='invoice' THEN
  e.detail:=d; e:=clinic_quote(e,today); d:=e.detail;
 ELSIF k='deposit' THEN d:=d||jsonb_build_object('owner',a.owner_id);
 ELSIF k='claim' THEN
  PERFORM clinic_check(e.amount+coalesce((SELECT sum(amount) FROM clinic_entries WHERE tenant_id=t AND ref=e.ref AND kind='claim' AND state<>'denied'),0)<=parent.amount-(parent.detail->>'paid')::numeric,'Claims exceed the balance.');
 ELSIF k='equine' THEN
  n:=(d->>'value')::numeric;
  PERFORM clinic_check(n<100 AND lower(a.species)='horse' AND d->>'owner'<>parent.detail->>'owner','Choose a horse, a second payer and a share below 100%.');
  e.amount:=round(parent.amount*n/100,clinic_digits(e.currency)); d:=d||jsonb_build_object('primaryAmount',parent.amount-e.amount,'primaryOwner',parent.detail->>'owner');
 ELSIF k IN ('redeem','campaign') THEN
  e.quantity:=coalesce(e.quantity,1);
  n:=coalesce((SELECT sum(quantity) FROM clinic_entries WHERE tenant_id=t AND ref=e.ref AND kind=k),0)+e.quantity;
  PERFORM clinic_check(n<=parent.quantity AND (parent.detail->>'through')::date>=today,'Limit exceeded or expired.','P4009');
  UPDATE clinic_entries SET detail=detail||jsonb_build_object('used',n),state=CASE WHEN n=quantity THEN 'completed' ELSE state END WHERE tenant_id=t AND id=e.ref;
 ELSIF k='timecard' THEN
  PERFORM clinic_check(e.ends<=now() AND e.ends-e.starts<=interval '24 hours' AND NOT EXISTS(SELECT FROM clinic_entries WHERE tenant_id=t AND kind=k AND provider=e.provider AND state<>'rejected' AND starts<e.ends AND ends>e.starts),'Check for overlapping, future or excessively long hours.');
 ELSIF k='payroll' THEN
  WITH reserved AS (
   UPDATE clinic_entries SET state='reserved',detail=detail||jsonb_build_object('reserved',e.id)
   WHERE tenant_id=t AND kind='timecard' AND state='approved' AND provider=e.provider AND branch=e.branch
     AND (starts AT TIME ZONE zone)::date BETWEEN day_from AND day_to RETURNING ends-starts AS worked
  ) SELECT sum(extract(epoch FROM worked))/3600 INTO n FROM reserved;
  total:=n*e.amount+coalesce((d->>'bonus')::numeric,0)-coalesce((d->>'deduction')::numeric,0);
  PERFORM clinic_check(total>=0 AND (d->>'bonus' IS NULL OR (d->>'bonus')::numeric=round((d->>'bonus')::numeric,clinic_digits(e.currency))) AND (d->>'deduction' IS NULL OR (d->>'deduction')::numeric=round((d->>'deduction')::numeric,clinic_digits(e.currency))),'Check approved hours and pay adjustments.');
  e.quantity:=round(n,3); e.amount:=round(total,clinic_digits(e.currency));
 ELSIF k='purchase' THEN e.amount:=e.amount*e.quantity;
 ELSIF k='lot' THEN
  n:=coalesce((parent.detail->>'received')::numeric,0)+e.quantity;
  PERFORM clinic_check(n<=parent.quantity AND day_to>=today,'Check remaining order units and expiry.','P4009');
  UPDATE clinic_entries SET detail=detail||jsonb_build_object('received',n),state=CASE WHEN n=quantity THEN 'received' ELSE 'partial' END WHERE tenant_id=t AND id=e.ref;
  d:=d||jsonb_build_object('product',parent.detail->>'product'); e.amount:=e.quantity*(parent.detail->>'price')::numeric;
 ELSIF k IN ('movement','dispense') THEN
  IF k='movement' THEN
   linked:=parent;
   PERFORM clinic_check((d->>'method'='Transfer')=(d?'destination') AND (NOT d?'destination' OR (d->>'destination')::uuid<>e.branch),'For transfers choose a different destination.');
  ELSE
   PERFORM clinic_check(linked.detail->>'product'=parent.detail->>'product','The batch does not match the prescription.');
   n:=coalesce((parent.detail->>'filled')::numeric,0)+e.quantity;
   PERFORM clinic_check(n<=parent.quantity,'Quantity exceeds the authorised balance.','P4009');
   UPDATE clinic_entries SET detail=detail||jsonb_build_object('filled',n),state=CASE WHEN n=quantity THEN 'filled' ELSE 'partial' END WHERE tenant_id=t AND id=e.ref;
  END IF;
  PERFORM clinic_check((linked.detail->>'through')::date>=today AND
   (SELECT available FROM clinic_stock WHERE tenant_id=t AND branch=e.branch AND lot=linked.id)>=e.quantity,'Batch expired or insufficient stock at this site.','P4009');
  d:=d||jsonb_build_object('product',linked.detail->>'product');
 ELSIF k='return' THEN
  PERFORM clinic_check(e.quantity+coalesce((SELECT sum(quantity) FROM clinic_entries WHERE tenant_id=t AND ref=e.ref AND kind=k),0)<=parent.quantity,'Returns exceed quantity dispensed.','P4009');
  d:=d||jsonb_build_object('lot',parent.detail->>'lot');
 ELSIF k='anaesthesia' THEN
  PERFORM clinic_check(e.starts>=parent.starts,'Observation precedes the start of the case.');
 ELSIF k='result' THEN UPDATE clinic_entries SET state='review' WHERE tenant_id=t AND id=e.ref;
 ELSIF k='transfusion' THEN
  PERFORM clinic_check(e.patient<>parent.patient AND (parent.detail->>'through')::date>=today,'Check unit expiry and recipient.');
  UPDATE clinic_entries SET state='allocated' WHERE tenant_id=t AND id=e.ref;
 ELSIF k IN ('plan','blood','herd') THEN PERFORM clinic_check(day_to>=today,'Check the expiry date.');
 ELSIF k='share' THEN PERFORM clinic_check(e.ends>now() AND e.ends<=now()+interval '30 days','Set an expiry within 30 days.');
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

-- Read projection omits hidden form schemas and sensitive commission settings.
CREATE FUNCTION clinic_workspace(t uuid,who uuid,day_of date) RETURNS jsonb LANGUAGE plpgsql STABLE AS $$
DECLARE role_name text; forms jsonb; data jsonb; postings jsonb; stock jsonb; slots jsonb; changes jsonb;
BEGIN
 SELECT role INTO role_name FROM app_users WHERE tenant_id=t AND id=who AND active;
 PERFORM clinic_check(role_name IS NOT NULL AND t::text=current_setting('app.tenant_id',true),'Access denied.','P4003');
 SELECT jsonb_object_agg(key,value) INTO forms FROM jsonb_each(clinic_form()) WHERE value->'read'?role_name;
 SELECT jsonb_agg((to_jsonb(e)-'tenant_id'-'actor'-'detail'-'share_hash')||jsonb_build_object(
    'patientName',a.name,'providerName',u.name,'amount',e.amount::text,'detail',
    CASE WHEN e.kind='invoice' AND role_name NOT IN ('admin','billing') THEN
     jsonb_set(e.detail,'{lines}',(SELECT jsonb_agg(l-ARRAY['basis','commission','rule']) FROM jsonb_array_elements(e.detail->'lines') l))
     ELSE e.detail END) ORDER BY e.created DESC,e.id)
 INTO data FROM clinic_entries e LEFT JOIN animals a ON a.tenant_id=t AND a.id=e.patient
 LEFT JOIN app_users u ON u.tenant_id=t AND u.id=e.provider WHERE e.tenant_id=t AND forms?e.kind;
 SELECT jsonb_agg(jsonb_build_object('id',h.entry_id,'actor',u.name,'state',h.after_state,'at',h.created) ORDER BY h.id DESC)
 INTO changes FROM clinic_history h JOIN clinic_entries e ON e.tenant_id=t AND e.id=h.entry_id JOIN app_users u ON u.tenant_id=t AND u.id=h.actor
 WHERE h.tenant_id=t AND forms?e.kind;
 IF forms?'journal' THEN SELECT jsonb_agg((to_jsonb(q)-'tenant_id')||jsonb_build_object('amount',q.amount::text) ORDER BY q.id DESC) INTO postings FROM clinic_journal q WHERE q.tenant_id=t; END IF;
 IF forms?'balance' THEN SELECT jsonb_agg(to_jsonb(b)-'tenant_id') INTO stock FROM clinic_stock b WHERE b.tenant_id=t; END IF;
 IF forms?'slots' AND day_of IS NOT NULL THEN slots:=clinic_openings(t,day_of); END IF;
 RETURN jsonb_build_object('forms',forms,'rows',coalesce(data,'[]'),'history',coalesce(changes,'[]'),'journal',coalesce(postings,'[]'),'stock',coalesce(stock,'[]'),'slots',coalesce(slots,'[]'),
 'masters',coalesce((SELECT jsonb_agg(jsonb_build_object('kind',kind,'name',name,'id',id,'amount',amount) ORDER BY name) FROM master_entries WHERE tenant_id=t AND active),'[]'));
END $$;
