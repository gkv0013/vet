-- A branch vet may review only the unchanged response to that site's invitation.
-- No bearer token is exposed. The original register command retains version,
-- role, owner, state, request identity and append-only history checks.
CREATE VIEW clinical_consent_scope WITH (security_invoker=true) AS
 SELECT i.tenant_id,i.branch,i.subject patient,m.id,m.version,m.status,m.data,m.created_at,
   coalesce(h.step,0) step,h.state,h.note
 FROM operation_events i
 JOIN operation_events r ON r.tenant_id=i.tenant_id AND r.branch=i.branch AND r.kind='consentAnswer' AND r.subject=i.id
 JOIN module_records m ON m.tenant_id=i.tenant_id AND m.module_id='consents' AND m.id=r.link
    AND m.data=r.data->'snapshot' AND m.status=r.data->>'status'
    AND m.data->>'patient_id'=i.subject::text AND m.data->>'decision_maker_client_id'=i.link::text
 LEFT JOIN LATERAL (SELECT e.step,e.state,e.note FROM register_events e
    WHERE e.tenant_id=m.tenant_id AND e.record_id=m.id ORDER BY e.step DESC LIMIT 1) h ON true
 WHERE i.kind='consentLink';

-- Preserve the whole command implementation. Fail migration if its original
-- permission check changed, so a future change cannot silently broaden access.
DO $migration$
DECLARE
 definition text:=pg_get_functiondef('register_command(uuid,uuid,text,uuid,jsonb)'::regprocedure);
 original constant text:='SELECT role INTO r FROM app_users WHERE tenant_id=t AND id=who AND active AND desk_branch IS NULL;';
 replacement constant text:=$gate$SELECT a.role INTO r FROM app_users a WHERE a.tenant_id=t AND a.id=who AND a.active
   AND (a.desk_branch IS NULL OR (a.role='vet' AND m='consents' AND action_name IN ('consent','withdraw')
    AND EXISTS(SELECT FROM clinical_consent_scope s
     WHERE s.tenant_id=t AND s.branch=a.desk_branch AND s.id=rid AND s.status='authorized')));$gate$;
BEGIN
 IF strpos(definition,original)=0 THEN RAISE EXCEPTION 'Review register command scope before installing branch consent'; END IF;
 EXECUTE replace(definition,original,replacement);
END $migration$;

-- Use the same held-stock and bin checks as checkout. This function adds the
-- legacy ledger's tenant-day expiry guard when branches span time zones.
CREATE FUNCTION clinical_pickable(t uuid,b uuid)
RETURNS TABLE(id uuid,label text,product uuid,expiry date,units numeric)
LANGUAGE sql STABLE AS $$
 SELECT s.lot,s.batch,s.product,s.expiry,s.available FROM checkout_stock(t,b) s
 WHERE s.expiry>=(SELECT (now() AT TIME ZONE time_zone)::date FROM tenants WHERE tenants.id=t)
$$;

-- Per-branch viewer revision. A changed viewer must never silently redirect
-- existing studies to a new host. The application makes no request to the URL.
-- Each revision supersedes its predecessor even if the wall clock moves back.
CREATE VIEW clinical_current_viewers WITH (security_invoker=true) AS
 SELECT x.* FROM operation_events x
 WHERE x.kind='studyViewer' AND x.subject=x.branch
  AND NOT EXISTS (SELECT FROM operation_events z WHERE z.tenant_id=x.tenant_id
    AND z.branch=x.branch AND z.kind='studyViewer' AND z.link=x.id);

CREATE VIEW clinical_active_studies WITH (security_invoker=true) AS
 SELECT x.tenant_id,x.branch,x.subject imaging,x.id attachment,x.link viewer,x.data->>'uid' uid
 FROM operation_events x WHERE x.kind='studyLink'
  AND NOT EXISTS (SELECT FROM operation_events z WHERE z.tenant_id=x.tenant_id AND z.branch=x.branch
    AND z.kind='studyUnlink' AND z.subject=x.id);

CREATE FUNCTION clinical_v2_study(t uuid,b uuid,u uuid,c jsonb) RETURNS jsonb LANGUAGE plpgsql AS $$
DECLARE k text:=c->>'action'; r text; viewer operation_events; im clinic_entries; active clinical_active_studies;
 endpoint text:=btrim(c->>'endpoint'); study_uid text:=btrim(c->>'uid'); note text:=btrim(c->>'note'); event_id uuid;
BEGIN
 PERFORM clinic_lock(t);
 r:=desk_guard(t,b,u);
 PERFORM clinic_require((k IN ('setViewer','disableViewer') AND r='admin') OR
   (k IN ('linkStudy','unlinkStudy','viewStudy') AND r='vet'),'Access denied.','P4003','CLINICAL_FORBIDDEN');
 SELECT * INTO viewer FROM clinical_current_viewers WHERE tenant_id=t AND branch=b;
 PERFORM clinic_require(viewer.id IS NOT DISTINCT FROM (c->>'viewer')::uuid,
   'Refresh the current viewer configuration.','P4009','VERSION_CONFLICT');
 PERFORM operation_require(c->'checked'='true' AND (k='viewStudy' OR length(note) BETWEEN 2 AND 600),
   'Confirm the review and document any changes.');
 IF k IN ('setViewer','disableViewer') THEN
  IF k='setViewer' THEN
   -- Only an HTTPS DNS origin and simple path. No credentials, template
   -- expressions, fragments, port overrides, arbitrary escapes or query data.
   PERFORM operation_require(length(endpoint)<=350 AND endpoint COLLATE "C" ~
    '^https://([A-Za-z0-9]([A-Za-z0-9-]{0,61}[A-Za-z0-9])?[.])+[A-Za-z]{2,63}(/[A-Za-z0-9_-]+)*/?$',
    'Use a credential-free HTTPS host and optional viewer path.');
  ELSE
   PERFORM operation_require(viewer.data->>'endpoint' IS NOT NULL,'There is no active viewer here.');
   endpoint:=NULL;
  END IF;
  event_id:=operation_log(t,b,u,'studyViewer',b,viewer.id,jsonb_build_object('endpoint',endpoint,'note',note),
    coalesce(viewer.id::text,'first'));
  RETURN jsonb_build_object('id',event_id,'action',k);
 END IF;
 SELECT * INTO im FROM clinic_entries WHERE tenant_id=t AND branch=b AND kind='imaging' AND id=(c->>'id')::uuid
  AND state IN ('acquired','review','reported') FOR UPDATE;
 PERFORM clinic_require(FOUND AND im.version=(c->>'version')::bigint,'Refresh the study.','P4009','VERSION_CONFLICT');
 SELECT * INTO active FROM clinical_active_studies x WHERE x.tenant_id=t AND x.branch=b AND x.imaging=im.id;
 PERFORM clinic_require(active.attachment IS NOT DISTINCT FROM (c->>'attachment')::uuid,
  'The link changed. Refresh the study.','P4009','VERSION_CONFLICT');
 IF k='unlinkStudy' THEN
  PERFORM operation_require(active.attachment IS NOT NULL,'This study has no link.');
  event_id:=operation_log(t,b,u,'studyUnlink',active.attachment,im.id,jsonb_build_object('note',note),active.attachment::text);
 ELSIF k='linkStudy' THEN
  PERFORM operation_require(active.attachment IS NULL AND viewer.data->>'endpoint' IS NOT NULL,'Choose an unlinked study and active viewer.');
  PERFORM operation_require(jsonb_typeof(c->'uid')='string' AND length(study_uid) BETWEEN 3 AND 64
    AND study_uid COLLATE "C" ~ '^(0|1|2)([.](0|[1-9][0-9]*))+$'
    AND (left(study_uid,1)='2' OR split_part(study_uid,'.',2) ~ '^[0-3]?[0-9]$'),
    'Enter a valid DICOM Study Instance UID with up to 64 characters.');
  PERFORM clinic_require(NOT EXISTS(SELECT FROM clinical_active_studies x WHERE x.tenant_id=t AND x.branch=b AND x.uid=study_uid),
    'This UID is linked to another order. Review the existing link.','P4009','DUPLICATE_STUDY');
  event_id:=operation_log(t,b,u,'studyLink',im.id,viewer.id,
    jsonb_build_object('uid',study_uid,'patient',im.patient,'note',note,'version',im.version));
 ELSE
  PERFORM clinic_require(viewer.id=active.viewer AND viewer.data->>'endpoint' IS NOT NULL,
   'The link has expired or been disabled.','P4009','VIEWER_UNAVAILABLE');
  event_id:=operation_log(t,b,u,'studyAccess',active.attachment,im.id,jsonb_build_object('viewer',viewer.id));
  RETURN jsonb_build_object('id',event_id,'url',(viewer.data->>'endpoint')||'?StudyInstanceUIDs='||active.uid);
 END IF;
 RETURN jsonb_build_object('id',event_id,'action',k);
END $$;

CREATE FUNCTION clinical_v2_rows(t uuid,b uuid,u uuid,c jsonb) RETURNS SETOF jsonb LANGUAGE plpgsql STABLE AS $$
DECLARE k text:=c->>'action'; r text:=desk_guard(t,b,u); target uuid:=(c->>'id')::uuid;
BEGIN
 PERFORM clinic_require(CASE
  WHEN k='decisions' THEN r='vet'
  WHEN k='imaging' THEN r='vet'
  WHEN k='viewer' THEN r='admin'
  WHEN k IN ('patients','products') THEN r='vet'
  WHEN k='orders' THEN r IN ('vet','inventory','admin')
  WHEN k='lots' THEN r IN ('vet','inventory')
  WHEN k IN ('ward','observations','tasks','team') THEN r IN ('vet','nurse','admin')
  ELSE false END,'Access denied.','P4003','CLINICAL_FORBIDDEN');
 IF k='viewer' THEN
  RETURN QUERY SELECT jsonb_build_object('id',b,'viewer',e.id,'name','PACS','endpoint',e.data->>'endpoint',
    'state',CASE WHEN e.data->>'endpoint' IS NULL THEN 'disabled' ELSE 'active' END)
   FROM (SELECT 1) base LEFT JOIN clinical_current_viewers e ON e.tenant_id=t AND e.branch=b;
 ELSIF k='imaging' THEN
  RETURN QUERY SELECT jsonb_build_object('id',e.id,'name',concat_ws(' · ',p.name,p.species,e.label),'version',e.version,
    'method',e.detail->>'method','state',e.state,'viewer',v.id,'endpoint',v.data->>'endpoint','attachment',a.attachment,
    'uid',a.uid,'enabled',a.viewer=v.id AND v.data->>'endpoint' IS NOT NULL)
   FROM clinic_entries e JOIN animals p ON p.tenant_id=t AND p.id=e.patient
   LEFT JOIN clinical_active_studies a ON a.tenant_id=t AND a.branch=b AND a.imaging=e.id
   LEFT JOIN clinical_current_viewers v ON v.tenant_id=t AND v.branch=b
   WHERE e.tenant_id=t AND e.branch=b AND e.kind='imaging' AND e.state IN ('acquired','review','reported')
   ORDER BY e.created DESC,e.id;
 ELSIF k='decisions' THEN
  RETURN QUERY SELECT jsonb_build_object('id',s.id,'name',a.name,'owner',o.name,'version',s.version,'step',s.step,
   'scope',s.data->>'scope','authority',s.data->>'authority_evidence','discussion',s.data->>'discussion',
   'response',s.status,'evidence',s.data->>'signature_evidence','date',s.data->>'decided_at',
   'state',coalesce(s.state,CASE WHEN s.status='authorized' THEN 'review' ELSE 'declined' END),'note',s.note)
  FROM clinical_consent_scope s JOIN animals a ON a.tenant_id=t AND a.id=s.patient
  JOIN owners o ON o.tenant_id=t AND o.id=(s.data->>'decision_maker_client_id')::uuid
  WHERE s.tenant_id=t AND s.branch=b ORDER BY s.created_at DESC,s.id;
 ELSIF k='patients' THEN
  RETURN QUERY SELECT jsonb_build_object('id',a.id,'name',concat_ws(' · ',a.name,a.species,o.name,left(a.id::text,8)),
   'version',a.version,'weightKg',a.weight_kg,'alerts',a.alerts)
  FROM animals a JOIN owners o ON o.tenant_id=t AND o.id=a.owner_id
  WHERE a.tenant_id=t AND operation_patient(t,b,u,a.id) ORDER BY a.name,a.id;
 ELSIF k='products' THEN
  RETURN QUERY SELECT jsonb_build_object('id',e.id,'name',e.code||' · '||e.name)
  FROM master_entries e WHERE e.tenant_id=t AND e.active AND e.kind='products' ORDER BY e.name,e.id;
 ELSIF k='orders' THEN
  RETURN QUERY SELECT jsonb_build_object('id',e.id,'version',e.version,'patientVersion',a.version,
   'name',concat_ws(' · ',a.name,a.species,o.name,left(a.id::text,8)),'product',m.code||' · '||m.name,
   'quantity',e.quantity,'remaining',e.quantity-coalesce((e.detail->>'filled')::numeric,0),
   'weightKg',CASE WHEN r='vet' THEN a.weight_kg END,'alerts',CASE WHEN r='vet' THEN a.alerts END,
   'instructions',e.detail->>'body','route',e.detail->>'route','frequency',e.detail->>'frequency',
   'through',e.detail->>'through','state',e.state,'vet',v.name,'mine',e.provider=u,'date',e.created,
   'replacement',x.data->>'reason')
  FROM clinic_entries e JOIN animals a ON a.tenant_id=t AND a.id=e.patient
  JOIN owners o ON o.tenant_id=t AND o.id=a.owner_id
  JOIN app_users v ON v.tenant_id=t AND v.id=e.provider
  JOIN master_entries m ON m.tenant_id=t AND m.id=(e.detail->>'product')::uuid
  LEFT JOIN operation_events x ON x.tenant_id=t AND x.branch=b AND x.kind='rxReplacement' AND x.link=e.id
  WHERE e.tenant_id=t AND e.branch=b AND e.kind='prescription'
   AND (r<>'inventory' OR e.state IN ('authorised','partial'))
  ORDER BY (e.state IN ('authorised','partial','draft')) DESC,e.created DESC,e.id;
 ELSIF k='lots' THEN
  RETURN QUERY SELECT jsonb_build_object('id',s.id,'name',s.label,'expiry',s.expiry,'units',s.units)
  FROM clinical_pickable(t,b) s JOIN clinic_entries e ON e.tenant_id=t AND e.branch=b AND e.id=target AND e.kind='prescription'
   AND e.state IN ('authorised','partial') AND e.detail->>'product'=s.product::text
  ORDER BY s.expiry,s.id;
 ELSIF k='ward' THEN
  RETURN QUERY SELECT jsonb_build_object('id',a.id,'name',concat_ws(' · ',p.name,p.species,a.ward,a.bed),'version',a.version,
   'stage',a.stage,'condition',a.condition,'reason',a.reason,'alerts',p.alerts,'since',a.admitted_at,
   'handoverVersion',coalesce(h.version,0),'handover',h.note,'from',h.from_staff,'recipient',h.to_staff,'accepted',h.accepted_at,
   'mine',h.to_staff_id=u AND h.accepted_at IS NULL)
  FROM operation_stays s JOIN admissions a ON a.tenant_id=t AND s.id=a.id
  JOIN animals p ON p.tenant_id=t AND p.id=s.patient
  LEFT JOIN handovers h ON h.tenant_id=t AND h.admission_id=a.id
  WHERE s.tenant_id=t AND s.branch=b AND s.discharged_at IS NULL ORDER BY a.ward,a.bed,a.id;
 ELSIF k='team' THEN
  RETURN QUERY SELECT jsonb_build_object('id',x.id,'name',concat_ws(' · ',x.name,x.role,left(x.id::text,8)))
  FROM app_users x WHERE x.tenant_id=t AND x.active AND x.role IN ('vet','nurse') AND x.id<>u
    AND (x.desk_branch IS NULL OR x.desk_branch=b) ORDER BY x.name,x.id;
 ELSIF k='observations' THEN
  RETURN QUERY SELECT o.readings||jsonb_build_object('id',o.id,'date',o.recorded_at,'staff',x.name)
  FROM operation_stays s JOIN ward_observations o ON o.tenant_id=t AND o.admission_id=s.id
  JOIN app_users x ON x.tenant_id=t AND x.id=o.actor
  WHERE s.tenant_id=t AND s.branch=b AND s.id=target ORDER BY o.recorded_at DESC,o.id;
 ELSE
  RETURN QUERY SELECT jsonb_build_object('id',a.id,'version',a.version,'name',a.name,'type',a.kind,'due',a.due_at,
   'state',a.status,'staff',a.performed_by,'actual',a.actual_at,'note',a.note)
  FROM operation_stays s JOIN care_tasks a ON a.tenant_id=t AND a.admission_id=s.id
  WHERE s.tenant_id=t AND s.branch=b AND s.id=target ORDER BY (a.status='scheduled') DESC,a.due_at,a.id;
 END IF;
END $$;

-- One command dispatcher for the three branch-specific workflows. Authority,
-- prescription owner, quantities, admission and identity come from stored rows.
CREATE FUNCTION clinical_v2_command(t uuid,b uuid,u uuid,c jsonb) RETURNS jsonb LANGUAGE plpgsql AS $$
DECLARE
 k text:=c->>'action'; target uuid:=(c->>'id')::uuid; rev bigint:=(c->>'version')::bigint;
 r text; reason text:=btrim(coalesce(c->>'note','')); staff text; destination app_users;
 p animals; rx clinic_entries; stay admissions; hand handovers; task care_tasks;
 data jsonb:='{}'; answer jsonb; next_id uuid; checked boolean:=coalesce(c->'checked'='true',false);
 today date:=(now() AT TIME ZONE desk_zone(t,b))::date; measurement text; n numeric;
BEGIN
 PERFORM clinic_lock(t);
 r:=desk_guard(t,b,u);
 IF k IN ('setViewer','disableViewer','linkStudy','unlinkStudy','viewStudy') THEN
  RETURN clinical_v2_study(t,b,u,c);
 END IF;
 PERFORM clinic_require(CASE
   WHEN k IN ('consent','withdraw','prescribe','authorise','substitute','stop','cancelDraft') THEN r='vet'
   WHEN k='dispense' THEN r IN ('vet','inventory')
   WHEN k IN ('observe','assess','handover','accept','outcome') THEN r IN ('vet','nurse')
   ELSE false END,'Access denied.','P4003','CLINICAL_FORBIDDEN');
 PERFORM set_config('app.actor_id',u::text,true);
 IF k IN ('consent','withdraw') THEN
  PERFORM 1 FROM module_records m JOIN clinical_consent_scope s ON s.tenant_id=t AND s.id=m.id AND s.branch=b
   WHERE m.tenant_id=t AND m.id=target AND s.status='authorized' FOR UPDATE OF m;
  PERFORM clinic_require(FOUND,'Check the consent response at this branch.','P4004','NOT_FOUND');
  PERFORM operation_require(checked,'Review the owner and the complete decision before proceeding.');
  RETURN register_command(t,u,'consents',target,jsonb_build_object(
    'action',k,'note',reason,'step',c->'step','version',rev));
 END IF;

 IF k IN ('prescribe','authorise','substitute','stop','cancelDraft','dispense') THEN
  IF k='prescribe' THEN
   PERFORM clinic_require(operation_patient(t,b,u,target),'Patient unavailable.','P4004','NOT_FOUND');
  ELSE
   SELECT * INTO rx FROM clinic_entries WHERE tenant_id=t AND branch=b AND kind='prescription' AND id=target FOR UPDATE;
   PERFORM clinic_require(FOUND,'Prescription unavailable.','P4004','NOT_FOUND');
   PERFORM clinic_require(rx.version=rev,'Refresh this prescription.','P4009','VERSION_CONFLICT');
   IF k='dispense' THEN
    PERFORM clinic_require(rx.state IN ('authorised','partial') AND (NOT rx.detail?'through' OR (rx.detail->>'through')::date>=today)
      AND EXISTS(SELECT FROM clinical_pickable(t,b) s WHERE s.product::text=rx.detail->>'product'
       AND s.id=(c->>'lot')::uuid AND s.units>=(c->>'quantity')::numeric),
       'Check prescription, batch, expiry and picked quantity.','P4009','DISPENSE_UNAVAILABLE');
    RETURN hospital_command(t,u,'dispense',jsonb_build_object('fields',jsonb_build_object(
      'ref',rx.id,'lot',c->>'lot','quantity',c->>'quantity','name',c->>'reference')));
   END IF;
   IF k='stop' THEN
    RETURN hospital_command(t,u,'prescription',jsonb_build_object('id',target,'version',rev,'move','stopped','reason',reason));
   END IF;
   PERFORM clinic_require(rx.provider=u,'Only the prescriber may approve or replace this order.','P4003','CLINICAL_FORBIDDEN');
   IF k='cancelDraft' THEN
    PERFORM operation_require(rx.state='draft','Only a draft can be cancelled.');
    RETURN hospital_command(t,u,'prescription',jsonb_build_object('id',target,'version',rev,'move','cancelled'));
   END IF;
  END IF;
  SELECT * INTO p FROM animals WHERE tenant_id=t AND id=coalesce(rx.patient,target) FOR UPDATE;
  PERFORM clinic_require(FOUND AND p.version=(c->>'patientVersion')::bigint,'Refresh patient weight and alerts.','P4009','VERSION_CONFLICT');
  IF k='authorise' THEN
   PERFORM clinic_require((rx.detail->>'weightKg')::numeric IS NOT DISTINCT FROM p.weight_kg,
    'Patient weight changed. Replace the draft after review.','P4009','WEIGHT_CHANGED');
   PERFORM operation_require(checked AND (NOT rx.detail?'through' OR (rx.detail->>'through')::date>=today),
    'Check patient alerts, weight, instructions and expiry.');
   RETURN hospital_command(t,u,'prescription',jsonb_build_object('id',target,'version',rev,'move','authorised','checked',true));
  END IF;

  PERFORM operation_require(length(btrim(c->>'body')) BETWEEN 1 AND 4000 AND length(btrim(c->>'route')) BETWEEN 1 AND 160
    AND length(btrim(c->>'frequency')) BETWEEN 1 AND 160 AND (c->>'through')::date>=today,
    'Enter instructions, route, frequency and a valid last dispensing date.');
  data:=jsonb_build_object('patient',p.id,'branch',b,'provider',u,'product',c->>'product','quantity',c->>'quantity',
   'body',c->>'body','route',c->>'route','frequency',c->>'frequency','through',c->>'through');
  IF k='substitute' THEN
   -- Never infer equivalent doses. Keep every prior fill and cancel just
   -- the unfilled balance. Failure of the new order rolls back both changes.
   PERFORM operation_require(checked AND length(reason) BETWEEN 2 AND 600 AND rx.state IN ('authorised','partial')
      AND (c->>'product')::uuid<>(rx.detail->>'product')::uuid,
      'Select a different product, document the change and confirm the replacement prescription.');
   PERFORM hospital_command(t,u,'prescription',jsonb_build_object('id',target,'version',rev,'move','stopped','reason',reason));
  END IF;
  answer:=hospital_command(t,u,'prescription',jsonb_strip_nulls(jsonb_build_object('fields',data,'visitId',rx.visit_id)));
  IF k='substitute' THEN
   next_id:=(answer->>'id')::uuid;
   answer:=hospital_command(t,u,'prescription',jsonb_build_object('id',next_id,'version',1,'move','authorised','checked',true));
   PERFORM operation_log(t,b,u,'rxReplacement',rx.id,next_id,jsonb_build_object('reason',reason,
      'oldProduct',rx.detail->>'product','newProduct',data->>'product','priorFills',coalesce(rx.detail->'filled','0')),rx.id::text);
  END IF;
  RETURN answer;
 END IF;

 -- The admission lock precedes task and handover locks, as in the ward API.
 SELECT a.* INTO stay FROM admissions a JOIN operation_stays s ON s.tenant_id=t AND s.id=a.id AND s.branch=b
   WHERE a.tenant_id=t AND a.id=target AND a.discharged_at IS NULL FOR UPDATE OF a;
 PERFORM clinic_require(FOUND AND stay.version=rev,'Refresh the admission at this branch.','P4009','VERSION_CONFLICT');
 SELECT name INTO staff FROM app_users WHERE tenant_id=t AND id=u;
 next_id:=stay.id;
 IF k='observe' THEN
  FOREACH measurement IN ARRAY ARRAY['weightKg','temperatureC','pulse','respirations'] LOOP
   IF NOT c?measurement THEN CONTINUE; END IF;
   n:=(c->>measurement)::numeric;
   PERFORM operation_require(abs(n)<1000000 AND (measurement='temperatureC' OR n>0)
     AND (measurement NOT IN ('pulse','respirations') OR n=trunc(n)),'Enter numeric readings and whole positive rates.');
   data:=data||jsonb_build_object(measurement,n);
  END LOOP;
  PERFORM operation_require(data<>'{}' AND length(reason)<=1000,'Enter at least one measurement and a short note.');
  INSERT INTO ward_observations(tenant_id,admission_id,actor,request_id,readings)
   VALUES(t,target,u,current_setting('app.request_id')::uuid,data||jsonb_build_object('note',reason)) RETURNING id INTO next_id;
 ELSIF k='assess' THEN
  PERFORM operation_require(c->>'condition' IN ('stable','monitoring','priority_review') AND length(reason) BETWEEN 1 AND 2000,
    'Record a condition and assessment note.');
  UPDATE admissions SET condition=c->>'condition',condition_assessed_at=now(),condition_assessed_by=staff
   WHERE tenant_id=t AND id=target;
  data:=jsonb_build_object('previous',stay.condition,'condition',c->>'condition','note',reason);
 ELSIF k='outcome' THEN
  SELECT * INTO task FROM care_tasks WHERE tenant_id=t AND admission_id=target AND id=(c->>'task')::uuid FOR UPDATE;
  PERFORM clinic_require(FOUND AND task.status='scheduled' AND task.version=(c->>'taskVersion')::bigint,
    'Refresh the task before recording an outcome.','P4009','VERSION_CONFLICT');
  PERFORM operation_require(task.kind<>'medication' AND c->>'status' IN ('completed','held','not_performed')
    AND (c->>'status'='completed' OR length(reason)>0) AND length(reason)<=2000
    AND (c->>'actual')::timestamptz BETWEEN stay.admitted_at AND clock_timestamp(),
    'Check the outcome, time and exception reason. Use medication administration for medicines.');
  UPDATE care_tasks SET status=c->>'status',performed_by=staff,actual_at=(c->>'actual')::timestamptz,
   recorded_at=clock_timestamp(),note=reason,version=version+1 WHERE tenant_id=t AND id=task.id;
  next_id:=task.id;
  data:=jsonb_build_object('status',c->>'status');
 ELSE
  SELECT * INTO hand FROM handovers WHERE tenant_id=t AND admission_id=target FOR UPDATE;
  PERFORM clinic_require(coalesce(hand.version,0)=(c->>'handoverVersion')::bigint,
    'Refresh the shift handover.','P4009','VERSION_CONFLICT');
  IF k='handover' THEN
   SELECT * INTO destination FROM app_users WHERE tenant_id=t AND active AND id=(c->>'recipient')::uuid AND id<>u
     AND role IN ('vet','nurse') AND (desk_branch IS NULL OR desk_branch=b);
   PERFORM operation_require(FOUND AND length(reason) BETWEEN 1 AND 4000,'Select another clinician at this branch and enter a note.');
   INSERT INTO handovers(tenant_id,admission_id,from_staff,to_staff,to_staff_id,note)
    VALUES(t,target,staff,destination.name,destination.id,reason)
    ON CONFLICT(tenant_id,admission_id) DO UPDATE SET from_staff=excluded.from_staff,to_staff=excluded.to_staff,
     to_staff_id=excluded.to_staff_id,note=excluded.note,accepted_at=NULL,accepted_by=NULL,version=handovers.version+1;
   data:=jsonb_build_object('recipient',destination.id,'previous',to_jsonb(hand)-'tenant_id','note',reason);
  ELSE
   PERFORM clinic_require(hand.to_staff_id=u AND hand.accepted_at IS NULL,'Only the assigned clinician can accept.','P4003','HANDOVER_FORBIDDEN');
   UPDATE handovers SET accepted_by=staff,accepted_at=now(),version=version+1 WHERE tenant_id=t AND admission_id=target;
  END IF;
 END IF;
 UPDATE admissions SET version=version+1 WHERE tenant_id=t AND id=target;
 PERFORM operation_log(t,b,u,'ward.'||k,target,next_id,data);
 RETURN jsonb_build_object('id',next_id,'action',k);
END $$;
