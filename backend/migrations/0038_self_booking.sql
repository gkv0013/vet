-- New clients can request a published slot and prove control of the email
-- before we create a chart. Existing charts always require staff matching.
ALTER FUNCTION operation_crm(uuid,uuid,uuid,jsonb) RENAME TO operation_crm_v34;
CREATE FUNCTION operation_crm(t uuid,b uuid,u uuid,c jsonb) RETURNS uuid LANGUAGE plpgsql AS $$
DECLARE result uuid;
BEGIN
 result:=operation_crm_v34(t,b,u,c);
 IF c->>'action'='publish' AND c->'online'='true' THEN
  PERFORM clinic_require(desk_guard(t,b,u)='admin','Administrator required.','P4003','PUBLIC_BOOKING_DENIED');
  PERFORM operation_log(t,b,u,'onlineSite',result,NULL,'{}',result::text);
 END IF;
 RETURN result;
END $$;

CREATE VIEW online_sites WITH(security_invoker=true) AS
 SELECT s.* FROM operation_events s JOIN app_users a ON a.id=s.actor AND a.tenant_id=s.tenant_id
   AND a.active AND a.role='admin' AND (a.desk_branch IS NULL OR a.desk_branch=s.branch)
 WHERE s.kind='site' AND s.data->>'state'='published'
 AND EXISTS(SELECT FROM operation_events x WHERE x.tenant_id=s.tenant_id AND x.branch=s.branch AND x.kind='onlineSite' AND x.subject=s.id)
 AND NOT EXISTS(SELECT FROM operation_events x WHERE x.tenant_id=s.tenant_id AND x.branch=s.branch AND x.kind='site'
    AND (x.created,x.id)>(s.created,s.id));

CREATE FUNCTION online_slots(t uuid,b uuid,d date) RETURNS TABLE(shift uuid,slot timestamptz,doctor text,provider uuid,minutes int,room text)
 LANGUAGE sql STABLE AS $$
 SELECT e.id,s.at_time,u.name,e.provider,(e.detail->>'minutes')::int,e.detail->>'resource'
 FROM clinic_entries e JOIN app_users u ON u.tenant_id=t AND u.id=e.provider AND u.active AND u.role='vet'
  AND (u.desk_branch IS NULL OR u.desk_branch=b)
 CROSS JOIN LATERAL (SELECT (e.detail->>'minutes')::int*interval '1 min' AS step,desk_zone(t,b) AS zone) r
 CROSS JOIN LATERAL generate_series(e.starts,e.ends-r.step,r.step) s(at_time)
 WHERE e.tenant_id=t AND e.branch=b AND e.kind='shift' AND e.state='published'
  AND e.starts<((d+1)::timestamp AT TIME ZONE r.zone) AND e.ends>(d::timestamp AT TIME ZONE r.zone)
  AND d BETWEEN (now() AT TIME ZONE r.zone)::date AND (now() AT TIME ZONE r.zone)::date+60
  AND (s.at_time AT TIME ZONE r.zone)::date=d AND s.at_time>now()
  AND clinic_free(t,b,e.provider,NULL,s.at_time,s.at_time+r.step,e.detail->>'resource')
 ORDER BY s.at_time,u.name,e.id
$$;

CREATE VIEW pending_online_bookings WITH(security_invoker=true) AS
 SELECT i.tenant_id,i.branch,i.id,i.actor,i.created,i.subject AS lead_id,i.link AS site_id,i.data,l.data AS request
 FROM operation_events i JOIN operation_events l ON l.tenant_id=i.tenant_id AND l.branch=i.branch AND l.id=i.subject AND l.kind='lead'
 JOIN online_sites s ON s.tenant_id=i.tenant_id AND s.branch=i.branch AND s.id=i.link
 WHERE i.kind='onlineRequest' AND i.created>now()-interval '20 min'
 AND NOT EXISTS(SELECT FROM operation_events z WHERE z.tenant_id=i.tenant_id AND z.branch=i.branch AND z.kind='resolved' AND z.subject=l.id);

-- The adapter creates a random single-use link at claim time. Only its digest
-- is stored. The public form never receives a code or a delivery address.
CREATE FUNCTION booking_dispatch(t uuid,b uuid,c jsonb,trace uuid) RETURNS jsonb LANGUAGE plpgsql AS $$
DECLARE job pending_online_bookings; op text:=c->>'action'; sent operation_events;
 lease uuid; result jsonb; token_hash text:=c->>'tokenHash'; source uuid;
BEGIN
 PERFORM clinic_lock(t);
 IF op='takeBooking' THEN
  PERFORM operation_require(token_hash ~ '^[a-f0-9]{64}$','Missing verification code.');
  SELECT * INTO job FROM pending_online_bookings j WHERE tenant_id=t AND branch=b
   AND NOT EXISTS(SELECT FROM operation_events a WHERE a.tenant_id=t AND a.branch=b AND a.kind='bookingMail' AND a.subject=j.id)
   ORDER BY j.created,j.id LIMIT 1;
  IF NOT FOUND THEN RETURN '{"state":"empty"}'; END IF;
  source:=job.id;
  lease:=operation_log(t,b,job.actor,'bookingMail',job.id,job.site_id,'{}',token_hash);
  result:=jsonb_build_object('state','taken','id',job.id,'lease',lease,'recipient',job.request->>'contact',
   'expires',job.created+interval '20 min');
 ELSE
  SELECT * INTO sent FROM operation_events WHERE tenant_id=t AND branch=b AND kind='bookingMail'
    AND id=(c->>'lease')::uuid AND subject=(c->>'id')::uuid;
  PERFORM clinic_require(FOUND AND op IN ('bookingSent','bookingFailed'),'Verification request not found.','P4004','NOT_FOUND');
  PERFORM operation_require(length(btrim(c->>'reference')) BETWEEN 1 AND 120,'Provide delivery evidence.');
  result:=jsonb_build_object('state',op,'reference',btrim(c->>'reference'));
  source:=sent.subject;
  IF EXISTS(SELECT FROM operation_events x WHERE x.tenant_id=t AND x.branch=b AND x.kind='bookingDelivery' AND x.subject=source) THEN
    PERFORM clinic_require(EXISTS(SELECT FROM operation_events x WHERE x.tenant_id=t AND x.branch=b AND x.kind='bookingDelivery'
     AND x.subject=source AND x.data=result),'Delivery outcome changed.','P4009','RESULT_CHANGED');
    RETURN result;
  END IF;
  PERFORM operation_log(t,b,sent.actor,'bookingDelivery',source,sent.id,result,source::text);
 END IF;
 INSERT INTO audit_events(tenant_id,actor,action,entity_type,entity_id,summary,request_id)
  VALUES(t,'Booking service','booking.'||op,'booking',source::text,'Private booking verification',trace);
 RETURN result;
END $$;

CREATE FUNCTION online_confirm(t uuid,digest text,c jsonb,trace uuid) RETURNS jsonb LANGUAGE plpgsql AS $$
DECLARE job pending_online_bookings; b uuid; q operation_events; prev operation_events; chosen record; species_name text;
 owner_ref uuid:=gen_random_uuid(); pet uuid:=gen_random_uuid(); visit uuid:=gen_random_uuid(); result jsonb;
BEGIN
 PERFORM clinic_lock(t);
 SELECT m.* INTO q FROM operation_events m JOIN online_sites s ON s.tenant_id=t AND s.branch=m.branch AND m.link=s.id
 WHERE m.tenant_id=t AND m.kind='bookingMail' AND m.token=digest AND m.created>now()-interval '20 min'
 AND NOT EXISTS(SELECT FROM operation_events x WHERE x.tenant_id=t AND x.branch=m.branch AND x.kind='bookingDelivery'
   AND x.subject=m.subject AND x.data->>'state'='bookingFailed');
 PERFORM clinic_require(FOUND,'Link unavailable.','P4004','NOT_FOUND');
 b:=q.branch;
 SELECT * INTO prev FROM operation_events WHERE tenant_id=t AND branch=b AND kind='onlineConfirmed' AND subject=q.subject;
 IF FOUND THEN RETURN prev.data; END IF;
 SELECT * INTO job FROM pending_online_bookings WHERE tenant_id=t AND branch=b AND id=q.subject;
 PERFORM clinic_require(FOUND,'Booking link expired. Please contact the clinic.','P4004','NOT_FOUND');
 result:=jsonb_build_object('type','verification','name','Consultation','starts',job.data->>'starts',
   'zone',desk_zone(t,b),'expires',job.created+interval '20 min','doctor',job.data->>'doctor');
 IF c->>'action'='page' THEN RETURN result; END IF;
 PERFORM operation_require(c->'confirm'='true','Confirm your appointment.');
 SELECT * INTO chosen FROM online_slots(t,b,(job.request->>'day')::date)
  WHERE shift=(job.data->>'shift')::uuid AND slot=(job.data->>'starts')::timestamptz AND provider=(job.data->>'provider')::uuid
  AND minutes=(job.data->>'minutes')::int;
 PERFORM clinic_require(FOUND,'Time unavailable. Contact the clinic to confirm a different time.','P4009','APPT_SLOT_UNAVAILABLE');
 SELECT name INTO species_name FROM master_entries WHERE tenant_id=t AND active AND kind='species' AND name=job.data->>'species';
 -- Never attach a public request to an existing household or grant chart access.
 IF species_name IS NULL OR EXISTS(SELECT FROM owners WHERE tenant_id=t AND lower(btrim(email))=lower(job.request->>'contact')) THEN
   RETURN result||'{"state":"review"}';
 END IF;
 PERFORM set_config('app.actor_id',job.actor::text,true);
 PERFORM set_config('app.request_id',trace::text,true);
 INSERT INTO owners(tenant_id,id,name,email) VALUES(t,owner_ref,job.request->>'name',job.request->>'contact');
 INSERT INTO animals(tenant_id,id,owner_id,name,species) VALUES(t,pet,owner_ref,job.request->>'animal',species_name);
 INSERT INTO module_records(id,tenant_id,module_id,title,status,data)
  VALUES(visit,t,'appointments','Consultation','confirmed',jsonb_strip_nulls(jsonb_build_object('patient_id',pet,'branch_id',b,
   'clinician_id',chosen.provider,'duration_minutes',chosen.minutes,'starts_at',chosen.slot,'resource_ids',chosen.room,
   'service','Consultation','booking_channel','Verified web booking')));
 PERFORM operation_log(t,b,job.actor,'resolved',job.lead_id,visit,'{"outcome":"book","reference":"Email verified"}',job.lead_id::text);
 result:=result||'{"state":"confirmed"}';
 PERFORM operation_log(t,b,job.actor,'onlineConfirmed',job.id,visit,result,job.id::text);
 INSERT INTO audit_events(tenant_id,actor,action,entity_type,entity_id,summary,request_id)
  VALUES(t,'Verified email','booking.confirmed','appointments',visit::text,'New owner, patient and appointment from booking verification',trace),
        (t,'Verified email','booking.owner','owners',owner_ref::text,'New web registration',trace),
        (t,'Verified email','booking.patient','animals',pet::text,'New web registration',trace);
 INSERT INTO outbox(tenant_id,event_type,payload) VALUES(t,'booking.confirmed',jsonb_build_object('entityId',visit));
 PERFORM pg_notify('vet_changes',t::text);
 RETURN result;
END $$;

ALTER FUNCTION operation_public(uuid,text,jsonb,uuid) RENAME TO operation_public_v34;
CREATE FUNCTION operation_public(t uuid,digest text,c jsonb,trace uuid) RETURNS jsonb LANGUAGE plpgsql AS $$
DECLARE site online_sites; op text:=c->>'action'; chosen record; lead operation_events; result jsonb;
 today date; desired date; contact text:=lower(btrim(c->>'contact')); species_name text:=btrim(c->>'species');
BEGIN
 IF op='confirmBooking' OR (op='page' AND EXISTS(SELECT FROM operation_events WHERE tenant_id=t AND kind='bookingMail' AND token=digest)) THEN
   RETURN online_confirm(t,digest,c,trace);
 END IF;
 IF op NOT IN ('page','slots','reserve') THEN RETURN operation_public_v34(t,digest,c,trace); END IF;
 IF op='reserve' THEN PERFORM clinic_lock(t); END IF;
 SELECT * INTO site FROM online_sites WHERE tenant_id=t AND token=digest;
 IF NOT FOUND THEN
  PERFORM clinic_require(op='page','Booking unavailable.','P4004','NOT_FOUND');
  RETURN operation_public_v34(t,digest,c,trace);
 END IF;
 today:=(now() AT TIME ZONE desk_zone(t,site.branch))::date;
 IF op='page' THEN
  RETURN site.data||jsonb_build_object('day',today,'last',today+60,'online',true,'zone',desk_zone(t,site.branch),
   'species',(SELECT coalesce(jsonb_agg(name ORDER BY name),'[]') FROM master_entries WHERE tenant_id=t AND kind='species' AND active));
 END IF;
 desired:=(c->>'day')::date;
 PERFORM operation_require(desired BETWEEN today AND today+60,'Choose a day in the next 60 days.');
 IF op='slots' THEN
  RETURN jsonb_build_object('slots',(SELECT coalesce(jsonb_agg(jsonb_build_object('shift',shift,'starts',slot,'doctor',doctor,
    'minutes',minutes) ORDER BY slot,doctor,shift),'[]') FROM (SELECT * FROM online_slots(t,site.branch,desired) LIMIT 200) available));
 END IF;
 PERFORM operation_require(c->'consent'='true' AND length(contact) BETWEEN 5 AND 160 AND contact ~ '^[^[:space:]@,;<>]+@[^[:space:]@,;<>]+[.][^[:space:]@,;<>]+$'
  AND EXISTS(SELECT FROM master_entries WHERE tenant_id=t AND kind='species' AND active AND name=species_name),
  'Enter an email address, species and permission to contact you.');
 SELECT * INTO lead FROM operation_events WHERE tenant_id=t AND branch=site.branch AND kind='lead' AND token=c->>'key';
 result:='{"state":"verification"}';
 IF FOUND THEN
   PERFORM clinic_require(lead.subject=site.id AND lead.data->>'contact'=contact AND lead.data->>'animal'=btrim(c->>'animal')
    AND lead.data->>'name'=btrim(c->>'name') AND lead.data->>'reason'=btrim(c->>'reason') AND lead.data->>'day'=desired::text
    AND EXISTS(SELECT FROM operation_events x WHERE x.tenant_id=t AND x.branch=site.branch AND x.kind='onlineRequest'
      AND x.subject=lead.id AND x.data->>'shift'=c->>'shift' AND (x.data->>'starts')::timestamptz=(c->>'starts')::timestamptz
      AND x.data->>'species'=species_name),'Request changed. Start again.','P4009','REQUEST_CHANGED');
   RETURN result;
 END IF;
 SELECT * INTO chosen FROM online_slots(t,site.branch,desired) WHERE shift=(c->>'shift')::uuid AND slot=(c->>'starts')::timestamptz;
 PERFORM clinic_require(FOUND,'Select another available time.','P4009','APPT_SLOT_UNAVAILABLE');
 PERFORM clinic_require((SELECT count(*) FROM operation_events WHERE tenant_id=t AND branch=site.branch AND kind='lead'
   AND created>now()-interval '1 hour' AND lower(data->>'contact')=contact)<3,'Contact the clinic for assistance.','P4009','REQUEST_LIMIT');
 PERFORM operation_public_v34(t,digest,c||jsonb_build_object('action','request','contact',contact),trace);
 SELECT * INTO STRICT lead FROM operation_events WHERE tenant_id=t AND branch=site.branch AND kind='lead' AND token=c->>'key';
 PERFORM operation_log(t,site.branch,site.actor,'onlineRequest',lead.id,site.id,jsonb_build_object('shift',chosen.shift,'starts',chosen.slot,
  'provider',chosen.provider,'minutes',chosen.minutes,'doctor',chosen.doctor,'species',species_name),lead.id::text);
 RETURN result;
END $$;
