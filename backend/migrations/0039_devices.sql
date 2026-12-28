-- Diagnostic adapters only exchange work already authorized in this branch.
-- The device cannot sign results or authorize links to a chart.
CREATE FUNCTION diagnostic_exchange(t uuid,b uuid,c jsonb,trace uuid) RETURNS jsonb LANGUAGE plpgsql AS $$
DECLARE u uuid:=(c->>'actor')::uuid; role_name text:=desk_guard(t,b,u); op text:=c->>'action'; job exchange_jobs;
 order_row clinic_entries; result jsonb; src uuid:=(c->>'id')::uuid; code text; previous operation_events;
 reference text; payload_digest text; sequence_id uuid;
BEGIN
 PERFORM clinic_require(role_name IN ('vet','nurse'),'Active clinical access required.','P4003','DIAGNOSTICS_DENIED');
 PERFORM clinic_lock(t);
 PERFORM set_config('app.request_id',trace::text,true);
 PERFORM set_config('app.actor_id',u::text,true);
 IF op='orders' THEN
   SELECT jsonb_build_object('items',coalesce(jsonb_agg(item ORDER BY id),'[]')) INTO result
    FROM (SELECT j.id,jsonb_build_object('id',j.id,'version',j.version,'resource',
      jsonb_build_object('resourceType','ServiceRequest','status','active','intent','order','id',e.id,
       'identifier',jsonb_build_array(jsonb_build_object('system','urn:ietf:rfc:3986','value','urn:uuid:'||j.id::text)),
       'subject',jsonb_build_object('reference','Patient/'||e.patient),'code',jsonb_build_object('text',m.name),
       'authoredOn',e.created)) item
     FROM exchange_jobs j JOIN clinic_entries e ON e.tenant_id=t AND e.id=j.source_id AND e.branch=b
      AND e.kind='lab' AND e.state='processing' AND e.version=j.source_version
     JOIN master_entries m ON m.tenant_id=t AND m.id=(e.detail->>'test')::uuid
     WHERE j.tenant_id=t AND j.branch=b AND j.kind='diagnostic' AND j.state='ready' AND (src IS NULL OR j.id>src)
     ORDER BY j.id LIMIT 40) pending;
   RETURN result;
 ELSIF op='studies' THEN
   SELECT jsonb_build_object('items',coalesce(jsonb_agg(row_data ORDER BY id),'[]')) INTO result FROM (
    SELECT e.id,jsonb_build_object('id',e.id,'patient',e.patient,'version',e.version,'accession',e.label) row_data
    FROM clinic_entries e WHERE e.tenant_id=t AND e.branch=b AND e.kind='imaging' AND e.state='acquired'
     AND (src IS NULL OR e.id>src) AND NOT EXISTS(SELECT FROM clinical_active_studies a
      WHERE a.tenant_id=t AND a.branch=b AND a.imaging=e.id)
     AND NOT EXISTS(SELECT FROM operation_events z WHERE z.tenant_id=t AND z.branch=b AND z.kind='deviceStudy'
       AND z.subject=e.id AND z.data->>'version'=e.version::text)
    ORDER BY e.id LIMIT 40) pending;
   RETURN result;
 END IF;
 PERFORM operation_require(op IN ('report','study') AND src IS NOT NULL,'Select a diagnostic exchange.');
 code:=CASE WHEN op='report' THEN 'deviceReport' ELSE 'deviceStudy' END;
 reference:=CASE WHEN op='report' THEN c#>>'{resource,id}' ELSE c->>'uid' END;
 payload_digest:=encode(sha256(convert_to((c-'actor')::text,'UTF8')),'hex');
 SELECT * INTO previous FROM operation_events WHERE tenant_id=t AND branch=b AND kind=code AND token=reference;
 IF FOUND THEN
   PERFORM clinic_require(previous.subject=src AND previous.data->>'digest'=payload_digest,
    'Conflicting diagnostic submission.','P4009','DIAGNOSTIC_CONFLICT');
   RETURN jsonb_build_object('id',previous.id,'state','review');
 END IF;
 IF op='report' THEN
   SELECT * INTO job FROM exchange_jobs WHERE tenant_id=t AND branch=b AND id=src AND kind='diagnostic';
   PERFORM clinic_require(FOUND,'Unknown diagnostic order.','P4004','NOT_FOUND');
   PERFORM operation_require(c->>'priority' IN ('Routine','Urgent','Critical'),'Check report priority.');
   result:=desk_exchange(t,b,u,(c-'actor')||'{"action":"import"}');
   sequence_id:=operation_log(t,b,u,code,src,job.source_id,jsonb_build_object('digest',payload_digest,'record',result#>>'{record,id}'),reference);
 ELSE
   SELECT * INTO order_row FROM clinic_entries WHERE tenant_id=t AND branch=b AND id=src AND kind='imaging'
    AND state='acquired' AND version=(c->>'version')::bigint AND patient=(c->>'patient')::uuid AND label=c->>'accession';
   PERFORM clinic_require(FOUND,'Verify patient, accession and order version.','P4009','STUDY_MISMATCH');
   PERFORM operation_require(length(reference) BETWEEN 3 AND 64 AND reference COLLATE "C" ~ '^(0|1|2)([.](0|[1-9][0-9]*))+$'
    AND (left(reference,1)='2' OR split_part(reference,'.',2) ~ '^[0-3]?[0-9]$'),'Invalid study identifier.');
   PERFORM clinic_require(NOT EXISTS(SELECT FROM clinical_active_studies a WHERE a.tenant_id=t AND a.branch=b
    AND (a.imaging=src OR a.uid=reference)) AND NOT EXISTS(SELECT FROM operation_events z WHERE z.tenant_id=t AND z.branch=b AND z.kind=code
     AND z.subject=src AND z.data->>'version'=order_row.version::text),'Study already assigned or pending.','P4009','DUPLICATE_STUDY');
   sequence_id:=operation_log(t,b,u,code,src,order_row.patient,
    jsonb_build_object('digest',payload_digest,'version',order_row.version,'uid',reference),reference);
 END IF;
 INSERT INTO audit_events(tenant_id,actor,actor_id,action,entity_type,entity_id,summary,request_id)
  VALUES(t,'Diagnostics service',u,'diagnostics.'||op,code,sequence_id::text,'Awaiting clinical review',trace);
 INSERT INTO outbox(tenant_id,event_type,payload) VALUES(t,'diagnostics.'||op,jsonb_build_object('id',sequence_id));
 PERFORM pg_notify('vet_changes',t::text);
 RETURN jsonb_build_object('id',sequence_id,'state','review');
END $$;

ALTER FUNCTION clinical_v2_rows(uuid,uuid,uuid,jsonb) RENAME TO clinical_v2_rows_v32;
CREATE FUNCTION clinical_v2_rows(t uuid,b uuid,u uuid,c jsonb) RETURNS SETOF jsonb LANGUAGE plpgsql STABLE AS $$
BEGIN
 IF c->>'action'='imaging' THEN
  RETURN QUERY SELECT r||jsonb_strip_nulls(jsonb_build_object('suggestedUid',
    (SELECT z.data->>'uid' FROM operation_events z WHERE z.tenant_id=t AND z.branch=b AND z.kind='deviceStudy'
     AND z.subject=(r->>'id')::uuid AND z.data->>'version'=r->>'version' AND r->>'attachment' IS NULL
     AND NOT EXISTS(SELECT FROM operation_events l WHERE l.tenant_id=t AND l.branch=b AND l.kind='studyLink' AND l.subject=z.subject
      AND l.created>=z.created) ORDER BY z.created DESC LIMIT 1)))
    FROM clinical_v2_rows_v32(t,b,u,c) r;
 ELSE
  RETURN QUERY SELECT * FROM clinical_v2_rows_v32(t,b,u,c);
 END IF;
END $$;
