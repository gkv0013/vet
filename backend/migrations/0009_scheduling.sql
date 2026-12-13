-- The existing appointment register and the published rota share the same reservations.
CREATE VIEW clinic_visits WITH (security_invoker=true) AS
 SELECT tenant_id,id,data->>'branch_id' AS site,data->>'patient_id' AS animal,data->>'clinician_id' AS doctor,
   regexp_split_to_array(lower(trim(data->>'resource_ids')), '\s*[,;\n]\s*') AS rooms,
   CASE WHEN pg_input_is_valid(data->>'starts_at','timestamptz') THEN (data->>'starts_at')::timestamptz END AS begins,
   CASE WHEN (data->>'duration_minutes') ~ '^[0-9]{1,4}(\.0+)?$' THEN (data->>'duration_minutes')::numeric*interval '1 minute' END AS duration
 FROM module_records WHERE module_id='appointments' AND status IN ('confirmed','requested','arrived');
CREATE FUNCTION clinic_free(t uuid,b uuid,p uuid,pet uuid,lo timestamptz,hi timestamptz,room text,skip_id uuid DEFAULT NULL,closure boolean DEFAULT false)
RETURNS boolean LANGUAGE sql STABLE AS $$
 SELECT NOT EXISTS (
  SELECT 1 FROM clinic_visits v WHERE v.tenant_id=t AND v.id IS DISTINCT FROM skip_id
    AND v.begins<hi AND v.begins+v.duration>lo
    AND (v.doctor=p::text OR v.animal=pet::text OR (v.site=b::text AND
     ((closure AND p IS NULL) OR (nullif(trim(room),'') IS NOT NULL AND v.rooms && regexp_split_to_array(lower(trim(room)), '\s*[,;\n]\s*'))))))
 AND NOT EXISTS (
  SELECT 1 FROM clinic_entries e WHERE e.tenant_id=t AND e.starts<hi AND e.ends>lo AND e.id IS DISTINCT FROM skip_id
    AND ((e.kind='block' AND e.state='blocked' AND ((e.provider IS NULL AND e.branch=b) OR e.provider=p))
    OR (e.kind IN ('surgery','field','video','stay') AND e.state NOT IN ('completed','cancelled') AND
        (e.provider=p OR e.patient=pet OR (e.branch=b AND ((closure AND p IS NULL) OR
        lower(e.detail->>'resource')=ANY(regexp_split_to_array(lower(trim(room)), '\s*[,;\n]\s*'))))))))
$$;
CREATE FUNCTION clinic_guard_visit() RETURNS trigger LANGUAGE plpgsql AS $$
DECLARE d jsonb:=NEW.data; t uuid:=NEW.tenant_id; b uuid; p uuid; pet uuid; lo timestamptz; hi timestamptz;
BEGIN
 IF NEW.status IN ('cancelled','no_show') THEN RETURN NEW; END IF;
 IF TG_OP='UPDATE' AND OLD.status IN ('cancelled','no_show') AND EXISTS(
    SELECT FROM clinic_entries WHERE tenant_id=t AND kind='queue' AND detail->>'visit'=NEW.id::text) THEN
  PERFORM clinic_check(false,'Create a new visit after cancelling an arrival.','P4009');
 END IF;
 IF TG_OP='UPDATE' AND (d - ARRAY['service','preparation','booking_channel'])=(OLD.data - ARRAY['service','preparation','booking_channel'])
    AND OLD.status IN ('requested','arrived','confirmed') THEN RETURN NEW; END IF;
 PERFORM clinic_lock(t);
 b:=(d->>'branch_id')::uuid; p:=NULLIF(d->>'clinician_id','')::uuid; pet:=(d->>'patient_id')::uuid;
 PERFORM clinic_check(clinic_currency(t,b) IS NOT NULL AND EXISTS(SELECT 1 FROM animals WHERE tenant_id=t AND id=pet),'Select a patient and branch in this clinic.');
 PERFORM clinic_check(p IS NULL OR EXISTS(SELECT 1 FROM app_users WHERE tenant_id=t AND id=p AND active AND role='vet'),'Select an active veterinarian.');
 PERFORM clinic_check((d->>'duration_minutes') ~ '^[0-9]{1,4}(\.0+)?$' AND (d->>'duration_minutes')::numeric BETWEEN 1 AND 1440,'Use a duration of 1 to 1440 whole minutes.');
 lo:=(d->>'starts_at')::timestamptz; hi:=lo+(d->>'duration_minutes')::numeric*interval '1 minute';
 PERFORM clinic_check(isfinite(lo) AND clinic_free(t,b,p,pet,lo,hi,d->>'resource_ids',NEW.id),'The patient, doctor, site or room is unavailable for this time.','P4009');
 IF EXISTS(SELECT 1 FROM clinic_entries WHERE tenant_id=t AND kind='shift' AND provider=p) THEN
  PERFORM clinic_check(EXISTS(SELECT 1 FROM clinic_entries WHERE tenant_id=t AND kind='shift' AND provider=p AND branch=b AND state='published' AND starts<=lo AND ends>=hi),
  'Choose a time within a published doctor shift at this branch.','P4009');
 END IF;
 RETURN NEW;
END $$;
CREATE TRIGGER enforce_visit BEFORE INSERT OR UPDATE ON module_records FOR EACH ROW WHEN (NEW.module_id='appointments') EXECUTE FUNCTION clinic_guard_visit();
CREATE FUNCTION clinic_token(t uuid,b uuid) RETURNS text LANGUAGE sql AS $$
 SELECT 'Q-'||(1+count(*))::text FROM clinic_entries WHERE tenant_id=t AND kind='queue' AND branch=b
$$;
CREATE FUNCTION clinic_arrival() RETURNS trigger LANGUAGE plpgsql AS $$
DECLARE who uuid:=nullif(current_setting('app.actor_id',true),'')::uuid; b uuid; t uuid:=NEW.tenant_id;
BEGIN
 IF who IS NULL THEN RETURN NEW; END IF;
 PERFORM clinic_lock(t);
 IF NEW.status='arrived' THEN
  b:=(NEW.data->>'branch_id')::uuid;
  INSERT INTO clinic_entries(tenant_id,kind,state,label,branch,patient,provider,currency,detail,actor)
  VALUES(t,'queue','waiting',clinic_token(t,b),b,(NEW.data->>'patient_id')::uuid,NULLIF(NEW.data->>'clinician_id','')::uuid,
   clinic_currency(t,b),jsonb_build_object('priority','Routine','visit',NEW.id,'name',NEW.data->>'service'),who) ON CONFLICT DO NOTHING;
 ELSIF NEW.status IN ('cancelled','no_show') THEN
  UPDATE clinic_entries SET state='cancelled' WHERE tenant_id=t AND kind='queue' AND detail->>'visit'=NEW.id::text AND state IN ('waiting','called');
 END IF;
 RETURN NEW;
END $$;
CREATE TRIGGER issue_token AFTER INSERT OR UPDATE ON module_records FOR EACH ROW WHEN (NEW.module_id='appointments') EXECUTE FUNCTION clinic_arrival();

CREATE FUNCTION clinic_openings(t uuid,day_of date) RETURNS jsonb LANGUAGE sql STABLE AS $$
 SELECT coalesce(jsonb_agg(jsonb_build_object('branch',e.branch,'provider',e.provider,'starts',slot,
  'minutes',e.detail->>'minutes','resource',e.detail->>'resource') ORDER BY slot),'[]')
 FROM clinic_entries e JOIN tenants c ON c.id=e.tenant_id
 CROSS JOIN LATERAL (SELECT (e.detail->>'minutes')::integer*interval '1 minute' AS step) a
 CROSS JOIN LATERAL generate_series(e.starts,e.ends-a.step,a.step) slot
 WHERE e.tenant_id=t AND kind='shift' AND state='published' AND (slot AT TIME ZONE c.time_zone)::date=day_of
  AND slot>=now() AND clinic_free(t,e.branch,e.provider,NULL,slot,slot+a.step,e.detail->>'resource')
$$;
CREATE VIEW clinic_stock WITH (security_invoker=true) AS
 WITH units AS (
 SELECT tenant_id,branch,id AS lot,quantity AS qty FROM clinic_entries WHERE kind='lot'
 UNION ALL SELECT tenant_id,branch,ref,-quantity FROM clinic_entries WHERE kind='movement'
 UNION ALL SELECT tenant_id,(detail->>'destination')::uuid,ref,quantity FROM clinic_entries WHERE kind='movement' AND detail->>'method'='Transfer'
 UNION ALL SELECT tenant_id,branch,(detail->>'lot')::uuid,-quantity FROM clinic_entries WHERE kind='dispense'
 )
 SELECT tenant_id,branch,lot,sum(qty) AS available FROM units GROUP BY tenant_id,branch,lot;
