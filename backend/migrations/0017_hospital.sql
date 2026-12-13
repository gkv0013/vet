-- Retain existing clinical records. Links are explicit, never inferred by date.
ALTER TABLE admissions ADD COLUMN visit_id uuid,
 ADD FOREIGN KEY(tenant_id,visit_id) REFERENCES module_records(tenant_id,id);
CREATE UNIQUE INDEX one_visit_stay ON admissions(tenant_id,visit_id) WHERE visit_id IS NOT NULL;

CREATE TABLE ward_observations (
 id uuid PRIMARY KEY DEFAULT gen_random_uuid(), tenant_id uuid NOT NULL,
 admission_id uuid NOT NULL, actor uuid NOT NULL, recorded_at timestamptz NOT NULL DEFAULT now(),
 request_id uuid NOT NULL, readings jsonb NOT NULL,
 FOREIGN KEY(tenant_id,admission_id) REFERENCES admissions(tenant_id,id),
 FOREIGN KEY(tenant_id,actor) REFERENCES app_users(tenant_id,id)
);
CREATE INDEX ward_trend ON ward_observations(tenant_id,admission_id,recorded_at DESC,id);
CREATE TRIGGER fixed_observation BEFORE UPDATE OR DELETE OR TRUNCATE ON ward_observations
 FOR EACH STATEMENT EXECUTE FUNCTION reject_audit_mutation();

CREATE TABLE booking_access (
 tenant_id uuid NOT NULL, patient uuid NOT NULL, owner_id uuid NOT NULL,
 issuer uuid NOT NULL, token_hash text NOT NULL, visit_id uuid, visit_version bigint,
 branch uuid NOT NULL, expires timestamptz NOT NULL DEFAULT now()+interval '24 hours',
 PRIMARY KEY(tenant_id,patient), UNIQUE(tenant_id,token_hash),
 FOREIGN KEY(tenant_id,patient) REFERENCES animals(tenant_id,id),
 FOREIGN KEY(tenant_id,owner_id) REFERENCES owners(tenant_id,id),
 FOREIGN KEY(tenant_id,issuer) REFERENCES app_users(tenant_id,id),
 FOREIGN KEY(tenant_id,visit_id) REFERENCES module_records(tenant_id,id)
);
DO $$
DECLARE tab text;
BEGIN
 FOREACH tab IN ARRAY ARRAY['ward_observations','booking_access'] LOOP
   EXECUTE format('ALTER TABLE %I ENABLE ROW LEVEL SECURITY',tab);
   EXECUTE format('ALTER TABLE %I FORCE ROW LEVEL SECURITY',tab);
   EXECUTE format('CREATE POLICY clinic_scope ON %I USING (tenant_id=NULLIF(current_setting(''app.tenant_id'',true),'''')::uuid) WITH CHECK (tenant_id=NULLIF(current_setting(''app.tenant_id'',true),'''')::uuid)',tab);
 END LOOP;
END $$;

ALTER TABLE clinic_history ADD COLUMN clinical_note jsonb, ADD COLUMN event_name text,
 ADD COLUMN explanation text, ADD COLUMN request_id uuid;

CREATE OR REPLACE FUNCTION clinic_capture() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
 INSERT INTO clinic_history(tenant_id,entry_id,before_state,after_state,actor,version,clinical_note,event_name,explanation,request_id)
 VALUES(NEW.tenant_id,NEW.id,OLD.state,NEW.state,COALESCE(NULLIF(current_setting('app.actor_id',true),'')::uuid,NEW.actor),NEW.version,
   CASE WHEN NEW.kind='encounter' THEN NEW.detail END,
   NULLIF(current_setting('app.hospital_event',true),''),
   NULLIF(current_setting('app.hospital_reason',true),''),
   NULLIF(current_setting('app.request_id',true),'')::uuid);
 RETURN NEW;
END $$;

-- Enrich the same workstation forms used by stand-alone and linked visits.
ALTER FUNCTION clinic_form() RENAME TO clinic_form_v16;
CREATE FUNCTION clinic_form() RETURNS jsonb LANGUAGE sql IMMUTABLE AS $$
 SELECT jsonb_object_agg(k,jsonb_set(f,'{fields}',CASE k
 WHEN 'encounter' THEN jsonb_set(f->'fields','{5,label}','"Subjective · history and concerns"') || '[
   {"key":"objective","label":"Objective · examination","type":"memo","required":false},
   {"key":"assessment","label":"Assessment · diagnoses","type":"memo","required":false},
   {"key":"plan","label":"Plan · treatment and follow-up","type":"memo","required":false}]'::jsonb
 WHEN 'prescription' THEN (f->'fields') || '[
   {"key":"route","label":"Route","type":"text","required":false},
   {"key":"frequency","label":"Frequency","type":"text","required":false},
   {"key":"through","label":"Last dispensing date","type":"date","required":false}]'::jsonb
 WHEN 'result' THEN (f->'fields') || '[
   {"key":"flag","label":"Review priority","type":"Routine/Urgent/Critical","required":false},
   {"key":"externalId","label":"External report ID","type":"text","required":false}]'::jsonb
 ELSE f->'fields' END))
 FROM jsonb_each(clinic_form_v16()) AS specs(k,f)
$$;

CREATE FUNCTION hospital_check() RETURNS trigger LANGUAGE plpgsql AS $$
DECLARE a animals; rx clinic_entries;
BEGIN
 IF NEW.kind='prescription' AND (TG_OP='INSERT' OR (OLD.state='draft' AND NEW.state='authorised')) THEN
   SELECT * INTO STRICT a FROM animals WHERE tenant_id=NEW.tenant_id AND id=NEW.patient;
   IF NEW.detail?'through' THEN
     PERFORM clinic_require((NEW.detail->>'through')::date >= (SELECT (now() AT TIME ZONE time_zone)::date FROM tenants WHERE id=NEW.tenant_id),
       'Check the last dispensing date.','P4009','PRESCRIPTION_EXPIRED','fields.through');
   END IF;
   IF TG_OP='INSERT' THEN
     NEW.detail:=NEW.detail||jsonb_build_object('patientAlerts',a.alerts,'weightKg',a.weight_kg);
   ELSE
     PERFORM clinic_require(coalesce(NEW.detail->'patientAlerts','[]')=a.alerts,
       'Patient alerts changed. Replace this draft.','P4009','ALERTS_CHANGED','id');
     PERFORM clinic_require(a.alerts='[]' OR current_setting('app.alerts_checked',true)='yes',
       'Review the patient alerts before authorising.','P4000','ALERT_REVIEW_REQUIRED','checked');
     PERFORM clinic_require(NOT EXISTS(SELECT FROM clinic_entries p WHERE p.tenant_id=NEW.tenant_id
       AND p.patient=NEW.patient AND p.kind='prescription' AND p.id<>NEW.id AND p.state IN ('authorised','partial')
       AND p.detail->>'product'=NEW.detail->>'product'),
       'An open prescription already exists for this item. Review its balance first.','P4009','DUPLICATE_PRESCRIPTION','id');
     NEW.detail:=NEW.detail||jsonb_build_object('alertsReviewed',true);
   END IF;
 ELSIF NEW.kind='dispense' AND TG_OP='INSERT' THEN
   SELECT * INTO STRICT rx FROM clinic_entries WHERE tenant_id=NEW.tenant_id AND id=NEW.ref;
   PERFORM clinic_require(NOT rx.detail?'through' OR (rx.detail->>'through')::date >=
     (SELECT (now() AT TIME ZONE time_zone)::date FROM tenants WHERE id=NEW.tenant_id),
     'The prescription has expired.','P4009','PRESCRIPTION_EXPIRED','fields.ref');
   PERFORM clinic_require((SELECT alerts FROM animals WHERE tenant_id=NEW.tenant_id AND id=NEW.patient)=coalesce(rx.detail->'patientAlerts','[]'),
     'Patient alerts changed. Obtain a new review.','P4009','ALERTS_CHANGED','fields.ref');
 ELSIF NEW.kind='queue' AND NEW.state='completed' AND NEW.visit_id IS NOT NULL THEN
   PERFORM clinic_require(NOT EXISTS(SELECT FROM clinic_entries WHERE tenant_id=NEW.tenant_id AND
     visit_id=NEW.visit_id AND kind='encounter' AND state='draft'),
     'Sign or cancel the draft consultation first.','P4009','UNSIGNED_ENCOUNTER','move');
 ELSIF NEW.kind='encounter' AND TG_OP='UPDATE' AND OLD.state='signed' THEN
   PERFORM clinic_require(NEW.state='signed' AND NEW.detail=OLD.detail AND NEW.label=OLD.label
     AND NEW.patient=OLD.patient AND NEW.provider=OLD.provider AND NEW.visit_id IS NOT DISTINCT FROM OLD.visit_id,
     'Use a signed addendum.','P4009','SIGNED_RECORD_LOCKED','move');
 END IF;
 RETURN NEW;
END $$;
CREATE TRIGGER clinical_guards BEFORE INSERT OR UPDATE ON clinic_entries FOR EACH ROW EXECUTE FUNCTION hospital_check();

-- Version-checked commands preserve the original report or signed note.
CREATE FUNCTION hospital_command(t uuid,who uuid,k text,cmd jsonb) RETURNS jsonb LANGUAGE plpgsql AS $$
DECLARE
 dest text:=cmd->>'move'; e clinic_entries; role_name text;
 reason text:=nullif(btrim(cmd->>'reason'),''); patch jsonb:=cmd->'note'; saved jsonb;
BEGIN
 PERFORM clinic_lock(t);
 PERFORM set_config('app.alerts_checked',CASE WHEN cmd->'checked'='true' THEN 'yes' ELSE 'no' END,true);
 IF dest IS NULL OR dest NOT IN ('revise','addendum','recollect','communicated','stopped') THEN
   RETURN clinic_save(t,who,k,cmd-'checked');
 END IF;
 SELECT role INTO role_name FROM app_users WHERE tenant_id=t AND id=who AND active;
 PERFORM clinic_require(role_name IS NOT NULL AND CASE
   WHEN k='encounter' AND dest='revise' THEN role_name IN ('vet','nurse')
   WHEN k='encounter' AND dest='addendum' THEN role_name='vet'
   WHEN k='lab' AND dest='recollect' THEN role_name IN ('vet','nurse')
   WHEN k='result' AND dest='communicated' THEN role_name IN ('vet','nurse')
   WHEN k='prescription' AND dest='stopped' THEN role_name='vet'
   ELSE false END,'Access denied.','P4003','ACTION_FORBIDDEN','move');
 SELECT * INTO e FROM clinic_entries WHERE tenant_id=t AND kind=k AND id=(cmd->>'id')::uuid FOR UPDATE;
 PERFORM clinic_require(FOUND,'Record unavailable.','P4004','NOT_FOUND','id');
 PERFORM clinic_require(e.version=(cmd->>'version')::bigint,'Refresh this record.','P4009','VERSION_CONFLICT','version');
 PERFORM clinic_require(CASE dest WHEN 'revise' THEN e.state='draft' WHEN 'addendum' THEN e.state='signed'
   WHEN 'recollect' THEN e.state IN ('collected','processing') WHEN 'communicated' THEN e.state='signed'
   WHEN 'stopped' THEN e.state IN ('authorised','partial') END,
   'The record has changed.','P4009','ACTION_UNAVAILABLE','move');
 PERFORM clinic_require(length(reason) BETWEEN 1 AND 1000 AND jsonb_typeof(cmd->'reason')='string',
   'Enter a reason or communication record.','P4000','REASON_REQUIRED','reason');
 IF dest='revise' THEN
   PERFORM clinic_require(jsonb_typeof(patch)='object' AND patch-ARRAY['body','objective','assessment','plan']='{}'
    AND length(btrim(patch->>'body'))>0 AND NOT EXISTS(
     SELECT FROM jsonb_each(patch) WHERE jsonb_typeof(value)<>'string' OR length(value#>>'{}')>8000),
    'Check the SOAP note.','P4000','INVALID_NOTE','note');
   e.detail:=e.detail||patch;
 ELSE
   PERFORM clinic_require(NOT cmd?'note','Unexpected note.','P4000','UNKNOWN_FIELD','note');
 END IF;
 PERFORM set_config('app.actor_id',who::text,true);
 PERFORM set_config('app.hospital_event',dest,true);
 PERFORM set_config('app.hospital_reason',reason,true);
 UPDATE clinic_entries SET state=CASE dest WHEN 'recollect' THEN 'ordered'
    WHEN 'communicated' THEN 'communicated' WHEN 'stopped' THEN 'stopped' ELSE state END, detail=e.detail
 WHERE tenant_id=t AND id=e.id RETURNING jsonb_build_object('id',id,'state',state,'label',label) INTO saved;
 PERFORM set_config('app.hospital_event','',true),set_config('app.hospital_reason','',true);
 RETURN saved;
END $$;

-- A booking code belongs to the patient and current owner, and can only book
-- once or manage one specified version of an appointment. Never log the code.
ALTER TABLE booking_access ADD COLUMN used_hash text, ADD COLUMN receipt jsonb;

CREATE FUNCTION expire_booking_access() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
 DELETE FROM booking_access WHERE tenant_id=NEW.tenant_id AND patient=NEW.id;
 RETURN NEW;
END $$;
CREATE TRIGGER owner_changed AFTER UPDATE OF owner_id ON animals FOR EACH ROW
 WHEN (OLD.owner_id IS DISTINCT FROM NEW.owner_id) EXECUTE FUNCTION expire_booking_access();

CREATE FUNCTION appointment_reminder(t uuid,who uuid,v module_records,contact text,channel text)
RETURNS void LANGUAGE plpgsql AS $$
DECLARE due timestamptz:=(v.data->>'starts_at')::timestamptz; zone text;
BEGIN
 SELECT time_zone INTO zone FROM tenants WHERE id=t;
 PERFORM clinic_require(channel IN ('Email','SMS','WhatsApp','Phone') AND length(btrim(contact)) BETWEEN 1 AND 180,
   'Select a channel and enter the consent reference.','P4000','CONTACT_CONSENT_REQUIRED','consent');
 PERFORM clinic_require(v.status IN ('confirmed','requested') AND due>now(),
   'Choose a future booking.','P4009','BOOKING_CHANGED','visitId');
 PERFORM set_config('app.actor_id',who::text,true);
 UPDATE clinic_entries SET state='cancelled' WHERE tenant_id=t AND kind='message'
   AND detail->>'appointment'=v.id::text AND state IN ('queued','failed');
 INSERT INTO clinic_entries(tenant_id,kind,state,label,branch,patient,starts,currency,detail,actor)
 VALUES(t,'message','queued','Appointment reminder',(v.data->>'branch_id')::uuid,(v.data->>'patient_id')::uuid,
   greatest(now(),due-interval '24 hours'),clinic_currency(t,(v.data->>'branch_id')::uuid),
   jsonb_build_object('appointment',v.id,'name','Appointment reminder','method',channel,'authority',contact,
     'start',greatest(now(),due-interval '24 hours'),'body','Appointment on '||to_char(due AT TIME ZONE zone,'DD Mon YYYY HH24:MI')||' ('||zone||'). Contact the clinic to change it.'),who);
END $$;
CREATE UNIQUE INDEX one_visit_reminder ON clinic_entries(tenant_id,(detail->>'appointment'))
 WHERE kind='message' AND detail?'appointment' AND state IN ('queued','failed');

CREATE FUNCTION sync_booking() RETURNS trigger LANGUAGE plpgsql AS $$
DECLARE m clinic_entries;
BEGIN
 IF NEW.status IN ('cancelled','no_show') THEN
   PERFORM clinic_require(NOT EXISTS(SELECT FROM admissions WHERE tenant_id=NEW.tenant_id AND visit_id=NEW.id),
     'An admission is linked to this booking.','P4009','VISIT_HAS_STAY','status');
 END IF;
 SELECT * INTO m FROM clinic_entries WHERE tenant_id=NEW.tenant_id AND kind='message'
  AND detail->>'appointment'=NEW.id::text AND state IN ('queued','failed');
 IF FOUND THEN
   IF NEW.status IN ('requested','confirmed') AND NEW.data->>'patient_id'=m.patient::text
     AND (NEW.data->>'starts_at')::timestamptz>now() THEN
     IF OLD.data->>'starts_at' IS DISTINCT FROM NEW.data->>'starts_at' OR OLD.data->>'branch_id' IS DISTINCT FROM NEW.data->>'branch_id' THEN
       PERFORM appointment_reminder(NEW.tenant_id,m.actor,NEW,m.detail->>'authority',m.detail->>'method');
     END IF;
   ELSE
     UPDATE clinic_entries SET state='cancelled' WHERE tenant_id=NEW.tenant_id AND id=m.id;
   END IF;
 END IF;
 RETURN NEW;
END $$;
CREATE TRIGGER booking_change AFTER UPDATE ON module_records FOR EACH ROW
 WHEN (NEW.module_id='appointments') EXECUTE FUNCTION sync_booking();

CREATE FUNCTION manage_booking(t uuid,who uuid,pet uuid,cmd jsonb,digest text)
RETURNS jsonb LANGUAGE plpgsql AS $$
DECLARE owner_ref uuid; v module_records; site uuid:=t; expiry timestamptz;
BEGIN
 PERFORM clinic_lock(t);
 SELECT owner_id INTO owner_ref FROM animals WHERE tenant_id=t AND id=pet;
 PERFORM clinic_require(FOUND,'Patient not found.','P4004','NOT_FOUND','patient');
 IF cmd->>'action'='revoke' THEN
   DELETE FROM booking_access WHERE tenant_id=t AND patient=pet;
   RETURN '{"state":"revoked"}';
 END IF;
 IF cmd?'visitId' THEN
   SELECT * INTO v FROM module_records WHERE tenant_id=t AND module_id='appointments' AND id=(cmd->>'visitId')::uuid
     AND data->>'patient_id'=pet::text AND version=(cmd->>'version')::bigint AND status IN ('requested','confirmed')
     AND (data->>'starts_at')::timestamptz>now();
   PERFORM clinic_require(FOUND,'Refresh the booking.','P4009','BOOKING_CHANGED','visitId');
   site:=(v.data->>'branch_id')::uuid;
 ELSIF cmd?'branch' THEN
   site:=(cmd->>'branch')::uuid;
   PERFORM clinic_require(clinic_currency(t,site) IS NOT NULL,'Choose a clinic branch.','P4000','INVALID_BRANCH','branch');
 END IF;
 IF cmd->>'action'='remind' THEN
   PERFORM appointment_reminder(t,who,v,cmd->>'consent',cmd->>'channel');
   RETURN '{"state":"queued"}';
 END IF;
 INSERT INTO booking_access(tenant_id,patient,owner_id,issuer,token_hash,visit_id,visit_version,branch)
 VALUES(t,pet,owner_ref,who,digest,v.id,v.version,site)
 ON CONFLICT (tenant_id,patient) DO UPDATE SET token_hash=excluded.token_hash,
   owner_id=excluded.owner_id,issuer=excluded.issuer,visit_id=excluded.visit_id,visit_version=excluded.visit_version,
   expires=excluded.expires,branch=excluded.branch,used_hash=NULL,receipt=NULL RETURNING expires INTO expiry;
 RETURN jsonb_build_object('state','issued','expires',expiry);
END $$;

CREATE FUNCTION owner_booking(t uuid,digest text,cmd jsonb,trace uuid,fingerprint text)
RETURNS jsonb LANGUAGE plpgsql AS $$
DECLARE g booking_access; v module_records; picked jsonb; opts jsonb; pet_name text; site text;
 zone text; day_of date; first_day date; op text:=cmd->>'action'; response jsonb; booking uuid;
BEGIN
 IF op<>'slots' THEN PERFORM clinic_lock(t); END IF;
 SELECT b.* INTO g FROM booking_access b JOIN animals p ON p.tenant_id=t AND p.id=b.patient AND p.owner_id=b.owner_id
   JOIN app_users s ON s.tenant_id=t AND s.id=b.issuer AND s.active AND s.role IN ('admin','reception','vet','nurse')
   WHERE b.tenant_id=t AND b.token_hash=digest AND b.expires>now();
 PERFORM clinic_require(FOUND,'Access unavailable.','P4004','NOT_FOUND');
 IF g.used_hash IS NOT NULL THEN
   PERFORM clinic_require(g.used_hash=fingerprint,'Access unavailable.','P4004','NOT_FOUND');
   RETURN g.receipt;
 END IF;
 IF g.visit_id IS NOT NULL THEN
   SELECT * INTO v FROM module_records WHERE tenant_id=t AND id=g.visit_id AND version=g.visit_version AND module_id='appointments'
     AND status IN ('requested','confirmed') AND data->>'patient_id'=g.patient::text AND (data->>'starts_at')::timestamptz>now();
   PERFORM clinic_require(FOUND,'This booking changed. Request a new code.','P4009','BOOKING_CHANGED','code');
 END IF;
 SELECT time_zone,name INTO zone,site FROM tenants WHERE id=t;
 IF g.branch<>t THEN SELECT label INTO site FROM clinic_entries WHERE tenant_id=t AND id=g.branch AND kind='branch'; END IF;
 first_day:=(now() AT TIME ZONE zone)::date;
 IF op<>'cancel' THEN
   day_of:=coalesce((cmd->>'day')::date,first_day);
   PERFORM clinic_require(day_of BETWEEN first_day AND first_day+60,'Choose a day in the next 60 days.','P4000','INVALID_DAY','day');
   SELECT coalesce(jsonb_agg(jsonb_build_object('doctor',u.name,'starts',s.slot,'minutes',s.minutes,
       'shift',s.id,'resource',s.resource,'provider',u.id) ORDER BY s.slot,u.name,s.id),'[]') INTO opts
   FROM (SELECT e.id,e.provider,z.slot,(e.detail->>'minutes')::int minutes,e.detail->>'resource' resource
     FROM clinic_entries e CROSS JOIN LATERAL (SELECT (e.detail->>'minutes')::int*interval '1 minute' AS step) unit
     CROSS JOIN LATERAL generate_series(e.starts,e.ends-unit.step,unit.step) z(slot)
     WHERE e.tenant_id=t AND e.branch=g.branch AND e.kind='shift' AND e.state='published'
       AND e.starts<((day_of+1)::timestamp AT TIME ZONE zone) AND e.ends>(day_of::timestamp AT TIME ZONE zone)
       AND (z.slot AT TIME ZONE zone)::date=day_of AND z.slot>now()
       AND (g.visit_id IS NULL OR (
         (e.detail->>'minutes')::numeric=(v.data->>'duration_minutes')::numeric
         AND (z.slot<>(v.data->>'starts_at')::timestamptz OR e.provider<>(v.data->>'clinician_id')::uuid)))
       AND clinic_free(t,g.branch,e.provider,g.patient,z.slot,z.slot+unit.step,e.detail->>'resource',g.visit_id)) s
     JOIN app_users u ON u.tenant_id=t AND u.id=s.provider AND u.active AND u.role='vet';
   IF op='slots' THEN
     SELECT name INTO pet_name FROM animals WHERE tenant_id=t AND id=g.patient;
     RETURN jsonb_build_object('site',site,'patient',pet_name,'zone',zone,'day',day_of,'first',first_day,'last',first_day+60,
       'current',v.data->>'starts_at','slots',(SELECT coalesce(jsonb_agg(item-'resource'-'provider' ORDER BY pos),'[]')
          FROM jsonb_array_elements(opts) WITH ORDINALITY x(item,pos)));
   END IF;
   SELECT x INTO picked FROM jsonb_array_elements(opts) x WHERE x->>'shift'=cmd->>'shift' AND x->>'starts'=cmd->>'starts';
   PERFORM clinic_require(picked IS NOT NULL,'Choose an available time.','P4009','APPT_SLOT_UNAVAILABLE','starts');
 END IF;
 booking:=coalesce(v.id,gen_random_uuid());
 IF op='cancel' THEN
   PERFORM clinic_require(v.id IS NOT NULL,'No active booking.','P4009','BOOKING_CHANGED','code');
   UPDATE module_records SET status='cancelled',version=version+1,updated_at=now() WHERE tenant_id=t AND id=v.id;
   response:='{"state":"cancelled"}';
 ELSE
   v.data:=(coalesce(v.data,'{}')-'resource_ids')||jsonb_strip_nulls(jsonb_build_object('branch_id',g.branch,
    'patient_id',g.patient,'starts_at',picked->>'starts','duration_minutes',picked->'minutes','clinician_id',picked->>'provider',
    'service',coalesce(v.data->>'service','Consultation'),'resource_ids',picked->>'resource','booking_channel','Owner portal'));
   IF v.id IS NULL THEN
     INSERT INTO module_records(id,tenant_id,module_id,title,status,data) VALUES(booking,t,'appointments','Consultation','confirmed',v.data);
   ELSE
     UPDATE module_records SET data=v.data,status='confirmed',version=version+1,updated_at=now() WHERE tenant_id=t AND id=v.id;
   END IF;
   response:=jsonb_build_object('state','confirmed','starts',picked->>'starts','doctor',picked->>'doctor','zone',zone);
 END IF;
 UPDATE booking_access SET used_hash=fingerprint,receipt=response WHERE tenant_id=t AND patient=g.patient;
 INSERT INTO audit_events(tenant_id,actor,action,entity_type,entity_id,summary,request_id)
 VALUES(t,'Owner booking code','booking.'||op,'appointments',booking::text,'Owner action via verified booking code',trace);
 INSERT INTO outbox(tenant_id,event_type,payload) VALUES(t,'booking.'||op,jsonb_build_object('entityType','appointments','entityId',booking));
 PERFORM pg_notify('vet_changes',t::text);
 RETURN response;
END $$;

-- Keep visit diagnostics visible in continuing care after discharge.
CREATE FUNCTION visit_follow_up(t uuid, stay uuid) RETURNS uuid LANGUAGE sql STABLE AS $$
 SELECT a.visit_id FROM admissions a WHERE a.tenant_id=t AND a.id=stay AND a.visit_id IS NOT NULL
 AND EXISTS (SELECT FROM clinic_entries e WHERE e.tenant_id=t AND e.visit_id=a.visit_id AND
 ((e.kind IN ('lab','imaging') AND e.state NOT IN ('reported','cancelled'))
 OR (e.kind='result' AND e.state IN ('review','signed'))))
$$;

CREATE OR REPLACE FUNCTION stay_page(clinic uuid, departed boolean, start_row bigint, page_size bigint)
RETURNS SETOF jsonb LANGUAGE sql STABLE AS $$
 WITH outstanding AS NOT MATERIALIZED (
   SELECT d.* FROM admission_documents d
   WHERE d.tenant_id=clinic AND d.discharged_at IS NOT NULL
     AND (EXISTS (SELECT FROM lab_results r WHERE r.tenant_id=d.tenant_id
              AND r.admission_id=d.id AND r.status<>'communicated')
       OR EXISTS (SELECT FROM care_tasks t WHERE t.tenant_id=d.tenant_id
              AND t.admission_id=d.id AND t.status='scheduled')
       OR visit_follow_up(clinic,d.id) IS NOT NULL)
 ), later AS MATERIALIZED (
   SELECT id,tenant_id,discharged_at FROM outstanding
   WHERE departed AND start_row>0
   ORDER BY discharged_at DESC,id LIMIT page_size OFFSET start_row
 ), active AS MATERIALIZED (
   SELECT id,tenant_id,ward,bed,admitted_at FROM admissions
   WHERE NOT departed AND tenant_id=clinic AND discharged_at IS NULL
   ORDER BY ward,bed,admitted_at,id LIMIT page_size OFFSET start_row
 )
 (SELECT document || jsonb_strip_nulls(jsonb_build_object('pendingVisit',visit_follow_up(clinic,id))) FROM outstanding WHERE departed AND start_row=0
  ORDER BY discharged_at DESC,id LIMIT page_size)
 UNION ALL
 (SELECT d.document || jsonb_strip_nulls(jsonb_build_object('pendingVisit',visit_follow_up(clinic,d.id))) FROM later p JOIN admission_documents d USING (tenant_id,id)
  WHERE departed AND start_row>0 ORDER BY p.discharged_at DESC,p.id)
 UNION ALL
 (SELECT d.document FROM active p JOIN admission_documents d USING (tenant_id,id)
  WHERE NOT departed ORDER BY p.ward,p.bed,p.admitted_at,p.id)
$$;
