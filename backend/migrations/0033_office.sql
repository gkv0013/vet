-- Use the audited branch log for versioned rules and decisions. A rule applies
-- only to new drafts. Replacing a rule cannot remove an existing approval.
CREATE INDEX office_pending ON operation_events(tenant_id,branch,kind,created DESC,id);
CREATE INDEX office_report ON clinic_entries(tenant_id,branch,created,kind);

CREATE FUNCTION office_gate() RETURNS trigger LANGUAGE plpgsql AS $$
DECLARE rule operation_events; approved int; reviewers uuid[];
BEGIN
 IF TG_OP='INSERT' THEN
  SELECT * INTO rule FROM operation_events WHERE tenant_id=NEW.tenant_id AND branch=NEW.branch AND kind='approvalRule'
    AND data->>'workflow'=NEW.kind ORDER BY created DESC,id DESC LIMIT 1;
  IF FOUND AND rule.data->>'enabled'='true' AND NEW.amount>=(rule.data->>'threshold')::numeric THEN
   SELECT array_agg(v::uuid ORDER BY n) INTO reviewers FROM jsonb_array_elements_text(rule.data->'reviewers')
    WITH ORDINALITY a(v,n) WHERE v::uuid<>NEW.actor;
   PERFORM operation_require(cardinality(reviewers)>=1,'This rule requires a reviewer other than the creator. Configure another reviewer.');
   PERFORM operation_log(NEW.tenant_id,NEW.branch,NEW.actor,'approvalCase',NEW.id,rule.id,
    jsonb_build_object('reviewers',reviewers,'amount',NEW.amount,'version',NEW.version,'workflow',NEW.kind),NEW.id::text);
  END IF;
 ELSE
  SELECT * INTO rule FROM operation_events WHERE tenant_id=NEW.tenant_id AND branch=NEW.branch AND kind='approvalCase' AND subject=NEW.id;
  IF FOUND THEN
   SELECT count(*) INTO approved FROM operation_events WHERE tenant_id=NEW.tenant_id AND branch=NEW.branch
    AND kind='approvalVote' AND subject=rule.id AND data->>'decision'='approve';
   PERFORM clinic_require(approved=jsonb_array_length(rule.data->'reviewers') AND NEW.amount=(rule.data->>'amount')::numeric
    AND OLD.version=(rule.data->>'version')::bigint AND NEW.detail=OLD.detail,
    'Complete the independent reviews on the original draft before posting.','P4009','REVIEW_REQUIRED');
  END IF;
 END IF;
 RETURN NEW;
END $$;

CREATE TRIGGER office_route AFTER INSERT ON clinic_entries FOR EACH ROW
 WHEN (NEW.kind IN ('purchase','expense','payroll') AND NEW.state='draft') EXECUTE FUNCTION office_gate();
CREATE TRIGGER office_verify BEFORE UPDATE ON clinic_entries FOR EACH ROW
 WHEN (OLD.kind IN ('purchase','expense','payroll') AND OLD.state='draft' AND NEW.state IN ('posted','approved'))
 EXECUTE FUNCTION office_gate();

CREATE VIEW office_reviews WITH (security_invoker=true) AS
 SELECT x.tenant_id,x.branch,x.id,x.subject,e.label,e.kind,e.amount,e.currency,e.actor creator,e.state,x.created,
  jsonb_array_length(x.data->'reviewers') levels,v.total step,v.rejected,
  (x.data->'reviewers'->>v.total)::uuid reviewer,x.data->'reviewers' reviewers,
  CASE WHEN v.rejected THEN 'rejected' WHEN e.state='cancelled' THEN 'cancelled'
   WHEN v.total=jsonb_array_length(x.data->'reviewers') THEN 'approved' ELSE 'pending' END status
 FROM operation_events x JOIN clinic_entries e ON e.tenant_id=x.tenant_id AND e.branch=x.branch AND e.id=x.subject
 CROSS JOIN LATERAL (SELECT count(*)::int total,bool_or(y.data->>'decision'='reject') rejected FROM operation_events y
   WHERE y.tenant_id=x.tenant_id AND y.branch=x.branch AND y.kind='approvalVote' AND y.subject=x.id) v
 WHERE x.kind='approvalCase';

CREATE FUNCTION office_review(t uuid,b uuid,u uuid,c jsonb) RETURNS uuid LANGUAGE plpgsql AS $$
DECLARE r text:=desk_guard(t,b,u); k text:=c->>'workflow'; reviewers jsonb:=c->'reviewers'; ticket office_reviews;
 decision text:=c->>'decision'; reason text:=btrim(c->>'reason'); enabled boolean:=(c->>'enabled')::boolean;
BEGIN
 IF c->>'action'='rule' THEN
  PERFORM clinic_require(r='admin','Administrator required.','P4003','RULE_DENIED');
  PERFORM operation_require(k IN ('purchase','expense','payroll') AND enabled IS NOT NULL,'Choose a supported workflow.');
  IF enabled THEN
   PERFORM operation_require(jsonb_array_length(reviewers) BETWEEN 1 AND 5 AND (c->>'threshold')::numeric BETWEEN 0 AND 999999999999
    AND (SELECT count(*) FROM app_users a WHERE a.tenant_id=t AND a.active AND (a.desk_branch IS NULL OR a.desk_branch=b)
    AND (a.role='admin' OR (k='purchase' AND a.role='inventory') OR (k='expense' AND a.role='billing'))
    AND a.id::text IN (SELECT jsonb_array_elements_text(reviewers)))=jsonb_array_length(reviewers),
    'Select up to five distinct eligible reviewers for this branch.');
  END IF;
  RETURN operation_log(t,b,u,'approvalRule',NULL,NULL,jsonb_build_object('workflow',k,'enabled',enabled,
    'threshold',CASE WHEN enabled THEN (c->>'threshold')::numeric END,'reviewers',CASE WHEN enabled THEN reviewers END));
 END IF;
 SELECT * INTO ticket FROM office_reviews WHERE tenant_id=t AND branch=b AND id=(c->>'ticket')::uuid;
 PERFORM clinic_require(FOUND AND ticket.status='pending' AND ticket.state='draft' AND ticket.step=(c->>'step')::int,
   'This review changed. Refresh.','P4009','STALE_REVIEW');
 PERFORM clinic_require(ticket.reviewer=u AND ticket.creator<>u AND (r='admin' OR
  (ticket.kind='purchase' AND r='inventory') OR (ticket.kind='expense' AND r='billing')),'Review assigned to another user.','P4003','REVIEW_DENIED');
 PERFORM operation_require(decision IN ('approve','reject') AND length(reason) BETWEEN 2 AND 400,'Record a decision and reason.');
 RETURN operation_log(t,b,u,'approvalVote',ticket.id,ticket.subject,jsonb_build_object('step',ticket.step,'decision',decision,'reason',reason),
  ticket.id||'/'||ticket.step);
END $$;

-- Sales campaigns require purpose-specific opt-in. A follow-up reminder does
-- not give permission for promotional contact. Ownership changes invalidate it.
CREATE VIEW office_audience WITH(security_invoker=true) AS
 SELECT z.*,a.name,a.species FROM (
  SELECT DISTINCT ON (tenant_id,branch,subject) tenant_id,branch,id,subject,link,data,created
  FROM operation_events WHERE kind='campaignPermission' ORDER BY tenant_id,branch,subject,created DESC,id DESC
 ) z JOIN animals a ON a.tenant_id=z.tenant_id AND a.id=z.subject AND a.owner_id=z.link
 WHERE z.data->>'enabled'='true' AND NOT EXISTS(SELECT FROM clinic_entries x WHERE x.tenant_id=z.tenant_id AND x.patient=z.subject
  AND x.kind='ownership' AND x.state='transferred' AND x.updated>=z.created);

CREATE FUNCTION office_campaign(t uuid,b uuid,u uuid,c jsonb) RETURNS uuid LANGUAGE plpgsql AS $$
DECLARE p uuid:=(c->>'patient')::uuid; ref text:=btrim(c->>'reference'); enabled boolean:=(c->>'enabled')::boolean;
 campaign uuid; msg uuid; dest record; sent int:=0; channel text:=c->>'channel'; label_in text:=btrim(c->>'name');
BEGIN
 PERFORM clinic_require(desk_guard(t,b,u) IN ('admin','reception'),'Access denied.','P4003','CAMPAIGN_DENIED');
 IF c->>'action'='permission' THEN
  PERFORM operation_require(operation_patient(t,b,u,p) AND length(ref) BETWEEN 2 AND 160 AND enabled IS NOT NULL
   AND (NOT enabled OR channel IN ('SMS','Email','WhatsApp')),'Check patient, permission evidence and channel.');
  UPDATE clinic_entries SET state='cancelled' WHERE tenant_id=t AND branch=b AND kind='message' AND patient=p
    AND state IN ('queued','failed') AND detail?'campaignId';
  RETURN operation_log(t,b,u,'campaignPermission',p,(SELECT owner_id FROM animals WHERE tenant_id=t AND id=p),
   jsonb_build_object('enabled',enabled,'evidence',ref,'channel',channel));
 END IF;
 PERFORM operation_require(length(label_in) BETWEEN 1 AND 100 AND length(btrim(c->>'body')) BETWEEN 1 AND 600
   AND jsonb_array_length(c->'recipients') BETWEEN 1 AND 100 AND channel IN ('SMS','Email','WhatsApp')
   AND (c->>'start')::timestamptz BETWEEN now()-interval '5 minutes' AND now()+interval '90 days','Choose up to 100 consenting recipients and a send time.');
 campaign:=operation_log(t,b,u,'campaignBatch',NULL,NULL,jsonb_build_object('name',label_in,'channel',channel,
   'count',jsonb_array_length(c->'recipients'),'start',c->>'start'),lower(label_in));
 FOR dest IN SELECT * FROM office_audience WHERE tenant_id=t AND branch=b AND data->>'channel'=channel
    AND id::text IN (SELECT jsonb_array_elements_text(c->'recipients')) ORDER BY id LOOP
  PERFORM operation_require(operation_patient(t,b,u,dest.subject),'Patient unavailable at this site.');
  INSERT INTO clinic_entries(tenant_id,branch,actor,kind,state,label,patient,starts,currency,detail)
   VALUES(t,b,u,'message','queued',label_in,dest.subject,(c->>'start')::timestamptz,clinic_currency(t,b),
   jsonb_build_object('campaignId',campaign,'permission',dest.id,'authority',dest.data->>'evidence','method',channel,'body',btrim(c->>'body')))
   RETURNING id INTO msg;
  PERFORM operation_log(t,b,u,'campaignMember',campaign,msg,'{}',campaign||'/'||dest.link);
  sent:=sent+1;
 END LOOP;
 PERFORM clinic_require(sent=jsonb_array_length(c->'recipients'),'Consent changed. Refresh recipients.','P4009','PERMISSION_CHANGED');
 RETURN campaign;
END $$;

CREATE FUNCTION office_pipeline(t uuid,b uuid,u uuid,c jsonb) RETURNS uuid LANGUAGE plpgsql AS $$
DECLARE prior uuid; inquiry uuid:=(c->>'lead')::uuid; assigned uuid:=(c->>'assigned')::uuid; stage text:=c->>'stage';
BEGIN
 PERFORM clinic_require(desk_guard(t,b,u) IN ('admin','reception','vet','nurse'),'Access denied.','P4003','LEAD_DENIED');
 SELECT id INTO prior FROM operation_events WHERE tenant_id=t AND branch=b AND kind='leadStage' AND subject=inquiry ORDER BY created DESC,id DESC LIMIT 1;
 PERFORM clinic_require(prior IS NOT DISTINCT FROM (c->>'previous')::uuid AND EXISTS(
  SELECT FROM operation_events WHERE tenant_id=t AND branch=b AND kind='lead' AND id=inquiry) AND NOT EXISTS(
  SELECT FROM operation_events WHERE tenant_id=t AND branch=b AND kind='resolved' AND subject=inquiry),'Request already changed.','P4009','LEAD_CHANGED');
 PERFORM operation_require(stage IN ('new','contacted','qualified','waiting') AND length(btrim(c->>'note')) BETWEEN 1 AND 500
  AND isfinite((c->>'due')::date) AND EXISTS(SELECT FROM app_users WHERE tenant_id=t AND id=assigned AND active
  AND (desk_branch IS NULL OR desk_branch=b) AND role IN ('admin','reception','vet','nurse')),'Choose an active assignee, next contact and note.');
 RETURN operation_log(t,b,u,'leadStage',inquiry,assigned,jsonb_build_object('stage',stage,'note',btrim(c->>'note'),'due',(c->>'due')::date));
END $$;

-- Portal scope is a single verified animal and branch. Raw chart notes,
-- unreviewed results and bearer tokens never enter the public response.
CREATE FUNCTION office_access(t uuid,b uuid,u uuid,c jsonb) RETURNS jsonb LANGUAGE plpgsql AS $$
DECLARE p uuid:=(c->>'patient')::uuid; digest text:=current_setting('app.portal_digest',true); info jsonb;
 owner_ref uuid; event_id uuid; visit uuid:=(c->>'visit')::uuid; evidence text:=btrim(c->>'evidence');
BEGIN
 PERFORM clinic_require(desk_guard(t,b,u) IN ('admin','vet','reception','nurse') AND operation_patient(t,b,u,p),
  'Access denied.','P4003','PATIENT_FORBIDDEN');
 SELECT owner_id INTO STRICT owner_ref FROM animals WHERE tenant_id=t AND id=p;
 IF c->>'action'='revokePortal' THEN
  DELETE FROM booking_access WHERE tenant_id=t AND branch=b AND patient=p AND token_hash IN
   (SELECT token FROM operation_events WHERE tenant_id=t AND branch=b AND kind='portal' AND subject=p);
  PERFORM operation_require(FOUND,'No active portal for this patient.');
  event_id:=operation_log(t,b,u,'revokePortal',p,owner_ref,'{}');
  RETURN jsonb_build_object('id',event_id);
 END IF;
 PERFORM operation_require(length(evidence) BETWEEN 2 AND 160 AND length(digest)=64 AND (visit IS NULL OR EXISTS(
   SELECT FROM module_records WHERE tenant_id=t AND id=visit AND data->>'branch_id'=b::text
   AND data->>'patient_id'=p::text AND module_id='appointments')),'Verify the owner and appointment.');
 PERFORM clinic_require(NOT EXISTS(SELECT FROM booking_access WHERE tenant_id=t AND patient=p AND branch<>b
   AND expires>now() AND used_hash IS NULL),'Active access at another branch.','P4009','ACTIVE_PORTAL');
 info:=manage_booking(t,u,p,jsonb_strip_nulls(jsonb_build_object('action','issue','branch',b,'visitId',visit,'version',c->'version')),digest);
 event_id:=operation_log(t,b,u,'portal',p,owner_ref,jsonb_build_object('expires',info->'expires','evidence',evidence),digest);
 RETURN jsonb_build_object('id',event_id,'expires',info->'expires');
END $$;

ALTER FUNCTION operation_public(uuid,text,jsonb,uuid) RENAME TO operation_public_v29;
CREATE FUNCTION operation_public(t uuid,digest text,c jsonb,trace uuid) RETURNS jsonb LANGUAGE plpgsql AS $$
DECLARE g booking_access; pet text; cutoff timestamptz;
BEGIN
 IF c->>'action'<>'page' OR NOT EXISTS(SELECT FROM operation_events WHERE tenant_id=t AND kind='portal' AND token=digest) THEN
  RETURN operation_public_v29(t,digest,c,trace);
 END IF;
 SELECT z.* INTO g FROM booking_access z JOIN app_users u ON u.tenant_id=t AND u.id=z.issuer AND u.active
  AND (u.desk_branch IS NULL OR u.desk_branch=z.branch) AND u.role IN ('vet','nurse','admin','reception')
  JOIN animals a ON a.tenant_id=t AND a.id=z.patient AND a.owner_id=z.owner_id
  WHERE z.tenant_id=t AND z.token_hash=digest AND z.expires>now() AND z.used_hash IS NULL;
 PERFORM clinic_require(FOUND,'Access expired.','P4004','NOT_FOUND');
 SELECT name INTO pet FROM animals WHERE id=g.patient AND tenant_id=t;
 SELECT max(updated) INTO cutoff FROM clinic_entries WHERE tenant_id=t AND patient=g.patient AND kind='ownership' AND state='transferred';
 RETURN jsonb_build_object('type','portal','name',pet,'expires',g.expires,'currency',clinic_currency(t,g.branch),
  'zone',desk_zone(t,g.branch),'appointments',coalesce((SELECT jsonb_agg(x ORDER BY x.starts) FROM (
    SELECT data->>'starts_at' starts,data->>'service' service,status FROM module_records WHERE tenant_id=t AND module_id='appointments'
     AND data->>'patient_id'=g.patient::text AND data->>'branch_id'=g.branch::text AND status IN ('confirmed','requested')
     AND (data->>'starts_at')::timestamptz>now() ORDER BY (data->>'starts_at')::timestamptz LIMIT 20) x),'[]'),
  'invoices',coalesce((SELECT jsonb_agg(x ORDER BY x.created DESC) FROM (
    SELECT e.label,e.created,d.owner_due::text due FROM clinic_entries e JOIN desk_balances d ON d.tenant_id=t AND d.id=e.id
    WHERE e.tenant_id=t AND e.branch=g.branch AND e.patient=g.patient AND e.kind='invoice'
     AND e.detail->>'owner'=g.owner_id::text AND e.state IN ('issued','partial','paid') ORDER BY e.created DESC LIMIT 20) x),'[]'),
  'summaries',coalesce((SELECT jsonb_agg(x ORDER BY x.created DESC) FROM (
    SELECT label,created,detail->>'body' summary FROM clinic_entries WHERE tenant_id=t AND branch=g.branch AND patient=g.patient
    AND kind='share' AND state='published' AND ends>now() AND created>=coalesce(cutoff,'-infinity') ORDER BY created DESC LIMIT 10) x),'[]'));
END $$;

CREATE FUNCTION office_report(t uuid,b uuid,u uuid,c jsonb) RETURNS SETOF jsonb LANGUAGE plpgsql STABLE AS $$
DECLARE r text:=desk_guard(t,b,u); mode text:=c->>'dimension'; metric text:=c->>'metric'; lo date:=(c->>'from')::date;
 hi date:=(c->>'to')::date; zone text:=desk_zone(t,b);
BEGIN
 PERFORM operation_require(isfinite(lo) AND isfinite(hi) AND hi-lo BETWEEN 0 AND 366
  AND mode IN ('day','week','month','provider','state','kind') AND metric IN ('count','amount','quantity'),'Check grouping, measure and dates.');
 PERFORM clinic_require(metric<>'amount' OR r IN ('admin','billing'),'Financial access required.','P4003','REPORT_DENIED');
 RETURN QUERY WITH source AS (
  SELECT e.kind,e.state,CASE mode WHEN 'provider' THEN coalesce(a.name,'—') WHEN 'state' THEN e.state
   WHEN 'kind' THEN e.kind ELSE date_trunc(mode,e.created AT TIME ZONE zone)::date::text END bucket,
   CASE metric WHEN 'amount' THEN e.amount WHEN 'quantity' THEN e.quantity ELSE 1 END val
  FROM clinic_entries e LEFT JOIN app_users a ON a.tenant_id=t AND a.id=e.provider
  WHERE e.tenant_id=t AND e.branch=b AND e.created>=lo::timestamp AT TIME ZONE zone AND e.created<(hi+1)::timestamp AT TIME ZONE zone
   AND (coalesce(c->>'kind','')='' OR e.kind=c->>'kind') AND (coalesce(c->>'status','')='' OR e.state=c->>'status')
   AND (r='admin' OR (r='billing' AND e.kind IN ('invoice','payment','refund','deposit','claim','expense'))
    OR (r='inventory' AND e.kind IN ('lot','movement','purchase','dispense','return'))
    OR (r IN ('vet','nurse') AND e.kind IN ('encounter','lab','imaging','prescription','treatment','surgery','result'))
    OR (r='reception' AND e.kind IN ('queue','offer','message')))
 ) SELECT jsonb_build_object('group',bucket,'kind',kind,'status',state,'records',count(*),'value',sum(val),
  'metric',metric,'currency',CASE WHEN metric='amount' THEN clinic_currency(t,b) END)
  FROM source WHERE val IS NOT NULL GROUP BY bucket,kind,state ORDER BY bucket,kind,state;
END $$;

CREATE FUNCTION office_v2_command(t uuid,b uuid,u uuid,c jsonb) RETURNS jsonb LANGUAGE plpgsql AS $$
DECLARE act text:=c->>'action'; out_id uuid; title text:=btrim(c->>'name');
BEGIN
 IF act IN ('rule','vote') THEN out_id:=office_review(t,b,u,c);
 ELSIF act IN ('permission','campaign') THEN out_id:=office_campaign(t,b,u,c);
 ELSIF act='advance' THEN out_id:=office_pipeline(t,b,u,c);
 ELSIF act IN ('portal','revokePortal') THEN RETURN office_access(t,b,u,c);
 ELSIF act='saveReport' THEN
  PERFORM operation_require(length(title) BETWEEN 1 AND 80,'Enter a short report name.');
  PERFORM * FROM office_report(t,b,u,c) LIMIT 1;
  out_id:=operation_log(t,b,u,'savedReport',u,NULL,jsonb_build_object('name',title,'dimension',c->>'dimension','metric',c->>'metric',
   'kind',c->>'kind','status',c->>'status','from',c->>'from','to',c->>'to'));
 ELSE PERFORM operation_require(false,'Choose an action.'); END IF;
 RETURN jsonb_build_object('id',out_id);
END $$;

CREATE FUNCTION office_v2_rows(t uuid,b uuid,u uuid,c jsonb) RETURNS SETOF jsonb LANGUAGE plpgsql STABLE AS $$
DECLARE act text:=c->>'action'; r text:=desk_guard(t,b,u); p uuid:=(c->>'patient')::uuid;
BEGIN
 IF act='reports' THEN
  RETURN QUERY SELECT DISTINCT ON(lower(data->>'name')) data||jsonb_build_object('id',id) FROM operation_events
   WHERE tenant_id=t AND branch=b AND kind='savedReport' AND subject=u ORDER BY lower(data->>'name'),created DESC,id DESC;
 ELSIF act='overview' THEN
  PERFORM operation_require(jsonb_array_length(c->'reports') BETWEEN 1 AND 6,'Select up to six saved reports.');
  RETURN QUERY SELECT jsonb_build_object('id',s.id,'groups',totals.groups,'records',totals.records)
   FROM operation_events s CROSS JOIN LATERAL (
     SELECT count(*) AS groups,coalesce(sum((item->>'records')::bigint),0) AS records
      FROM office_report(t,b,u,s.data) item
   ) totals WHERE s.tenant_id=t AND s.branch=b AND s.kind='savedReport' AND s.subject=u
     AND s.id IN (SELECT value::uuid FROM jsonb_array_elements_text(c->'reports'))
     AND (s.data->>'metric'<>'amount' OR r IN ('admin','billing')) ORDER BY s.id;
 ELSIF act='run' THEN RETURN QUERY SELECT * FROM office_report(t,b,u,c);
 ELSIF act='staff' AND r IN ('admin','reception','vet','nurse') THEN
  RETURN QUERY SELECT jsonb_build_object('id',id,'name',name,'role',role) FROM app_users WHERE tenant_id=t AND active
   AND (desk_branch IS NULL OR desk_branch=b) AND (r='admin' OR role IN ('admin','reception','vet','nurse')) ORDER BY name,id;
 ELSIF act='rules' AND r='admin' THEN
  RETURN QUERY SELECT DISTINCT ON(data->>'workflow') data||jsonb_build_object('date',created) FROM operation_events
   WHERE tenant_id=t AND branch=b AND kind='approvalRule' ORDER BY data->>'workflow',created DESC,id DESC;
 ELSIF act='reviews' AND r IN ('admin','billing','inventory') THEN
  RETURN QUERY SELECT jsonb_build_object('id',x.id,'label',x.label,'workflow',x.kind,'amount',x.amount,'currency',x.currency,
   'step',x.step,'levels',x.levels,'status',x.status,'assigned',a.name,'mine',x.reviewer=u AND x.status='pending',
   'decisions',(SELECT string_agg(s.name||' · '||(v.data->>'decision')||' · '||(v.data->>'reason'),E'\n' ORDER BY v.created)
    FROM operation_events v JOIN app_users s ON s.id=v.actor AND s.tenant_id=t WHERE v.tenant_id=t AND v.branch=b AND v.kind='approvalVote' AND v.subject=x.id))
   FROM office_reviews x LEFT JOIN app_users a ON a.tenant_id=t AND a.id=x.reviewer WHERE x.tenant_id=t AND x.branch=b AND
    (r='admin' OR ((x.creator=u OR x.reviewers?u::text) AND ((r='billing' AND x.kind='expense') OR (r='inventory' AND x.kind='purchase'))))
    ORDER BY (x.status='pending') DESC,x.created DESC,x.id;
 ELSIF act='leads' AND r IN ('admin','reception','vet','nurse') THEN
  RETURN QUERY SELECT x.data||jsonb_build_object('id',x.id,'previous',s.id,'stage',coalesce(z.data->>'outcome',s.data->>'stage','new'),
    'assigned',a.name,'due',s.data->>'due','note',s.data->>'note','open',z.id IS NULL)
   FROM operation_events x LEFT JOIN operation_events z ON z.tenant_id=t AND z.branch=b AND z.kind='resolved' AND z.subject=x.id
   LEFT JOIN LATERAL (SELECT * FROM operation_events y WHERE y.tenant_id=t AND y.branch=b AND y.kind='leadStage' AND y.subject=x.id
     ORDER BY y.created DESC,y.id DESC LIMIT 1) s ON true LEFT JOIN app_users a ON a.tenant_id=t AND a.id=s.link
   WHERE x.tenant_id=t AND x.branch=b AND x.kind='lead' ORDER BY (z.id IS NULL) DESC,s.data->>'due',x.created DESC,x.id;
 ELSIF act='visits' AND r IN ('admin','reception','vet','nurse') THEN
  PERFORM operation_require(operation_patient(t,b,u,p),'Choose a patient first.');
  RETURN QUERY SELECT jsonb_build_object('id',id,'version',version,'name',concat_ws(' · ',data->>'service',data->>'starts_at'))
   FROM module_records WHERE tenant_id=t AND module_id='appointments' AND data->>'branch_id'=b::text AND data->>'patient_id'=p::text
   AND status IN ('requested','confirmed') AND (data->>'starts_at')::timestamptz>now() ORDER BY (data->>'starts_at')::timestamptz,id;
 ELSIF act='audience' AND r IN ('admin','reception') THEN
  RETURN QUERY SELECT jsonb_build_object('id',id,'patient',name,'species',species,'channel',data->>'channel','date',created,'owner',link)
    FROM office_audience WHERE tenant_id=t AND branch=b AND operation_patient(t,b,u,subject)
    AND data->>'channel'=c->>'channel' ORDER BY name,id;
 ELSIF act='campaigns' AND r IN ('admin','reception') THEN
  RETURN QUERY SELECT jsonb_build_object('name',x.data->>'name','channel',x.data->>'channel','start',x.data->>'start','status',m.state,'count',count(*))
    FROM operation_events x JOIN operation_events z ON z.tenant_id=t AND z.branch=b AND z.kind='campaignMember' AND z.subject=x.id
    JOIN clinic_entries m ON m.tenant_id=t AND m.id=z.link AND m.branch=b
    WHERE x.tenant_id=t AND x.branch=b AND x.kind='campaignBatch' GROUP BY x.id,m.state ORDER BY x.created DESC,x.id,m.state;
 ELSE PERFORM clinic_require(false,'Access denied.','P4003','OFFICE_DENIED'); END IF;
END $$;

CREATE FUNCTION expansion_rows(t uuid,b uuid,u uuid,area text,c jsonb) RETURNS SETOF jsonb LANGUAGE plpgsql AS $$
BEGIN
 PERFORM desk_guard(t,b,u);
 CASE area
  WHEN 'clinical' THEN RETURN QUERY SELECT * FROM clinical_v2_rows(t,b,u,c);
  WHEN 'checkout' THEN RETURN QUERY SELECT * FROM checkout_v2_rows(t,b,u,c);
  WHEN 'finance' THEN RETURN QUERY SELECT * FROM finance_v2_rows(t,b,u,c);
  WHEN 'office' THEN RETURN QUERY SELECT * FROM office_v2_rows(t,b,u,c);
  ELSE PERFORM operation_require(false,'Unknown section.');
 END CASE;
END $$;
CREATE FUNCTION expansion_command(t uuid,b uuid,u uuid,area text,c jsonb) RETURNS jsonb LANGUAGE plpgsql AS $$
BEGIN
 PERFORM clinic_lock(t);
 PERFORM desk_guard(t,b,u);
 PERFORM set_config('app.actor_id',u::text,true);
 CASE area
  WHEN 'clinical' THEN RETURN clinical_v2_command(t,b,u,c);
  WHEN 'checkout' THEN RETURN checkout_v2_command(t,b,u,c);
  WHEN 'finance' THEN RETURN finance_v2_command(t,b,u,c);
  WHEN 'office' THEN RETURN office_v2_command(t,b,u,c);
  ELSE PERFORM operation_require(false,'Unknown section.');
 END CASE;
END $$;
