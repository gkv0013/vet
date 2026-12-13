ALTER TABLE audit_events ADD COLUMN actor_id uuid, ADD COLUMN request_id uuid;
CREATE INDEX audit_entity_page ON audit_events(tenant_id,entity_id,id DESC);
CREATE INDEX module_record_page ON module_records(tenant_id,module_id,updated_at DESC,id);
DROP INDEX module_records_scope;
CREATE INDEX stay_census_page ON admissions(tenant_id,ward,bed,admitted_at,id) WHERE discharged_at IS NULL;
CREATE INDEX stay_review_page ON admissions(tenant_id,discharged_at DESC,id) WHERE discharged_at IS NOT NULL;
CREATE INDEX tasks_pending_stay ON care_tasks(tenant_id,admission_id) WHERE status='scheduled';
CREATE INDEX results_pending_stay ON lab_results(tenant_id,admission_id) WHERE status<>'communicated';
CREATE INDEX outbox_pending_time ON outbox(tenant_id,created_at) WHERE processed_at IS NULL;

-- Page the lightweight IDs before constructing nested patient documents.
CREATE FUNCTION stay_page(clinic uuid, departed boolean, start_row bigint, page_size bigint)
RETURNS SETOF jsonb LANGUAGE sql STABLE AS $$
 WITH selected AS MATERIALIZED (
   SELECT id,tenant_id,discharged_at,ward,bed,admitted_at FROM admissions a
   WHERE a.tenant_id=clinic AND
     CASE WHEN departed THEN a.discharged_at IS NOT NULL AND (
       EXISTS(SELECT FROM lab_results r WHERE r.tenant_id=a.tenant_id AND r.admission_id=a.id AND r.status<>'communicated')
       OR EXISTS(SELECT FROM care_tasks t WHERE t.tenant_id=a.tenant_id AND t.admission_id=a.id AND t.status='scheduled'))
     ELSE a.discharged_at IS NULL END
   ORDER BY discharged_at DESC, CASE WHEN NOT departed THEN ward END,
     CASE WHEN NOT departed THEN bed END, CASE WHEN NOT departed THEN admitted_at END,id
   LIMIT page_size OFFSET start_row
 )
 SELECT d.document FROM selected p JOIN admission_documents d USING (tenant_id,id)
 ORDER BY p.discharged_at DESC, CASE WHEN NOT departed THEN p.ward END,
   CASE WHEN NOT departed THEN p.bed END, CASE WHEN NOT departed THEN p.admitted_at END,p.id
$$;

CREATE TABLE clinical_revisions (
 tenant_id uuid NOT NULL, record_id uuid NOT NULL, version bigint NOT NULL,
 recorded_at timestamptz NOT NULL, actor_id uuid, actor_name text, request_id uuid,
 reason text NOT NULL, title text NOT NULL, status text NOT NULL, data jsonb NOT NULL,
 PRIMARY KEY(tenant_id,record_id,version),
 FOREIGN KEY(tenant_id,record_id) REFERENCES module_records(tenant_id,id),
 FOREIGN KEY(tenant_id,actor_id) REFERENCES app_users(tenant_id,id)
);
ALTER TABLE clinical_revisions ENABLE ROW LEVEL SECURITY;
ALTER TABLE clinical_revisions FORCE ROW LEVEL SECURITY;
CREATE POLICY clinical_revision_tenant ON clinical_revisions
 USING (tenant_id=NULLIF(current_setting('app.tenant_id',true),'')::uuid)
 WITH CHECK (tenant_id=NULLIF(current_setting('app.tenant_id',true),'')::uuid);
CREATE TRIGGER preserve_revisions BEFORE UPDATE OR DELETE OR TRUNCATE ON clinical_revisions
 FOR EACH STATEMENT EXECUTE FUNCTION reject_audit_mutation();

CREATE FUNCTION attested(kind text, state text) RETURNS boolean IMMUTABLE LANGUAGE sql AS $$
 SELECT (kind='consultations' AND state IN ('signed','amended'))
 OR (kind='prescriptions' AND state='authorized')
 OR (kind='travel_certificates' AND state IN ('signed','issued'))
$$;
-- Preserve existing signatures without guessing who originally signed them.
DO $$
DECLARE clinic uuid;
BEGIN
 FOR clinic IN SELECT id FROM tenants LOOP
  PERFORM set_config('app.tenant_id',clinic::text,true);
  INSERT INTO clinical_revisions(tenant_id,record_id,version,recorded_at,reason,title,status,data)
   SELECT tenant_id,id,version,updated_at,'Signed before revision tracking',title,status,data
   FROM module_records WHERE tenant_id=clinic AND attested(module_id,status);
 END LOOP;
END $$;

CREATE FUNCTION save_attestation() RETURNS trigger LANGUAGE plpgsql AS $$
DECLARE
 locked boolean;
 clinician uuid := nullif(current_setting('app.actor_id',true),'')::uuid;
 trace_id uuid := nullif(current_setting('app.request_id',true),'')::uuid;
 why text := btrim(coalesce(current_setting('app.reason',true),''));
 signer text;
BEGIN
 SELECT EXISTS (SELECT FROM clinical_revisions WHERE tenant_id=NEW.tenant_id AND record_id=NEW.id) INTO locked;
 IF NOT locked AND NOT attested(NEW.module_id,NEW.status) THEN RETURN NEW; END IF;
 SELECT name INTO signer FROM app_users WHERE tenant_id=NEW.tenant_id AND id=clinician AND active AND role='vet';
 IF signer IS NULL OR trace_id IS NULL THEN
   RAISE EXCEPTION 'Clinical signature required' USING ERRCODE='P4003';
 END IF;
 IF locked THEN
   IF NEW.version <> OLD.version+1 OR (NEW.data->'patient_id') IS DISTINCT FROM (OLD.data->'patient_id') OR
      NOT (CASE NEW.module_id
       WHEN 'consultations' THEN NEW.status IN ('amended','closed')
       WHEN 'prescriptions' THEN NEW.status IN ('authorized','partially_fulfilled','fulfilled','expired','cancelled')
       WHEN 'travel_certificates' THEN NEW.status IN ('signed','endorsement_pending','issued','revalidation_required','cancelled')
       ELSE false END) THEN
     RAISE EXCEPTION 'Keep the patient and choose an allowed signed record state.' USING ERRCODE='P4009',
       DETAIL='{"rule":"SIGNED_RECORD_LOCKED","field":"status"}';
   END IF;
   IF char_length(why) NOT BETWEEN 1 AND 500 THEN
     RAISE EXCEPTION 'Explain why the signed record is changing.' USING ERRCODE='P4000',
       DETAIL='{"rule":"AMENDMENT_REASON_REQUIRED","field":"amendmentReason"}';
   END IF;
 ELSE
   why := 'Initial clinical signature';
 END IF;
 INSERT INTO clinical_revisions VALUES (NEW.tenant_id,NEW.id,NEW.version,NEW.updated_at,clinician,signer,
   trace_id,why,NEW.title,NEW.status,NEW.data);
 RETURN NEW;
END $$;
CREATE TRIGGER capture_attestation AFTER INSERT OR UPDATE ON module_records
 FOR EACH ROW WHEN (NEW.module_id IN ('consultations','prescriptions','travel_certificates'))
 EXECUTE FUNCTION save_attestation();
CREATE FUNCTION keep_record_identity() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
 IF (NEW.tenant_id,NEW.id,NEW.module_id) IS DISTINCT FROM (OLD.tenant_id,OLD.id,OLD.module_id) THEN
   RAISE EXCEPTION 'Record identity cannot change' USING ERRCODE='P4009';
 END IF;
 RETURN NEW;
END $$;
CREATE TRIGGER protect_record_identity BEFORE UPDATE OF tenant_id,id,module_id ON module_records
 FOR EACH ROW EXECUTE FUNCTION keep_record_identity();
