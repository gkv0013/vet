-- Separate authenticated service callbacks from the existing test bridge.
-- A leased message never auto-retries. An ambiguous provider response needs
-- review, and repeated callbacks must agree with the original final result.
CREATE INDEX dispatch_due ON clinic_entries(tenant_id,branch,starts,id) WHERE kind='message' AND state='queued';

-- desk_exchange uses the same tenant lock as office_dispatch. Prevent a
-- second delivery via the bridge after the adapter claimed this revision.
CREATE FUNCTION office_guard_delivery() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
 PERFORM clinic_require(NOT EXISTS(SELECT FROM operation_events x WHERE x.tenant_id=NEW.tenant_id
  AND x.branch=NEW.branch AND x.kind='dispatch' AND x.token=NEW.source_id||'/'||NEW.source_version),
  'A provider already claimed this message. Review its outcome.','P4009','DISPATCH_PENDING');
 RETURN NEW;
END $$;
CREATE TRIGGER guard_delivery BEFORE INSERT OR UPDATE OF state ON exchange_jobs FOR EACH ROW
 WHEN (NEW.kind IN ('sms','email','whatsapp') AND NEW.state IN ('queued','working','ready'))
 EXECUTE FUNCTION office_guard_delivery();

CREATE FUNCTION office_dispatch(t uuid,b uuid,c jsonb,trace uuid) RETURNS jsonb LANGUAGE plpgsql AS $$
DECLARE action_name text:=c->>'action'; channel text:=c->>'channel'; e clinic_entries; address text;
 lease operation_events; completed operation_events; ref text:=btrim(c->>'reference'); result jsonb;
BEGIN
 PERFORM clinic_lock(t);
 IF action_name='take' THEN
  PERFORM operation_require(channel IN ('SMS','WhatsApp','Email'),'Select a channel.');
  SELECT m.* INTO e FROM clinic_entries m JOIN app_users a ON a.tenant_id=t AND a.id=m.actor AND a.active
   AND (a.desk_branch IS NULL OR a.desk_branch=b) AND a.role IN ('admin','reception','vet','nurse')
   JOIN animals p ON p.tenant_id=t AND p.id=m.patient JOIN owners o ON o.tenant_id=t AND p.owner_id=o.id
   WHERE m.tenant_id=t AND m.branch=b AND m.kind='message' AND m.state='queued' AND m.starts<=now()
   AND m.detail->>'method'=channel AND length(btrim(m.detail->>'authority'))>0
   AND length(btrim(CASE WHEN channel='Email' THEN o.email ELSE o.phone END))>0
   AND (m.detail?'appointment' OR m.detail?'autoRule' OR m.detail?'campaignId')
   AND (NOT m.detail?'appointment' OR EXISTS(SELECT FROM module_records v WHERE v.tenant_id=t
    AND v.module_id='appointments' AND v.id=(m.detail->>'appointment')::uuid AND v.status IN ('requested','confirmed')
    AND v.data->>'patient_id'=m.patient::text AND v.data->>'branch_id'=b::text AND (v.data->>'starts_at')::timestamptz>now()
    AND NOT EXISTS(SELECT FROM clinic_entries h WHERE h.tenant_id=t AND h.patient=m.patient AND h.kind='ownership'
      AND h.state='transferred' AND h.updated>=m.created)))
   AND (NOT m.detail?'campaignId' OR EXISTS(SELECT FROM office_audience z WHERE z.tenant_id=t AND z.branch=b
    AND z.subject=m.patient AND z.id=(m.detail->>'permission')::uuid AND z.data->>'channel'=channel))
   AND (NOT m.detail?'autoRule' OR (SELECT z.id::text=m.detail->>'autoRule' AND z.link=p.owner_id
    AND z.data->>'state'='subscribe' AND z.data->>'method'=channel FROM operation_events z WHERE z.tenant_id=t AND z.branch=b
    AND z.kind='reminder' AND z.subject=m.patient ORDER BY z.created DESC,z.id DESC LIMIT 1))
   AND NOT EXISTS(SELECT FROM operation_events x WHERE x.tenant_id=t AND x.branch=b AND x.kind='dispatch'
    AND x.token=m.id||'/'||m.version)
   AND NOT EXISTS(SELECT FROM exchange_jobs j WHERE j.tenant_id=t AND j.source_id=m.id AND j.state<>'cancelled')
   ORDER BY m.starts,m.id LIMIT 1 FOR UPDATE OF m,p,o;
  IF NOT FOUND THEN RETURN '{"state":"empty"}'; END IF;
  SELECT CASE WHEN channel='Email' THEN o.email ELSE o.phone END INTO address FROM owners o
   JOIN animals p ON p.owner_id=o.id AND p.tenant_id=t WHERE p.id=e.patient AND o.tenant_id=t;
  lease.id:=operation_log(t,b,e.actor,'dispatch',e.id,NULL,jsonb_build_object('version',e.version,'channel',channel),e.id||'/'||e.version);
  result:=jsonb_build_object('state','taken','id',e.id,'lease',lease.id,'channel',channel,'recipient',address,
    'subject',e.label,'body',e.detail->>'body');
 ELSE
  PERFORM operation_require(action_name IN ('delivered','failed') AND length(ref) BETWEEN 2 AND 120,'Supply a final status and provider reference.');
  SELECT * INTO lease FROM operation_events WHERE tenant_id=t AND branch=b AND kind='dispatch'
    AND subject=(c->>'id')::uuid AND id=(c->>'lease')::uuid;
  PERFORM clinic_require(FOUND,'Dispatch unavailable.','P4004','NOT_FOUND');
  SELECT * INTO completed FROM operation_events WHERE tenant_id=t AND branch=b AND kind='dispatchResult' AND subject=lease.id;
  result:=jsonb_build_object('state',action_name,'reference',ref);
  IF FOUND THEN
   PERFORM clinic_require(completed.data=result,'Different result already recorded.','P4009','RESULT_CHANGED');
   RETURN result;
  END IF;
  PERFORM clinic_require(desk_guard(t,b,lease.actor) IN ('admin','reception','vet','nurse'),
   'Message author unavailable.','P4003','DISPATCH_DENIED');
  SELECT * INTO e FROM clinic_entries WHERE tenant_id=t AND branch=b AND id=lease.subject AND actor=lease.actor FOR UPDATE;
  PERFORM clinic_require(FOUND AND e.state='queued' AND e.kind='message' AND e.version=(lease.data->>'version')::bigint,
    'Message changed. Review provider evidence.','P4009','MESSAGE_CHANGED');
  PERFORM set_config('app.actor_id',e.actor::text,true);
  UPDATE clinic_entries SET state=action_name WHERE tenant_id=t AND id=e.id;
  PERFORM operation_log(t,b,e.actor,'dispatchResult',lease.id,e.id,result,(lease.data->>'channel')||'/'||ref);
 END IF;
 INSERT INTO audit_events(tenant_id,actor,action,entity_type,entity_id,summary,request_id)
  VALUES(t,'Delivery service','message.'||action_name,'message',e.id::text,'Provider dispatch event',trace);
 INSERT INTO outbox(tenant_id,event_type,payload) VALUES(t,'message.'||action_name,jsonb_build_object('id',e.id));
 RETURN result;
END $$;

CREATE FUNCTION office_statement(t uuid,b uuid,c jsonb,trace uuid) RETURNS jsonb LANGUAGE plpgsql AS $$
DECLARE u uuid:=(c->>'actor')::uuid; ref text:=btrim(c->>'reference'); ac uuid:=(c->>'account')::uuid;
 receipt operation_events; feed uuid; details jsonb;
BEGIN
 PERFORM clinic_lock(t);
 PERFORM clinic_require(desk_guard(t,b,u) IN ('admin','billing'),'Statement access denied.','P4003','FORBIDDEN');
 PERFORM operation_require(jsonb_typeof(c->'lines')='array','Supply statement rows as an array.');
 PERFORM operation_require(length(ref) BETWEEN 2 AND 96 AND jsonb_array_length(c->'lines') BETWEEN 1 AND 200,'Check statement ID and rows.');
 PERFORM set_config('app.actor_id',u::text,true);
 details:=jsonb_build_object('reference',ref,'rows',c->'lines');
 SELECT * INTO receipt FROM operation_events WHERE tenant_id=t AND branch=b AND kind='bankInbound' AND token=ac||'/'||lower(ref);
 IF FOUND THEN
  PERFORM clinic_require(details=receipt.data,'Statement identifier reused.','P4009','STATEMENT_CHANGED');
  RETURN jsonb_build_object('id',receipt.link,'state','imported');
 END IF;
 feed:=operation_finance(t,b,u,jsonb_build_object('action','feed','account',ac,'reference',ref,'lines',c->'lines'));
 PERFORM operation_log(t,b,u,'bankInbound',ac,feed,details,ac||'/'||lower(ref));
 INSERT INTO audit_events(tenant_id,actor,actor_id,action,entity_type,entity_id,summary,request_id)
  VALUES(t,'Statement service',u,'statement.import','feed',feed::text,'Imported provider statement',trace);
 INSERT INTO outbox(tenant_id,event_type,payload) VALUES(t,'statement.import',jsonb_build_object('id',feed));
 RETURN jsonb_build_object('id',feed,'state','imported');
END $$;
