-- Runtime credentials may INSERT and SELECT audit facts but may not revise history.
CREATE FUNCTION reject_audit_mutation() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
 RAISE EXCEPTION 'Audit history is append only' USING ERRCODE = '42501';
END;
$$;
CREATE TRIGGER audit_is_append_only
 BEFORE UPDATE OR DELETE OR TRUNCATE ON audit_events
 FOR EACH STATEMENT EXECUTE FUNCTION reject_audit_mutation();
