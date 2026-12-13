ALTER TABLE lab_results ADD COLUMN history jsonb NOT NULL DEFAULT '[]';
UPDATE lab_results SET history=jsonb_build_array(jsonb_build_object(
 'fromStatus',NULL,'toStatus',status,'summary',summary,'actor','History migration','at',now()
));
ALTER TABLE lab_results ADD CONSTRAINT result_history_shape
 CHECK(jsonb_typeof(history)='array' AND jsonb_array_length(history)<=5);
CREATE OR REPLACE VIEW result_documents WITH (security_invoker=true) AS
 SELECT id,tenant_id,admission_id,jsonb_build_object('id',id,'admissionId',admission_id,'name',name,'status',status,'summary',summary,'reviewedBy',reviewed_by,'reviewedAt',reviewed_at,'version',version,'history',history) AS document FROM lab_results;

CREATE FUNCTION protect_care_outcomes() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
 IF OLD.status <> 'scheduled' THEN
  RAISE EXCEPTION 'Recorded care outcomes are immutable' USING ERRCODE='42501';
 END IF;
 IF TG_OP='DELETE' THEN RETURN OLD; END IF;
 RETURN NEW;
END;
$$;
CREATE TRIGGER care_outcomes_are_immutable BEFORE UPDATE OR DELETE ON care_tasks
 FOR EACH ROW EXECUTE FUNCTION protect_care_outcomes();

-- Only an append is permitted; prior transition facts cannot be changed.
CREATE FUNCTION protect_result_history() RETURNS trigger LANGUAGE plpgsql AS $$
DECLARE old_count integer; BEGIN
 old_count=jsonb_array_length(OLD.history);
 IF jsonb_array_length(NEW.history) <> old_count+1 OR
    (SELECT COALESCE(jsonb_agg(value ORDER BY ordinality),'[]') FROM jsonb_array_elements(NEW.history) WITH ORDINALITY WHERE ordinality<=old_count) <> OLD.history THEN
  RAISE EXCEPTION 'Diagnostic history must be appended without changing prior facts' USING ERRCODE='42501';
 END IF;
 RETURN NEW;
END;
$$;
CREATE TRIGGER result_history_is_append_only BEFORE UPDATE ON lab_results
 FOR EACH ROW EXECUTE FUNCTION protect_result_history();
