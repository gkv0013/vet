-- Do not reassign historical visits, payments or signed records when linking duplicates.
-- Link an alias to a canonical chart and resolve the pair in read projections.
CREATE FUNCTION operation_link_patient(t uuid,b uuid,u uuid,c jsonb) RETURNS uuid LANGUAGE plpgsql AS $$
DECLARE p uuid:=(c->>'patient')::uuid; dest uuid:=(c->>'other')::uuid; entry uuid;
BEGIN
 PERFORM operation_require(b=t AND EXISTS(SELECT FROM app_users WHERE tenant_id=t AND id=u AND desk_branch IS NULL)
  AND EXISTS(SELECT FROM animals a JOIN animals z ON z.owner_id=a.owner_id AND z.tenant_id=t
   WHERE a.tenant_id=t AND a.id=p AND z.id=dest AND lower(a.species)=lower(z.species) AND p<>dest
   AND (a.microchip='' OR z.microchip='' OR a.microchip=z.microchip))
  AND NOT EXISTS(SELECT FROM operation_events WHERE tenant_id=t AND kind='alias' AND (subject IN (p,dest) OR link=p))
  AND NOT EXISTS(SELECT FROM admissions WHERE tenant_id=t AND animal_id=p AND discharged_at IS NULL),
  'Use the home clinic and two compatible charts with the same owner. Resolve active stays or links first.');
 entry:=operation_new(t,u,'duplicate',jsonb_build_object('patient',p,'other',dest,'name',c->>'reference'));
 PERFORM hospital_command(t,u,'duplicate',jsonb_build_object('id',entry,'version',1,'move','linked'));
 RETURN operation_log(t,b,u,'alias',p,dest,jsonb_build_object('review',entry),p::text);
END $$;

CREATE FUNCTION operation_intake(t uuid,b uuid,u uuid,c jsonb) RETURNS uuid LANGUAGE plpgsql AS $$
DECLARE row_data jsonb; pet uuid; client uuid; batch uuid:=gen_random_uuid(); external text; input_phone text; owner_name text;
BEGIN
 PERFORM operation_require(b=t AND EXISTS(SELECT FROM app_users WHERE tenant_id=t AND id=u AND desk_branch IS NULL)
   AND jsonb_array_length(c->'lines') BETWEEN 1 AND 100,'Import up to 100 records at the home clinic.');
 FOR row_data IN SELECT value FROM jsonb_array_elements(c->'lines') LOOP
  external:=lower(btrim(row_data->>'key')); input_phone:=btrim(row_data->>'phone'); owner_name:=btrim(row_data->>'owner');
  PERFORM operation_require(length(external) BETWEEN 1 AND 64 AND length(owner_name) BETWEEN 1 AND 120
   AND input_phone ~ '^[+0-9 ()-]{5,32}$' AND length(btrim(row_data->>'animal')) BETWEEN 1 AND 100
   AND length(btrim(row_data->>'species')) BETWEEN 1 AND 80,'Check external ID, owner, phone, animal and species.');
  SELECT id INTO client FROM owners WHERE tenant_id=t AND owners.phone=input_phone AND lower(name)=lower(owner_name) LIMIT 1;
  IF client IS NULL THEN
   INSERT INTO owners(tenant_id,id,name,phone) VALUES(t,gen_random_uuid(),owner_name,input_phone) RETURNING id INTO client;
  ELSE
   PERFORM operation_require((SELECT count(*) FROM owners x WHERE x.tenant_id=t AND x.phone=input_phone AND lower(x.name)=lower(owner_name))=1,
     'Resolve ambiguous owner records before importing.');
  END IF;
  PERFORM operation_require(NOT EXISTS(SELECT FROM animals a WHERE a.tenant_id=t AND a.owner_id=client AND lower(a.name)=lower(btrim(row_data->>'animal'))
    AND lower(a.species)=lower(btrim(row_data->>'species'))),'Review the possible duplicate before importing.');
  INSERT INTO animals(tenant_id,id,owner_id,name,species) VALUES(t,gen_random_uuid(),client,btrim(row_data->>'animal'),btrim(row_data->>'species')) RETURNING id INTO pet;
  PERFORM operation_log(t,b,u,'intake',pet,client,jsonb_build_object('batch',batch),external);
 END LOOP;
 RETURN batch;
END $$;

-- Configurable text prompts are data only. Save answers against the exact
-- template revision and send the generated draft through normal sign-off.
CREATE FUNCTION operation_care(t uuid,b uuid,u uuid,c jsonb) RETURNS uuid LANGUAGE plpgsql AS $$
DECLARE k text:=c->>'action'; p uuid:=(c->>'patient')::uuid; ref text:=btrim(c->>'reference'); body text:=btrim(c->>'body');
 doc uuid:=(c->>'provider')::uuid; e clinic_entries; prompts jsonb; note uuid; report uuid; form operation_events;
BEGIN
 IF k='form' THEN
  SELECT jsonb_agg(btrim(q) ORDER BY i) INTO prompts FROM unnest(string_to_array(body,E'\n')) WITH ORDINALITY z(q,i) WHERE btrim(q)<>'';
  PERFORM operation_require(length(ref) BETWEEN 1 AND 100 AND jsonb_array_length(prompts) BETWEEN 1 AND 15
   AND (SELECT count(DISTINCT lower(q))=count(*) AND max(length(q))<=100 FROM jsonb_array_elements_text(prompts) q),'Enter 1 to 15 different prompts, one per line.');
  RETURN operation_log(t,b,u,k,NULL,NULL,jsonb_build_object('name',ref,'prompts',prompts));
 END IF;
 PERFORM operation_require(operation_patient(t,b,u,p),'Choose a patient at this site.');
 IF k='note' THEN
  SELECT * INTO form FROM operation_events WHERE tenant_id=t AND branch=b AND kind='form' AND id=(c->>'form')::uuid;
  PERFORM operation_require(FOUND AND EXISTS(SELECT FROM app_users WHERE tenant_id=t AND active AND id=doc AND role='vet'
    AND (desk_branch IS NULL OR desk_branch=b)) AND jsonb_array_length(c->'answers')=jsonb_array_length(form.data->'prompts')
    AND NOT EXISTS(SELECT FROM jsonb_array_elements(c->'answers') a WHERE jsonb_typeof(a)<>'string' OR length(btrim(a#>>'{}')) NOT BETWEEN 1 AND 1000),
    'Answer each question and choose a clinician.');
  SELECT string_agg(prompt||E'\n'||btrim(c->'answers'->>(i::int-1)),E'\n\n' ORDER BY i) INTO body
   FROM jsonb_array_elements_text(form.data->'prompts') WITH ORDINALITY z(prompt,i);
  note:=operation_new(t,u,'encounter',jsonb_build_object('patient',p,'provider',doc,'branch',b,'name',ref,'body',body));
  PERFORM operation_log(t,b,u,k,p,note,jsonb_build_object('form',form.id,'answers',c->'answers'));
  RETURN note;
 END IF;
 SELECT * INTO e FROM clinic_entries WHERE tenant_id=t AND branch=b AND patient=p AND id=(c->>'record')::uuid
  AND kind IN ('encounter','lab','imaging','result') FOR UPDATE;
 PERFORM clinic_require(FOUND AND e.version=(c->>'version')::bigint,'Refresh the patient record.','P4009','VERSION_CONFLICT');
 IF k='sign' THEN
  PERFORM operation_require(e.kind IN ('encounter','result'),'Only clinical notes and reports can be signed.');
  PERFORM hospital_command(t,u,e.kind,jsonb_build_object('id',e.id,'version',e.version,'move','signed'));
  RETURN e.id;
 ELSIF k='result' THEN
  PERFORM operation_require(e.kind IN ('lab','imaging') AND e.state IN ('processing','acquired'),'Choose a pending accession.');
  report:=operation_new(t,u,'result',jsonb_build_object('ref',e.id,'name',ref,'body',body));
  PERFORM operation_log(t,b,u,k,e.id,report,jsonb_build_object('reference',ref),lower(ref));
  RETURN report;
 END IF;
 PERFORM operation_require(k='comment' AND length(body) BETWEEN 1 AND 4000,'Enter a chart comment.');
 RETURN operation_log(t,b,u,k,p,e.id,jsonb_build_object('body',body));
END $$;

-- Each publish creates an opaque capability. The latest publication wins.
-- Its digest is never projected in the public site or the staff event feed.
-- A typed owner response supplies evidence for the existing veterinary
-- verification step. No link can verify consent, post a fee or authorize care.
CREATE FUNCTION operation_invite(t uuid,b uuid,u uuid,c jsonb) RETURNS uuid LANGUAGE plpgsql AS $$
DECLARE p uuid:=(c->>'patient')::uuid; client uuid; link_id uuid; digest text:=current_setting('app.site_digest',true);
 scope_text text:=btrim(c->>'reference'); discussion text:=btrim(c->>'body'); evidence text:=btrim(c->>'authority');
BEGIN
 PERFORM operation_require(operation_patient(t,b,u,p),'Select a patient at this branch.');
 IF c->>'action'='cancelConsent' THEN
  SELECT id INTO link_id FROM operation_events WHERE tenant_id=t AND branch=b AND kind='consentLink' AND subject=p ORDER BY created DESC,id DESC LIMIT 1;
  PERFORM operation_require(FOUND AND NOT EXISTS(SELECT FROM operation_events WHERE tenant_id=t AND branch=b AND kind='consentAnswer' AND subject=link_id),
   'No open invitation. Use the consent register to withdraw a verified decision.');
  RETURN operation_log(t,b,u,'consentAnswer',link_id,NULL,'{"status":"cancelled"}',link_id::text);
 END IF;
 SELECT owner_id INTO client FROM animals WHERE tenant_id=t AND id=p;
 PERFORM operation_require(length(scope_text) BETWEEN 1 AND 120 AND length(discussion) BETWEEN 1 AND 3000 AND length(evidence) BETWEEN 1 AND 160
  AND length(digest)=64,'Record the treatment scope, discussion and evidence of decision authority.');
 RETURN operation_log(t,b,u,'consentLink',p,client,jsonb_build_object('scope',scope_text,'discussion',discussion,'authority',evidence,
   'expires',now()+interval '24 hours'),digest);
END $$;

CREATE FUNCTION operation_decide(t uuid,digest text,c jsonb,trace uuid) RETURNS jsonb LANGUAGE plpgsql AS $$
DECLARE invite operation_events; decision text:=c->>'decision'; signer text:=btrim(c->>'signer'); doc uuid:=gen_random_uuid(); snapshot jsonb;
BEGIN
 IF c->>'action'='decide' THEN PERFORM clinic_lock(t); END IF;
 SELECT z.* INTO invite FROM operation_events z JOIN animals a ON a.tenant_id=t AND a.id=z.subject AND a.owner_id=z.link
  JOIN app_users x ON x.tenant_id=t AND x.id=z.actor AND x.active AND x.role='vet' AND (x.desk_branch IS NULL OR x.desk_branch=z.branch)
  WHERE z.tenant_id=t AND z.kind='consentLink' AND z.token=digest AND (z.data->>'expires')::timestamptz>clock_timestamp()
   AND NOT EXISTS(SELECT FROM operation_events y WHERE y.tenant_id=t AND y.branch=z.branch AND y.kind='consentAnswer' AND y.subject=z.id)
   AND NOT EXISTS(SELECT FROM operation_events y WHERE y.tenant_id=t AND y.branch=z.branch AND y.kind='consentLink' AND y.subject=z.subject
     AND (y.created,y.id)>(z.created,z.id))
   AND NOT EXISTS(SELECT FROM clinic_entries e WHERE e.tenant_id=t AND e.patient=z.subject AND e.kind='ownership' AND e.state='transferred' AND e.updated>=z.created);
 PERFORM clinic_require(FOUND,'Invitation unavailable.','P4004','NOT_FOUND');
 IF c->>'action'='page' THEN
  RETURN jsonb_build_object('type','decision','name',invite.data->>'scope','body',invite.data->>'discussion','expires',invite.data->>'expires');
 END IF;
 PERFORM operation_require(c->>'action'='decide' AND decision IN ('authorized','declined') AND c->'confirm'='true'
  AND length(signer) BETWEEN 2 AND 100,'Check your name and confirm the decision.');
 snapshot:=jsonb_build_object('patient_id',invite.subject,'decision_maker_client_id',invite.link,
  'authority_evidence',invite.data->>'authority','scope',invite.data->>'scope','discussion',invite.data->>'discussion',
  'decisions',decision,'decided_at',now(),'signature_evidence','Typed response by '||signer||' · '||invite.id);
 INSERT INTO module_records(id,tenant_id,module_id,title,status,data) VALUES(doc,t,'consents',invite.data->>'scope',decision,snapshot);
 PERFORM operation_log(t,invite.branch,invite.actor,'consentAnswer',invite.id,doc,jsonb_build_object('status',decision,'snapshot',snapshot),invite.id::text);
 INSERT INTO audit_events(tenant_id,actor,action,entity_type,entity_id,summary,request_id)
  VALUES(t,'Owner decision link','consent.response','consents',doc::text,'Owner response awaiting veterinary review',trace);
 INSERT INTO outbox(tenant_id,event_type,payload) VALUES(t,'consent.response',jsonb_build_object('id',doc));
 RETURN jsonb_build_object('state',decision);
END $$;

CREATE FUNCTION operation_public(t uuid,digest text,c jsonb,trace uuid) RETURNS jsonb LANGUAGE plpgsql AS $$
DECLARE site operation_events; req uuid; contact text:=btrim(c->>'contact'); name_in text:=btrim(c->>'name');
 pet text:=btrim(c->>'animal'); purpose text:=btrim(c->>'reason'); desired date:=(c->>'day')::date; local_day date;
BEGIN
 IF c->>'action' IN ('page','decide') AND EXISTS(SELECT FROM operation_events WHERE tenant_id=t AND kind='consentLink' AND token=digest) THEN
  RETURN operation_decide(t,digest,c,trace);
 END IF;
 IF c->>'action'='request' THEN PERFORM clinic_lock(t); END IF;
 SELECT * INTO site FROM operation_events x WHERE x.tenant_id=t AND x.kind='site' AND x.token=digest
  AND NOT EXISTS(SELECT FROM operation_events n WHERE n.tenant_id=t AND n.branch=x.branch AND n.kind='site' AND (n.created,n.id)>(x.created,x.id));
 PERFORM clinic_require(FOUND AND site.data->>'state'='published','Page unavailable.','P4004','NOT_FOUND');
 local_day:=(now() AT TIME ZONE desk_zone(t,site.branch))::date;
 IF c->>'action'='page' THEN RETURN site.data||jsonb_build_object('day',local_day); END IF;
 PERFORM operation_require(c->>'action'='request' AND c->'consent'='true' AND length(name_in) BETWEEN 1 AND 100
  AND length(contact) BETWEEN 5 AND 160 AND length(pet) BETWEEN 1 AND 100 AND length(purpose) BETWEEN 1 AND 400
  AND desired BETWEEN local_day AND local_day+120 AND c->>'key' ~ '^[0-9a-f-]{36}$','Check request and permission to contact you.');
 SELECT id INTO req FROM operation_events WHERE tenant_id=t AND branch=site.branch AND kind='lead' AND token=c->>'key';
 IF FOUND THEN RETURN '{"state":"requested"}'; END IF;
 PERFORM clinic_require((SELECT count(*) FROM operation_events WHERE tenant_id=t AND branch=site.branch AND kind='lead'
  AND created>now()-interval '1 hour')<100,'Please contact the clinic directly.','P4009','REQUEST_LIMIT');
 req:=operation_log(t,site.branch,site.actor,'lead',site.id,NULL,jsonb_build_object('name',name_in,'contact',contact,'animal',pet,
    'reason',purpose,'day',desired,'consent',true),c->>'key');
 INSERT INTO audit_events(tenant_id,actor,action,entity_type,entity_id,summary,request_id)
  VALUES(t,'Public intake','booking.request','lead',req::text,'New appointment request',trace);
 INSERT INTO outbox(tenant_id,event_type,payload) VALUES(t,'booking.request',jsonb_build_object('id',req));
 RETURN '{"state":"requested"}';
END $$;

CREATE FUNCTION operation_crm(t uuid,b uuid,u uuid,c jsonb) RETURNS uuid LANGUAGE plpgsql AS $$
DECLARE k text:=c->>'action'; p uuid:=(c->>'patient')::uuid; ref text:=btrim(c->>'reference'); body text:=btrim(c->>'body');
 lead operation_events; visit uuid; doc uuid:=(c->>'provider')::uuid; start_at timestamptz; channel text:=c->>'method';
BEGIN
 IF k IN ('publish','unpublish') THEN
  PERFORM operation_require(k='unpublish' OR (length(ref) BETWEEN 1 AND 100 AND length(body) BETWEEN 1 AND 1500 AND
   length(current_setting('app.site_digest',true))=64),'Enter your clinic name and public information.');
  RETURN operation_log(t,b,u,'site',NULL,NULL,CASE WHEN k='publish' THEN jsonb_build_object('state','published','name',ref,'body',body)
    ELSE '{"state":"closed"}' END,CASE WHEN k='publish' THEN current_setting('app.site_digest',true) END);
 ELSIF k IN ('follow','closeLead','book') THEN
  SELECT * INTO lead FROM operation_events WHERE tenant_id=t AND branch=b AND kind='lead' AND id=(c->>'lead')::uuid;
  PERFORM clinic_require(FOUND AND NOT EXISTS(SELECT FROM operation_events WHERE tenant_id=t AND branch=b AND kind='resolved' AND subject=lead.id),
   'Refresh the request list.','P4009','LEAD_CLOSED');
  IF k='follow' THEN
   PERFORM operation_require(length(body) BETWEEN 1 AND 1000 AND isfinite((c->>'period')::date),'Enter follow-up date and contact note.');
   RETURN operation_log(t,b,u,k,lead.id,NULL,jsonb_build_object('note',body,'due',c->>'period'));
  ELSIF k='book' THEN
   start_at:=(c->>'start')::timestamptz;
   PERFORM operation_require(operation_patient(t,b,u,p) AND EXISTS(SELECT FROM app_users WHERE tenant_id=t AND id=doc
     AND role='vet' AND active AND (desk_branch IS NULL OR desk_branch=b)) AND start_at>now()
     AND (c->>'minutes')::int BETWEEN 1 AND 480 AND length(ref) BETWEEN 1 AND 120 AND c->'verified'='true',
     'Verify the owner, patient, service, clinician and appointment time.');
   visit:=gen_random_uuid();
   INSERT INTO module_records(id,tenant_id,module_id,title,status,data) VALUES(visit,t,'appointments',ref,'confirmed',
    jsonb_build_object('branch_id',b,'patient_id',p,'clinician_id',doc,'starts_at',start_at,'duration_minutes',(c->>'minutes')::int,
      'service',ref,'booking_channel','Owner portal'));
   IF channel IS NOT NULL THEN PERFORM appointment_reminder(t,u,(SELECT x FROM module_records x WHERE id=visit),c->>'authority',channel); END IF;
  ELSE
   PERFORM operation_require(length(ref) BETWEEN 1 AND 200,'Record why this lead was closed.');
  END IF;
  RETURN operation_log(t,b,u,'resolved',lead.id,visit,jsonb_build_object('outcome',k,'reference',ref),lead.id::text);
 END IF;
 PERFORM operation_require(operation_patient(t,b,u,p) AND length(ref) BETWEEN 1 AND 160 AND k IN ('subscribe','unsubscribe')
  AND (k='unsubscribe' OR (channel IN ('Email','SMS','WhatsApp') AND length(body) BETWEEN 1 AND 500 AND (c->>'days')::int BETWEEN 1 AND 90)),
  'Enter consent, channel, reminder and delay.');
 IF k='unsubscribe' THEN
  UPDATE clinic_entries SET state='cancelled' WHERE tenant_id=t AND branch=b AND kind='message' AND patient=p
   AND state IN ('queued','failed') AND detail?'autoRule';
 END IF;
 RETURN operation_log(t,b,u,'reminder',p,(SELECT owner_id FROM animals WHERE id=p AND tenant_id=t),
  jsonb_build_object('state',k,'authority',ref,'method',channel,'text',body,'days',c->>'days'));
END $$;

CREATE FUNCTION operation_remind() RETURNS trigger LANGUAGE plpgsql AS $$
DECLARE rule operation_events;
BEGIN
 SELECT * INTO rule FROM operation_events WHERE tenant_id=NEW.tenant_id AND branch=NEW.branch AND kind='reminder'
  AND subject=NEW.patient ORDER BY created DESC,id DESC LIMIT 1;
 IF FOUND AND rule.data->>'state'='subscribe' AND rule.link=(SELECT owner_id FROM animals WHERE id=NEW.patient AND tenant_id=NEW.tenant_id) THEN
  INSERT INTO clinic_entries(tenant_id,branch,actor,kind,state,label,patient,starts,currency,detail)
   VALUES(NEW.tenant_id,NEW.branch,rule.actor,'message','queued','Visit follow-up',NEW.patient,
    now()+make_interval(days=>(rule.data->>'days')::int),NEW.currency,
    jsonb_build_object('autoRule',rule.id,'source',NEW.id,'method',rule.data->>'method','authority',rule.data->>'authority','body',rule.data->>'text'));
 END IF;
 RETURN NEW;
END $$;
CREATE TRIGGER follow_after_sign AFTER UPDATE OF state ON clinic_entries FOR EACH ROW
 WHEN (NEW.kind='encounter' AND NEW.state='signed' AND OLD.state='draft') EXECUTE FUNCTION operation_remind();
