-- Keep the existing admission, care task and visit records authoritative.
-- Bind signed medication instructions and follow-up plans to immutable events.
CREATE INDEX ward_case_visits ON module_records(tenant_id,(data->>'branch_id'),status,(data->>'starts_at'))
 WHERE module_id='appointments';
CREATE INDEX ward_clinical_history ON clinic_entries(tenant_id,branch,patient,created DESC,id)
 WHERE kind IN ('encounter','lab','imaging','result','prescription');
CREATE INDEX ward_dose_events ON operation_events(tenant_id,subject,kind)
 WHERE kind IN ('ward.dose','ward.given');

CREATE VIEW ward_plans WITH (security_invoker=true) AS
 SELECT DISTINCT ON (tenant_id,branch,subject) tenant_id,branch,id,subject,link,actor,data
 FROM operation_events WHERE kind='ward.plan'
 ORDER BY tenant_id,branch,subject,created DESC,id DESC;

-- A generic outcome must not bypass the exact-dose checks for a linked occurrence.
CREATE FUNCTION ward_protect_dose() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
 IF EXISTS (SELECT FROM operation_events e WHERE e.tenant_id=OLD.tenant_id AND e.kind='ward.dose' AND e.subject=OLD.id) THEN
  PERFORM clinic_require(EXISTS (SELECT FROM operation_events x WHERE x.tenant_id=OLD.tenant_id
    AND x.kind='ward.given' AND x.subject=OLD.id AND x.data->>'status'=NEW.status),
    'Use the inpatient medication record for this task.','P4009','DOSE_REVIEW_REQUIRED');
 END IF;
 RETURN NEW;
END $$;
CREATE TRIGGER ward_protect_dose BEFORE UPDATE OF status ON care_tasks FOR EACH ROW
 WHEN (OLD.kind='medication' AND OLD.status='scheduled') EXECUTE FUNCTION ward_protect_dose();

CREATE FUNCTION ward_review_order(t uuid,b uuid,stay admissions,rx clinic_entries,pet animals,due timestamptz)
RETURNS void LANGUAGE plpgsql AS $$
DECLARE product uuid:=(rx.detail->>'product')::uuid;
BEGIN
 PERFORM clinic_require(rx.tenant_id=t AND rx.branch=b AND rx.patient=stay.animal_id
  AND (rx.visit_id IS NULL OR rx.visit_id=stay.visit_id)
  AND rx.kind='prescription' AND rx.state IN ('authorised','partial','filled')
  AND rx.detail->'alertsReviewed'='true' AND length(btrim(rx.detail->>'route'))>0
  AND rx.detail->'patientAlerts'=pet.alerts
  AND (rx.detail->>'weightKg')::numeric IS NOT DISTINCT FROM pet.weight_kg
  AND isfinite((rx.detail->>'through')::date)
  AND (rx.detail->>'through')::date >= (greatest(due,now()) AT TIME ZONE desk_zone(t,b))::date
  AND EXISTS(SELECT FROM master_entries m WHERE m.tenant_id=t AND m.id=product AND m.kind='products' AND m.active),
  'Review the active order, product, route, patient alerts, weight and expiry.','P4009','WARD_ORDER_CHANGED');
 PERFORM clinic_require(NOT EXISTS(
   SELECT FROM clinic_entries p JOIN branch_actions x ON x.tenant_id=t AND x.branch=b AND x.action='excludePair'
    AND x.subject=least(product,(p.detail->>'product')::uuid) AND x.detail->>'other'=greatest(product,(p.detail->>'product')::uuid)::text
   WHERE p.tenant_id=t AND p.patient=stay.animal_id AND p.id<>rx.id AND p.kind='prescription' AND p.state IN ('authorised','partial')
    AND NOT EXISTS(SELECT FROM branch_actions y WHERE y.tenant_id=t AND y.parent=x.id)),
   'Review the product conflict with another open order.','P4009','PRODUCT_REVIEW_REQUIRED');
END $$;

CREATE FUNCTION ward_v2_rows(t uuid,b uuid,u uuid,c jsonb) RETURNS SETOF jsonb LANGUAGE plpgsql STABLE AS $$
DECLARE r text:=desk_guard(t,b,u); k text:=c->>'action'; target uuid:=(c->>'id')::uuid;
BEGIN
 PERFORM clinic_require(r IN ('vet','nurse'),'Clinical access required.','P4003','WARD_DENIED');
 IF k='visits' THEN
  RETURN QUERY SELECT jsonb_build_object('id',v.id,'version',v.version,'name',concat_ws(' · ',p.name,p.species,o.name),
   'service',v.data->>'service','starts',v.data->>'starts_at','state',v.status,'clinician',a.name,
   'queue',q.state,'token',q.label,'queueVersion',q.version,'mine',a.id=u OR a.id IS NULL,
   'encounter',e.state,'encounterVersion',e.version,'canSign',e.provider=u,
   'body',e.detail->>'body','objective',e.detail->>'objective','assessment',e.detail->>'assessment','plan',e.detail->>'plan',
   'admission',s.stage,'alerts',p.alerts)
   FROM module_records v JOIN animals p ON p.tenant_id=t AND p.id::text=v.data->>'patient_id'
   JOIN owners o ON o.tenant_id=t AND o.id=p.owner_id
   LEFT JOIN app_users a ON a.tenant_id=t AND a.id::text=v.data->>'clinician_id'
   LEFT JOIN clinic_entries q ON q.tenant_id=t AND q.branch=b AND q.visit_id=v.id AND q.kind='queue'
   LEFT JOIN clinic_entries e ON e.tenant_id=t AND e.branch=b AND e.visit_id=v.id AND e.kind='encounter' AND e.state<>'cancelled'
   LEFT JOIN admissions s ON s.tenant_id=t AND s.visit_id=v.id
   WHERE v.tenant_id=t AND v.module_id='appointments' AND v.data->>'branch_id'=b::text
    AND v.status IN ('confirmed','arrived','completed')
   ORDER BY CASE v.status WHEN 'arrived' THEN 0 WHEN 'confirmed' THEN 1 ELSE 2 END,
    abs(extract(epoch FROM (v.data->>'starts_at')::timestamptz-now())),v.id;
 ELSIF k IN ('clinicians','nurses') THEN
  RETURN QUERY SELECT jsonb_build_object('id',x.id,'name',x.name||' · '||left(x.id::text,8))
   FROM app_users x WHERE x.tenant_id=t AND x.active AND x.role=CASE k WHEN 'nurses' THEN 'nurse' ELSE 'vet' END AND (x.desk_branch IS NULL OR x.desk_branch=b)
   ORDER BY x.name,x.id;
 ELSIF k IN ('stays','continuing') THEN
  RETURN QUERY SELECT jsonb_build_object('id',a.id,'version',a.version,'name',concat_ws(' · ',p.name,p.species,o.name),
    'ward',a.ward,'bed',a.bed,'stage',a.stage,'reason',a.reason,'attending',a.attending,
    'weightKg',p.weight_kg,'alerts',p.alerts,'patientVersion',p.version,'condition',a.condition,
    'admitted',a.admitted_at,'departure',a.discharged_at,'departureNote',a.departure_note,
    'instructions',m.data->>'instructions','medicines',m.data->>'medicines','followUp',m.data->>'followUp',
    'due',m.data->>'due','assigned',v.name,'mine',m.link=u,'planId',m.id,
    'prepared',a.discharge->'medicalApproved','ownerInformed',a.discharge->'ownerInformed',
    'pending',(SELECT count(*) FROM care_tasks z WHERE z.tenant_id=t AND z.admission_id=a.id AND z.status='scheduled'),
    'outcome',h.data->>'note','closed',h.created)
   FROM operation_stays s JOIN admissions a ON a.tenant_id=t AND a.id=s.id
   JOIN animals p ON p.tenant_id=t AND p.id=a.animal_id JOIN owners o ON o.tenant_id=t AND o.id=p.owner_id
   LEFT JOIN ward_plans m ON m.tenant_id=t AND m.branch=b AND m.subject=s.id
   LEFT JOIN app_users v ON v.tenant_id=t AND v.id=m.link
   LEFT JOIN operation_events h ON h.tenant_id=t AND h.branch=b AND h.kind='ward.followed' AND h.subject=m.id
   WHERE s.tenant_id=t AND s.branch=b AND ((k='stays' AND a.discharged_at IS NULL)
     OR (k='continuing' AND a.discharged_at IS NOT NULL AND m.id IS NOT NULL))
   ORDER BY (h.id IS NULL) DESC,(m.data->>'due')::date NULLS LAST,a.ward,a.bed,a.id;
 ELSIF k='chart' THEN
  RETURN QUERY WITH source AS (
   SELECT v.data->>'patient_id' patient FROM module_records v WHERE v.tenant_id=t AND v.id=target AND v.module_id='appointments'
    AND v.data->>'branch_id'=b::text
   UNION SELECT s.patient::text FROM operation_stays s WHERE s.tenant_id=t AND s.id=target AND s.branch=b
  )
  SELECT jsonb_build_object('id',e.id,'name',e.label,'kind',e.kind,'state',e.state,'date',e.created,
    'clinician',a.name,'body',e.detail->>'body','objective',e.detail->>'objective',
    'assessment',e.detail->>'assessment','plan',e.detail->>'plan','route',e.detail->>'route',
    'frequency',e.detail->>'frequency','through',e.detail->>'through',
    'addenda',(SELECT string_agg(h.explanation,E'\n' ORDER BY h.version) FROM clinic_history h
      WHERE h.tenant_id=t AND h.entry_id=e.id AND h.event_name='addendum'))
   FROM clinic_entries e LEFT JOIN app_users a ON a.tenant_id=t AND a.id=e.provider
   WHERE e.tenant_id=t AND e.branch=b AND e.patient IN (SELECT patient::uuid FROM source)
     AND e.kind IN ('encounter','lab','imaging','result','prescription')
   ORDER BY e.created DESC,e.id;
 ELSIF k='orders' THEN
  RETURN QUERY SELECT jsonb_build_object('id',e.id,'name',concat_ws(' · ',m.code,m.name,e.detail->>'route',e.detail->>'frequency'),
   'body',e.detail->>'body','through',e.detail->>'through','version',e.version,'state',e.state,'vet',a.name,'mine',e.provider=u)
   FROM operation_stays s JOIN clinic_entries e ON e.tenant_id=t AND e.branch=b AND e.patient=s.patient
   JOIN master_entries m ON m.tenant_id=t AND m.id::text=e.detail->>'product' AND m.active AND m.kind='products'
   JOIN app_users a ON a.tenant_id=t AND a.id=e.provider
   WHERE s.tenant_id=t AND s.id=target AND s.branch=b AND s.discharged_at IS NULL
    AND (e.visit_id IS NULL OR e.visit_id=s.visit_id) AND e.kind='prescription' AND e.state IN ('authorised','partial','filled')
   ORDER BY e.created DESC,e.id;
 ELSIF k='tasks' THEN
  RETURN QUERY SELECT jsonb_build_object('id',z.id,'version',z.version,'name',z.name,'due',z.due_at,
   'type',z.kind,'status',z.status,'actual',z.actual_at,'performedBy',z.performed_by,'note',z.note,
   'dose',m.data->>'dose','unit',m.data->>'unit','route',m.data->>'route','instructions',m.data->>'instructions',
   'frequency',m.data->>'frequency','orderState',rx.state,'orderVersion',rx.version,'visitVersion',a.version)
   FROM operation_stays s JOIN admissions a ON a.tenant_id=t AND a.id=s.id
   JOIN care_tasks z ON z.tenant_id=t AND z.admission_id=s.id
   LEFT JOIN operation_events m ON m.tenant_id=t AND m.branch=b AND m.kind='ward.dose' AND m.subject=z.id
   LEFT JOIN clinic_entries rx ON rx.tenant_id=t AND rx.branch=b AND rx.id=m.link
   WHERE s.tenant_id=t AND s.branch=b AND s.id=target
   ORDER BY (z.status='scheduled') DESC,z.due_at,z.id;
 ELSE PERFORM operation_require(false,'Select a ward view.');
 END IF;
END $$;

CREATE FUNCTION ward_visit(t uuid,b uuid,u uuid,c jsonb) RETURNS uuid LANGUAGE plpgsql AS $$
DECLARE k text:=c->>'action'; v module_records; pet uuid; provider uuid; q clinic_entries; e clinic_entries;
 target uuid; details jsonb; doc text; staff text;
BEGIN
 SELECT * INTO v FROM module_records WHERE tenant_id=t AND id=(c->>'id')::uuid
   AND module_id='appointments' AND data->>'branch_id'=b::text FOR UPDATE;
 PERFORM clinic_require(FOUND AND v.version=(c->>'version')::bigint,
   'Refresh the visit for this branch.','P4009','VERSION_CONFLICT');
 pet:=(v.data->>'patient_id')::uuid;
 provider:=nullif(v.data->>'clinician_id','')::uuid;
 IF k='arrive' THEN
  PERFORM operation_require(v.status='confirmed' AND (v.data->>'starts_at')::timestamptz IS NOT NULL
    AND ((v.data->>'starts_at')::timestamptz AT TIME ZONE desk_zone(t,b))::date <= (now() AT TIME ZONE desk_zone(t,b))::date,
    'Confirm the visit and check its branch date before check-in.');
  UPDATE module_records SET status='arrived',updated_at=now(),version=version+1 WHERE tenant_id=t AND id=v.id;
  RETURN v.id;
 END IF;
 SELECT * INTO q FROM clinic_entries WHERE tenant_id=t AND branch=b AND kind='queue' AND patient=pet AND visit_id=v.id FOR UPDATE;
 PERFORM clinic_require(FOUND AND q.version=(c->>'queueVersion')::bigint AND v.status IN ('arrived','completed'),
    'Refresh the queue token.','P4009','VERSION_CONFLICT');
 IF k IN ('call','begin') THEN
  PERFORM operation_require(v.status='arrived','This visit is closed.');
  PERFORM hospital_command(t,u,'queue',jsonb_build_object('id',q.id,'version',q.version,
   'move',CASE k WHEN 'call' THEN 'called' ELSE 'consulting' END));
  RETURN q.id;
 END IF;
 SELECT * INTO e FROM clinic_entries WHERE tenant_id=t AND branch=b AND kind='encounter' AND patient=pet
  AND visit_id=v.id AND state<>'cancelled' FOR UPDATE;
 IF k='startNote' THEN
  PERFORM operation_require(q.state='consulting' AND v.status='arrived' AND e.id IS NULL
    AND (provider IS NULL OR provider=u),'Start the consultation with its assigned vet first.');
  details:=jsonb_build_object('patient',pet,'provider',u,'branch',b,'name',btrim(c->>'reason'),
    'body',c->>'body','objective',c->>'objective','assessment',c->>'assessment','plan',c->>'plan');
  RETURN (hospital_command(t,u,'encounter',jsonb_build_object('visitId',v.id,'fields',jsonb_strip_nulls(details)))->>'id')::uuid;
 END IF;
 PERFORM clinic_require(e.id IS NOT NULL AND e.version=(c->>'encounterVersion')::bigint,
  'Refresh this clinical note.','P4009','VERSION_CONFLICT');
 PERFORM clinic_require(e.provider=u,'Assigned veterinarian required.','P4003','WARD_DENIED');
 IF k='revise' THEN
  details:=jsonb_build_object('body',c->>'body','objective',c->>'objective','assessment',c->>'assessment','plan',c->>'plan');
  PERFORM hospital_command(t,u,'encounter',jsonb_build_object('id',e.id,'move','revise','version',e.version,
    'reason',c->>'note','note',jsonb_strip_nulls(details)));
  RETURN e.id;
 ELSIF k IN ('sign','addendum') THEN
  PERFORM hospital_command(t,u,'encounter',jsonb_build_object('id',e.id,'version',e.version,
   'move',CASE k WHEN 'sign' THEN 'signed' ELSE k END)||CASE WHEN k='sign' THEN '{}'::jsonb ELSE jsonb_build_object('reason',c->>'note') END);
  RETURN e.id;
 ELSIF k='closeVisit' THEN
  PERFORM operation_require(e.state='signed' AND v.status='arrived','Sign the clinical note before closing the visit.');
  PERFORM hospital_command(t,u,'queue',jsonb_build_object('id',q.id,'version',q.version,'move','completed'));
  RETURN q.id;
 END IF;
 PERFORM operation_require(k='admit' AND v.status='arrived' AND q.state='consulting' AND length(btrim(c->>'ward')) BETWEEN 1 AND 80
  AND length(btrim(c->>'bed')) BETWEEN 1 AND 80 AND length(btrim(c->>'reason')) BETWEEN 1 AND 2000,
  'Check the visit, ward, bed and reason for admission.');
 SELECT name INTO STRICT doc FROM app_users WHERE tenant_id=t AND id=u;
 IF c?'nurse' THEN
  SELECT name INTO staff FROM app_users WHERE tenant_id=t AND id=(c->>'nurse')::uuid AND active AND role='nurse'
    AND (desk_branch IS NULL OR desk_branch=b);
  PERFORM operation_require(FOUND,'Choose a nurse for this branch.');
 END IF;
 PERFORM clinic_require(NOT EXISTS(SELECT FROM admissions a WHERE a.tenant_id=t AND (a.visit_id=v.id OR
    (a.discharged_at IS NULL AND (a.animal_id=pet OR (lower(a.ward)=lower(btrim(c->>'ward')) AND lower(a.bed)=lower(btrim(c->>'bed'))))))),
   'Verify the active admission or bed assignment.','P4009','WARD_OCCUPIED');
 target:=gen_random_uuid();
 INSERT INTO admissions(id,tenant_id,animal_id,ward,bed,reason,attending,nurse,visit_id)
  VALUES(target,t,pet,btrim(c->>'ward'),btrim(c->>'bed'),btrim(c->>'reason'),doc,coalesce(staff,''),v.id);
 PERFORM operation_log(t,b,u,'ward.admitted',target,v.id,jsonb_build_object('provider',u,'nurse',c->>'nurse'));
 RETURN target;
END $$;

CREATE FUNCTION ward_task(t uuid,b uuid,u uuid,stay admissions,c jsonb) RETURNS uuid LANGUAGE plpgsql AS $$
DECLARE k text:=c->>'action'; txt text:=btrim(c->>'note'); pet animals; rx clinic_entries; task care_tasks;
 order_event operation_events; clinician text; drug text; actual timestamptz; due timestamptz; outcome text:=c->>'status';
 dose text:=btrim(c->>'dose'); unit text:=btrim(c->>'unit'); data jsonb;
BEGIN
 IF k IN ('schedule','dose') THEN
  due:=(c->>'due')::timestamptz;
  PERFORM operation_require(isfinite(due) AND due>=stay.admitted_at AND
    (SELECT count(*) FROM care_tasks WHERE tenant_id=t AND admission_id=stay.id)<2000,
    'Check the due time and admission.');
  task.id:=gen_random_uuid();
  IF k='schedule' THEN
   PERFORM operation_require(c->>'type' IN ('observation','feeding','communication','other') AND length(txt) BETWEEN 1 AND 200,
    'Choose a care type and describe the task.');
   INSERT INTO care_tasks(id,tenant_id,admission_id,name,kind,due_at) VALUES(task.id,t,stay.id,txt,c->>'type',due);
   RETURN task.id;
  END IF;
  SELECT * INTO rx FROM clinic_entries WHERE tenant_id=t AND branch=b AND id=(c->>'order')::uuid AND kind='prescription' FOR UPDATE;
  PERFORM clinic_require(FOUND AND rx.version=(c->>'orderVersion')::bigint AND rx.provider=u,
   'Refresh the order and schedule as its prescriber.','P4009','WARD_ORDER_CHANGED');
  SELECT * INTO STRICT pet FROM animals WHERE tenant_id=t AND id=stay.animal_id FOR UPDATE;
  PERFORM clinic_require(pet.version=(c->>'patientVersion')::bigint,'Check the patient details again.','P4009','VERSION_CONFLICT');
  PERFORM ward_review_order(t,b,stay,rx,pet,due);
  PERFORM operation_require(dose ~ '^[0-9]{1,9}(\.[0-9]{1,6})?$' AND dose::numeric>0
    AND length(unit) BETWEEN 1 AND 32 AND length(txt) BETWEEN 1 AND 500,
    'Enter the exact dose, unit and monitoring instructions.');
  PERFORM clinic_require(NOT EXISTS(SELECT FROM operation_events m JOIN care_tasks z ON z.tenant_id=t AND z.id=m.subject
    WHERE m.tenant_id=t AND m.branch=b AND m.kind='ward.dose' AND m.link=rx.id
    AND z.admission_id=stay.id AND z.due_at=due AND z.status IN ('scheduled','completed')),
    'This order already has a dose for that time.','P4009','DUPLICATE_DOSE');
  SELECT name INTO STRICT drug FROM master_entries WHERE tenant_id=t AND id=(rx.detail->>'product')::uuid;
  INSERT INTO care_tasks(id,tenant_id,admission_id,name,kind,due_at) VALUES(task.id,t,stay.id,
    concat_ws(' · ',drug,dose||' '||unit,rx.detail->>'route'),'medication',due);
  PERFORM operation_log(t,b,u,'ward.dose',task.id,rx.id,jsonb_build_object('dose',dose,'unit',unit,'product',rx.detail->>'product',
    'route',rx.detail->>'route','frequency',rx.detail->>'frequency','instructions',concat_ws(E'\n',rx.detail->>'body',txt)),task.id::text);
  RETURN task.id;
 END IF;
 SELECT * INTO task FROM care_tasks WHERE tenant_id=t AND id=(c->>'task')::uuid AND admission_id=stay.id FOR UPDATE;
 PERFORM clinic_require(FOUND AND task.version=(c->>'taskVersion')::bigint AND task.status='scheduled' AND task.kind='medication',
  'Refresh the medication task.','P4009','VERSION_CONFLICT');
 SELECT * INTO order_event FROM operation_events WHERE tenant_id=t AND branch=b AND kind='ward.dose' AND subject=task.id;
 PERFORM operation_require(FOUND,'Use the original medication workflow for this task.');
 actual:=(c->>'actual')::timestamptz;
 PERFORM operation_require(outcome IN ('completed','held','not_performed','cancelled')
  AND actual BETWEEN stay.admitted_at AND clock_timestamp() AND length(txt) BETWEEN 1 AND 1500,
  'Check the outcome, time and clinical note.');
 SELECT name INTO STRICT clinician FROM app_users WHERE tenant_id=t AND id=u;
 data:=jsonb_build_object('note',txt,'status',outcome,'actual',actual);
 IF outcome='completed' THEN
  SELECT * INTO rx FROM clinic_entries WHERE tenant_id=t AND branch=b AND id=order_event.link FOR UPDATE;
  PERFORM clinic_require(FOUND AND rx.version=(c->>'orderVersion')::bigint,
   'The order changed. Reload the medication record.','P4009','WARD_ORDER_CHANGED');
  SELECT * INTO STRICT pet FROM animals WHERE tenant_id=t AND id=stay.animal_id FOR UPDATE;
  PERFORM clinic_require(pet.version=(c->>'patientVersion')::bigint,'Check the patient details again.','P4009','VERSION_CONFLICT');
  PERFORM ward_review_order(t,b,stay,rx,pet,task.due_at);
  PERFORM clinic_require(dose ~ '^[0-9]{1,9}(\.[0-9]{1,6})?$' AND dose::numeric=(order_event.data->>'dose')::numeric
    AND unit=order_event.data->>'unit' AND btrim(c->>'route')=order_event.data->>'route'
    AND rx.detail->>'route'=order_event.data->>'route' AND rx.detail->>'product'=order_event.data->>'product',
   'Verify the prescribed dose, unit and route. Document exceptions separately.','P4009','DOSE_MISMATCH');
  data:=data||jsonb_build_object('dose',dose,'unit',unit,'route',c->>'route');
 END IF;
 PERFORM operation_log(t,b,u,'ward.given',task.id,order_event.link,data,task.id::text);
 UPDATE care_tasks SET status=outcome,actual_at=actual,recorded_at=clock_timestamp(),performed_by=clinician,note=txt,
  version=version+1 WHERE tenant_id=t AND id=task.id;
 RETURN task.id;
END $$;

CREATE FUNCTION ward_v2_command(t uuid,b uuid,u uuid,c jsonb) RETURNS jsonb LANGUAGE plpgsql AS $$
DECLARE k text:=c->>'action'; r text; stay admissions; id_out uuid; m ward_plans;
 info jsonb; vet_id uuid; clinician text; note text:=btrim(c->>'note');
BEGIN
 PERFORM clinic_lock(t);
 r:=desk_guard(t,b,u);
 PERFORM clinic_require(CASE
  WHEN k IN ('arrive','call','begin','schedule','outcome','informed','depart') THEN r IN ('vet','nurse')
  WHEN k='administer' THEN r='vet' OR (r='nurse' AND c->>'status'<>'cancelled')
  WHEN k IN ('startNote','revise','sign','addendum','closeVisit','admit','dose','plan','followed') THEN r='vet'
  ELSE false END,'Clinical role required for this action.','P4003','WARD_DENIED');
 PERFORM operation_require(c->'checked'='true','Review the patient and confirm the action.');
 PERFORM set_config('app.actor_id',u::text,true);
 IF k IN ('arrive','call','begin','startNote','revise','sign','addendum','closeVisit','admit') THEN
  id_out:=ward_visit(t,b,u,c);
  PERFORM operation_log(t,b,u,'ward.'||k,(c->>'id')::uuid,id_out,'{}');
  RETURN jsonb_build_object('id',id_out);
 END IF;
 SELECT a.* INTO stay FROM admissions a JOIN operation_stays s ON s.tenant_id=t AND s.branch=b AND s.id=a.id
 WHERE a.tenant_id=t AND a.id=(c->>'id')::uuid FOR UPDATE OF a;
 PERFORM clinic_require(FOUND AND stay.version=(c->>'version')::bigint AND
   (stay.discharged_at IS NOT NULL)=(k='followed'),'Refresh the admission for this branch.','P4009','VERSION_CONFLICT');
 SELECT * INTO m FROM ward_plans WHERE tenant_id=t AND branch=b AND subject=stay.id;
 id_out:=stay.id;
 IF k IN ('schedule','dose','administer') THEN
  id_out:=ward_task(t,b,u,stay,c);
  PERFORM operation_log(t,b,u,'ward.'||CASE WHEN k='dose' THEN 'scheduledDose' ELSE k END,stay.id,id_out,'{}');
 ELSIF k='outcome' THEN
  RETURN clinical_v2_command(t,b,u,c);
 ELSIF k='plan' THEN
  vet_id:=(c->>'assigned')::uuid;
  SELECT name INTO clinician FROM app_users WHERE tenant_id=t AND id=vet_id AND role='vet' AND active
    AND (desk_branch IS NULL OR desk_branch=b);
  PERFORM operation_require(FOUND AND stay.stage IN ('admitted','active_care','recovery','discharge_preparation')
    AND length(btrim(c->>'instructions')) BETWEEN 1 AND 4000 AND length(btrim(c->>'medicines')) BETWEEN 1 AND 2000
    AND length(btrim(c->>'followUp')) BETWEEN 1 AND 1000 AND isfinite((c->>'due')::date)
    AND (c->>'due')::date >= (now() AT TIME ZONE desk_zone(t,b))::date,
    'Choose a veterinarian, follow-up date, instructions and reconciled medicines.');
  info:=jsonb_build_object('instructions',btrim(c->>'instructions'),'medicines',btrim(c->>'medicines'),
    'followUp',btrim(c->>'followUp'),'due',(c->>'due')::date,
    'owner',(SELECT owner_id FROM animals WHERE tenant_id=t AND id=stay.animal_id));
  id_out:=operation_log(t,b,u,'ward.plan',stay.id,vet_id,info);
  UPDATE admissions SET stage='discharge_preparation',attending=clinician,
    discharge='{"medicalApproved":true,"instructionsReady":true,"medicinesReady":true,"followUpAssigned":true,"ownerInformed":false}'
   WHERE tenant_id=t AND id=stay.id;
 ELSE
  PERFORM clinic_require(m.id=(c->>'planId')::uuid,'Review the current plan.','P4009','PLAN_CHANGED');
  PERFORM operation_require(length(note) BETWEEN 1 AND 2000,'Document the outcome.');
  IF k='followed' THEN
   PERFORM clinic_require(m.link=u,'Assigned veterinarian required.','P4003','WARD_DENIED');
   PERFORM clinic_require(NOT EXISTS(SELECT FROM operation_events WHERE tenant_id=t AND branch=b AND kind='ward.followed' AND subject=m.id),
     'Follow-up already recorded.','P4009','FOLLOWUP_CLOSED');
   id_out:=operation_log(t,b,u,'ward.followed',m.id,stay.id,jsonb_build_object('note',note),m.id::text);
  ELSE
   PERFORM clinic_require(stay.stage='discharge_preparation'
    AND EXISTS(SELECT FROM animals a WHERE a.tenant_id=t AND a.id=stay.animal_id AND a.owner_id::text=m.data->>'owner')
    AND EXISTS(SELECT FROM app_users x WHERE x.tenant_id=t AND x.id=m.link AND x.active AND x.role='vet' AND
      (x.desk_branch IS NULL OR x.desk_branch=b) AND x.name=stay.attending)
    AND (m.data->>'due')::date >= (now() AT TIME ZONE desk_zone(t,b))::date,
    'Review the owner, discharge plan, due date and responsible clinician.','P4009','PLAN_CHANGED');
   IF k='informed' THEN
    PERFORM operation_log(t,b,u,'ward.informed',m.id,stay.id,jsonb_build_object('note',note));
    UPDATE admissions SET discharge=discharge||'{"ownerInformed":true}' WHERE tenant_id=t AND id=stay.id;
   ELSE
    PERFORM clinic_require(stay.discharge @> '{"medicalApproved":true,"instructionsReady":true,"medicinesReady":true,"followUpAssigned":true,"ownerInformed":true}'
      AND EXISTS(SELECT FROM operation_events WHERE tenant_id=t AND branch=b AND kind='ward.informed' AND subject=m.id),
      'Record the owner discussion for this plan.','P4009','CHECKLIST_INCOMPLETE');
    PERFORM clinic_require(NOT EXISTS(SELECT FROM care_tasks WHERE tenant_id=t AND admission_id=stay.id AND status='scheduled')
     AND NOT EXISTS(SELECT FROM handovers WHERE tenant_id=t AND admission_id=stay.id AND accepted_at IS NULL),
     'Resolve scheduled care and outstanding handovers first.','P4009','CARE_PENDING');
    PERFORM clinic_require(NOT EXISTS(SELECT FROM clinic_entries e WHERE e.tenant_id=t AND e.branch=b AND
     (e.visit_id=stay.visit_id OR EXISTS(
        SELECT FROM care_tasks z JOIN operation_events d ON d.tenant_id=t AND d.branch=b AND d.kind='ward.dose'
          AND d.subject=z.id AND d.link=e.id
        WHERE z.tenant_id=t AND z.admission_id=stay.id AND z.kind='medication'))
     AND e.patient=stay.animal_id AND
     ((e.kind='encounter' AND e.state='draft') OR (e.kind='prescription' AND e.state IN ('draft','authorised','partial'))
     OR (e.kind='result' AND e.state IN ('review','signed') AND e.detail->>'flag'='Critical'))),
     'Resolve unsigned notes, unfilled orders and pending critical reports.','P4009','VISIT_WORK_PENDING');
    UPDATE admissions SET stage='discharged',discharged_at=now(),disposition='routine',departure_note=note WHERE tenant_id=t AND id=stay.id;
    PERFORM operation_log(t,b,u,'ward.departed',stay.id,m.id,jsonb_build_object('note',note),stay.id::text);
   END IF;
  END IF;
 END IF;
 UPDATE admissions SET version=version+1 WHERE tenant_id=t AND id=stay.id;
 RETURN jsonb_build_object('id',id_out);
END $$;
