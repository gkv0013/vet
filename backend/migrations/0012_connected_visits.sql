-- Preserve the applied migration checksums. Extend the same schema used by
-- clinic_save and the role-filtered workspace projection.
ALTER FUNCTION clinic_form() RENAME TO clinic_form_v11;
CREATE FUNCTION clinic_form() RETURNS jsonb LANGUAGE sql IMMUTABLE AS $$
  SELECT jsonb_object_agg(k, CASE WHEN k IN ('encounter','prescription','result','surgery','aftercare','travel')
    THEN jsonb_set(f, '{moves}', (
      SELECT jsonb_agg(CASE WHEN step->>'to' IN ('signed','authorised','active','recovery','confirmed','reviewed','issued')
        OR (k='surgery' AND step->>'to'='completed')
        OR (k='result' AND step->>'to'='rejected')
        THEN jsonb_set(step, '{roles}', '["vet"]') ELSE step END ORDER BY seq)
      FROM jsonb_array_elements(f->'moves') WITH ORDINALITY AS x(step,seq)
    )) ELSE f END)
  FROM jsonb_each(clinic_form_v11()) AS specs(k,f)
$$;

-- Keep one authoritative visit identity. Queue tokens link to the actual
-- appointment and all dependent clinical events inherit that identity.
ALTER TABLE clinic_entries ADD COLUMN visit_id uuid,
 ADD CONSTRAINT clinic_visit_fk FOREIGN KEY (tenant_id,visit_id) REFERENCES module_records(tenant_id,id);

CREATE INDEX clinic_visit_entries ON clinic_entries(tenant_id,visit_id,created) WHERE visit_id IS NOT NULL;
CREATE UNIQUE INDEX clinic_current_encounter ON clinic_entries(tenant_id,visit_id)
 WHERE kind='encounter' AND visit_id IS NOT NULL AND state<>'cancelled';

CREATE FUNCTION clinic_link_visit() RETURNS trigger LANGUAGE plpgsql AS $$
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
  PERFORM clinic_check(parent_visit=explicit_visit,'The source belongs to another visit.','P4009');
 END IF;
 NEW.visit_id:=coalesce(explicit_visit,parent_visit);
 IF NEW.visit_id IS NULL THEN RETURN NEW; END IF;
 SELECT * INTO v FROM module_records WHERE tenant_id=NEW.tenant_id AND id=NEW.visit_id AND module_id='appointments';
 PERFORM clinic_check(FOUND AND v.data->>'patient_id'=NEW.patient::text
    AND v.data->>'branch_id'=NEW.branch::text AND v.status IN ('arrived','completed'),
    'Choose a visit for this patient and branch.','P4009');
 IF NEW.kind='encounter' THEN
  PERFORM clinic_check(NOT EXISTS(SELECT FROM clinic_entries WHERE tenant_id=NEW.tenant_id AND visit_id=NEW.visit_id AND kind='encounter' AND state<>'cancelled'),'This visit already has an encounter. Refresh to open it.','P4009');
  PERFORM clinic_check(v.status='arrived','Check in the patient before starting an encounter.','P4009');
 END IF;
 RETURN NEW;
END $$;
CREATE TRIGGER clinic_visit_parent BEFORE INSERT ON clinic_entries
 FOR EACH ROW EXECUTE FUNCTION clinic_link_visit();

-- The caller may only attach a visit on creation. A charge quote inherits
-- its source visit, and order children automatically inherit the parent link.
ALTER FUNCTION clinic_save(uuid,uuid,text,jsonb) RENAME TO clinic_save_v11;
CREATE FUNCTION clinic_save(t uuid,who uuid,k text,cmd jsonb) RETURNS jsonb LANGUAGE plpgsql AS $$
DECLARE v uuid; old_link text:=current_setting('app.visit_id',true); out_doc jsonb;
BEGIN
 PERFORM clinic_lock(t);
 IF cmd?'visitId' THEN
  PERFORM clinic_check(cmd?'fields' AND NOT cmd?'id' AND NOT cmd?'move' AND k IN ('encounter','lab','imaging','prescription','treatment','invoice','surgery','prevention','message','share')
   AND cmd->>'visitId' IS NOT NULL,'This action cannot change the visit.');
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

-- Protect identity after check-in. Reassignment of an arrived visit would
-- otherwise leave its token (and possibly signed work) with a different pet.
CREATE FUNCTION clinic_visit_change() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
 IF OLD.status='completed' THEN
  PERFORM clinic_check(false,'A completed visit cannot be edited.','P4009');
 ELSIF OLD.status='arrived' THEN
  PERFORM clinic_check(NEW.data->>'patient_id'=OLD.data->>'patient_id'
   AND NEW.data->>'branch_id'=OLD.data->>'branch_id'
   AND (NEW.data->>'clinician_id') IS NOT DISTINCT FROM (OLD.data->>'clinician_id')
   AND NEW.status IN ('arrived','cancelled','no_show','completed'),
   'Do not change the patient, branch or clinician after check-in.','P4009');
  IF NEW.status IN ('cancelled','no_show') THEN
   PERFORM clinic_check(NOT EXISTS(SELECT FROM clinic_entries WHERE tenant_id=NEW.tenant_id AND
    ((kind='queue' AND detail->>'visit'=NEW.id::text AND state IN ('consulting','completed')) OR
      (visit_id=NEW.id AND kind<>'queue' AND state<>'cancelled'))),
     'Active work is linked to this visit. Complete it through the queue.','P4009');
  END IF;
 END IF;
 IF NEW.status='completed' THEN
  PERFORM clinic_check(EXISTS(SELECT FROM clinic_entries WHERE tenant_id=NEW.tenant_id AND kind='queue' AND detail->>'visit'=NEW.id::text AND state='completed'),
   'Complete the linked queue token first.','P4009');
 END IF;
 RETURN NEW;
END $$;
CREATE TRIGGER protect_arrived_visit BEFORE UPDATE ON module_records FOR EACH ROW
 WHEN (NEW.module_id='appointments') EXECUTE FUNCTION clinic_visit_change();

CREATE FUNCTION clinic_visit_effects() RETURNS trigger LANGUAGE plpgsql AS $$
DECLARE t uuid:=NEW.tenant_id;
BEGIN
 IF NEW.kind='queue' AND NEW.detail?'visit' AND NEW.state IN ('completed','cancelled') THEN
  IF NEW.state='cancelled' THEN
   PERFORM clinic_check(NOT EXISTS(SELECT FROM clinic_entries WHERE tenant_id=t AND visit_id=(NEW.detail->>'visit')::uuid AND kind<>'queue' AND state<>'cancelled'),
    'Finish the visit instead of cancelling linked work.','P4009');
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
CREATE TRIGGER apply_visit_effects AFTER UPDATE OF state ON clinic_entries FOR EACH ROW
 WHEN (NEW.state IS DISTINCT FROM OLD.state) EXECUTE FUNCTION clinic_visit_effects();
