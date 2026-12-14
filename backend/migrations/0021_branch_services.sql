-- Restricted staff still have no access to unscoped application routes.
ALTER TABLE app_users DROP CONSTRAINT scoped_desk_role,
 ADD CONSTRAINT scoped_desk_role CHECK(desk_branch IS NULL OR role<>'admin'),
 ADD COLUMN recovery_hashes text[] NOT NULL DEFAULT '{}';

CREATE TABLE branch_actions (
 id uuid PRIMARY KEY DEFAULT gen_random_uuid(), tenant_id uuid NOT NULL REFERENCES tenants(id),
 branch uuid NOT NULL, topic text NOT NULL, subject uuid NOT NULL, actor uuid NOT NULL,
 action text NOT NULL, note text NOT NULL CHECK(length(note) BETWEEN 2 AND 600),
 detail jsonb NOT NULL DEFAULT '{}', created timestamptz NOT NULL DEFAULT clock_timestamp(),
 amount numeric(18,3), due date, parent uuid,
 UNIQUE(tenant_id,id),
 FOREIGN KEY(tenant_id,actor) REFERENCES app_users(tenant_id,id),
 FOREIGN KEY(tenant_id,parent) REFERENCES branch_actions(tenant_id,id)
);
ALTER TABLE branch_actions ENABLE ROW LEVEL SECURITY;
ALTER TABLE branch_actions FORCE ROW LEVEL SECURITY;
CREATE POLICY clinic_scope ON branch_actions USING (tenant_id=NULLIF(current_setting('app.tenant_id',true),'')::uuid)
 WITH CHECK (tenant_id=NULLIF(current_setting('app.tenant_id',true),'')::uuid);
CREATE TRIGGER sealed_branch_actions BEFORE UPDATE OR DELETE OR TRUNCATE ON branch_actions
 FOR EACH STATEMENT EXECUTE FUNCTION reject_audit_mutation();
CREATE INDEX branch_feed ON branch_actions(tenant_id,branch,topic,created DESC,id);
CREATE INDEX branch_subject ON branch_actions(tenant_id,branch,subject,action,created DESC);
CREATE UNIQUE INDEX branch_completion ON branch_actions(tenant_id,parent) WHERE parent IS NOT NULL;
CREATE UNIQUE INDEX branch_document ON branch_actions(tenant_id,branch,action,lower(detail->>'reference'))
 WHERE action IN ('supplierBill','adjudicate');
CREATE INDEX branch_appointments ON module_records(tenant_id,(data->>'branch_id'),(data->>'starts_at'),id)
 WHERE module_id='appointments';

CREATE FUNCTION service_access(r text,section text) RETURNS boolean LANGUAGE sql IMMUTABLE AS $$
 SELECT CASE section
 WHEN 'visits' THEN r IN ('admin','reception','vet','nurse')
 WHEN 'contacts' THEN r IN ('admin','vet','nurse','reception')
 WHEN 'rounds' THEN r IN ('admin','vet','nurse')
 WHEN 'team' THEN r IS NOT NULL
 WHEN 'timebook' THEN r IS NOT NULL
 WHEN 'materials' THEN r IN ('inventory','admin')
 WHEN 'stockLog' THEN r IN ('inventory','admin')
 WHEN 'remittance' THEN r IN ('billing','admin')
 WHEN 'settlements' THEN r IN ('billing','admin')
 ELSE false END
$$;

CREATE FUNCTION service_rows(t uuid,b uuid,who uuid,section text,lo date,hi date,search text,skip_rows bigint,take_rows bigint)
 RETURNS SETOF jsonb LANGUAGE plpgsql STABLE AS $$
DECLARE r text:=desk_guard(t,b,who); zone text:=desk_zone(t,b);
 start_at timestamptz:=lo::timestamp AT TIME ZONE zone; end_at timestamptz:=(hi+1)::timestamp AT TIME ZONE zone;
BEGIN
 PERFORM clinic_require(service_access(r,section),'Unavailable section.','P4003','FORBIDDEN','section');
 IF section='visits' THEN
   RETURN QUERY SELECT jsonb_build_object('id',v.id,'version',v.version,'label',p.name,'state',v.status,'provider',u.name,
    'at',v.data->>'starts_at','kind',p.species,'note',CASE WHEN r='reception' THEN NULL ELSE array_to_string(ARRAY(
     SELECT jsonb_array_elements_text(p.alerts)),', ') END)
   FROM module_records v JOIN animals p ON p.tenant_id=t AND p.id=(v.data->>'patient_id')::uuid
   LEFT JOIN app_users u ON u.tenant_id=t AND u.id=(v.data->>'clinician_id')::uuid
   WHERE v.tenant_id=t AND v.module_id='appointments' AND v.data->>'branch_id'=b::text
    AND (v.data->>'starts_at')::timestamptz>=start_at AND (v.data->>'starts_at')::timestamptz<end_at
    AND strpos(lower(concat_ws(' ',p.name,u.name,v.status)),search)>0
   ORDER BY (v.data->>'starts_at')::timestamptz,v.id LIMIT take_rows OFFSET skip_rows;
 ELSIF section='team' THEN
   RETURN QUERY SELECT jsonb_build_object('id',u.id,'version',u.account_version,'label',u.name,'kind',u.role,
     'state',CASE WHEN duty.action='clockIn' THEN 'On duty' ELSE 'Off duty' END,'at',duty.created,
     'note',CASE WHEN proof.due IS NOT NULL THEN 'Credential reviewed through '||proof.due::text END)
   FROM app_users u
   LEFT JOIN LATERAL (SELECT x.action,x.created FROM branch_actions x WHERE x.tenant_id=t AND x.branch=b AND x.subject=u.id
    AND x.action IN ('clockIn','clockOut') ORDER BY x.created DESC,x.id LIMIT 1) duty ON true
   LEFT JOIN LATERAL (SELECT x.due FROM branch_actions x WHERE x.tenant_id=t AND x.branch=b AND x.subject=u.id AND x.action='credential'
    ORDER BY x.created DESC,x.id LIMIT 1) proof ON true
   WHERE u.tenant_id=t AND u.active AND (u.desk_branch IS NULL OR u.desk_branch=b)
    AND (r='admin' OR who=u.id) AND strpos(lower(u.name),search)>0
   ORDER BY lower(u.name),u.id LIMIT take_rows OFFSET skip_rows;
 ELSIF section='materials' THEN
   RETURN QUERY SELECT jsonb_build_object('id',e.id,'version',e.version,'label',e.label,'kind',p.name,'state',
     CASE WHEN checkup.action='holdLot' THEN 'On hold' ELSE e.state END,'at',e.created,'note',e.detail->>'through')
   FROM clinic_entries e JOIN master_entries p ON p.tenant_id=t AND p.id=(e.detail->>'product')::uuid
   LEFT JOIN LATERAL (SELECT x.action FROM branch_actions x WHERE x.tenant_id=t AND x.branch=b AND x.subject=e.id
     AND x.action IN ('holdLot','releaseLot') ORDER BY x.created DESC,x.id LIMIT 1) checkup ON true
   WHERE e.tenant_id=t AND e.branch=b AND e.kind='lot' AND strpos(lower(e.label||' '||p.name),search)>0
   ORDER BY e.created DESC,e.id LIMIT take_rows OFFSET skip_rows;
 ELSIF section='remittance' THEN
   RETURN QUERY SELECT jsonb_build_object('id',e.id,'version',e.version,'label',e.label,'kind',e.kind,
      'state',CASE WHEN x.id IS NOT NULL THEN x.action ELSE e.state END,'at',e.created,
      'amount',coalesce(p.received,e.amount)::text,'reference',x.detail->>'reference')
   FROM clinic_entries e LEFT JOIN order_balances p ON p.tenant_id=t AND p.id=e.id AND p.branch=b
   LEFT JOIN branch_actions x ON x.tenant_id=t AND x.branch=b AND x.subject=e.id AND x.action IN ('supplierBill','adjudicate')
   WHERE e.tenant_id=t AND e.branch=b AND (e.kind='claim' OR (e.kind='purchase' AND p.received>0))
    AND e.created>=start_at AND e.created<end_at AND strpos(lower(e.label),search)>0
   ORDER BY e.created DESC,e.id LIMIT take_rows OFFSET skip_rows;
 ELSE
   RETURN QUERY SELECT jsonb_build_object('id',x.id,'version',1,'label',coalesce(p.name,person.name,e.label,'Record'),
      'kind',x.action,'provider',u.name,'at',x.created,'note',x.note,'amount',x.amount::text,
      'state',coalesce(done.action,CASE WHEN x.action IN ('carePlan','leave','clockOut') THEN 'Open' END),
      'reference',x.detail->>'reference','facts',x.detail,'due',x.due)
   FROM branch_actions x JOIN app_users u ON u.id=x.actor AND u.tenant_id=t
   LEFT JOIN branch_actions done ON done.tenant_id=t AND done.parent=x.id
   LEFT JOIN app_users person ON section='timebook' AND person.tenant_id=t AND person.id=x.subject
   LEFT JOIN module_records v ON section IN ('contacts','rounds') AND v.tenant_id=t AND v.id=x.subject AND v.data->>'branch_id'=b::text
   LEFT JOIN animals p ON p.tenant_id=t AND p.id=(v.data->>'patient_id')::uuid
   LEFT JOIN clinic_entries e ON e.tenant_id=t AND e.branch=b AND e.id=x.subject
   WHERE x.tenant_id=t AND x.branch=b AND x.topic=section AND x.created>=start_at AND x.created<end_at
    AND (section<>'timebook' OR r='admin' OR x.subject=who)
    AND strpos(lower(concat_ws(' ',x.action,x.note,p.name,person.name,e.label,x.detail->>'reference')),search)>0
   ORDER BY x.created DESC,x.id LIMIT take_rows OFFSET skip_rows;
 END IF;
END $$;

CREATE FUNCTION service_save(t uuid,b uuid,who uuid,cmd jsonb) RETURNS jsonb LANGUAGE plpgsql AS $$
DECLARE r text:=desk_guard(t,b,who); action_name text:=cmd->>'action'; target uuid:=(cmd->>'id')::uuid;
 src uuid:=target; ver bigint:=(cmd->>'version')::bigint; evidence text:=btrim(cmd->>'note');
 topic_name text; fields jsonb:=cmd-ARRAY['id','action','version','branch','note']; ref text:=btrim(cmd->>'reference');
 today date:=(now() AT TIME ZONE desk_zone(t,b))::date; deadline date; previous branch_actions;
 staff app_users; parent_id uuid; n numeric; cost numeric; entry clinic_entries; stamp uuid;
 value_text text:=cmd->>'value'; allowed text[]:='{}'; shift_seconds integer; currency text:=clinic_currency(t,b);
BEGIN
 PERFORM clinic_lock(t);
 PERFORM clinic_require(length(evidence) BETWEEN 2 AND 600,'Enter a note.','P4000','INVALID_NOTE','note');
 IF action_name IN ('clockIn','clockOut','credential','leave') THEN
  topic_name:='timebook';
  SELECT * INTO staff FROM app_users WHERE tenant_id=t AND id=target AND active AND (desk_branch IS NULL OR desk_branch=b);
  PERFORM clinic_require(FOUND AND staff.account_version=ver,'Refresh this staff member.','P4009','VERSION_CONFLICT','version');
  IF action_name='credential' THEN
   PERFORM clinic_require(r='admin' AND staff.role IN ('vet','nurse') AND target<>who,'Access denied.','P4003','FORBIDDEN','action');
   allowed:=ARRAY['reference','day'];
  ELSE
   PERFORM clinic_require(target=who,'Clock only your own time.','P4003','FORBIDDEN','id');
   IF action_name='leave' THEN
    allowed:=ARRAY['day'];
    PERFORM clinic_require(NOT EXISTS(SELECT FROM branch_actions x WHERE x.tenant_id=t AND x.subject=who AND x.action='leave'
      AND x.due=(cmd->>'day')::date AND NOT EXISTS(SELECT FROM branch_actions y WHERE y.tenant_id=t AND y.parent=x.id AND y.action='declineLeave')),
      'Leave already requested.','P4009','DUPLICATE_LEAVE','day');
   ELSE
    SELECT * INTO previous FROM branch_actions WHERE tenant_id=t AND subject=who AND action IN ('clockIn','clockOut') ORDER BY created DESC,id LIMIT 1;
    PERFORM clinic_require(CASE WHEN action_name='clockIn' THEN previous.action IS DISTINCT FROM 'clockIn'
      ELSE previous.action='clockIn' AND previous.branch=b END,'Check the current time record.','P4009','SHIFT_CONFLICT','action');
    IF action_name='clockOut' THEN
     shift_seconds:=floor(extract(epoch FROM clock_timestamp()-previous.created));
     parent_id:=previous.id;
    END IF;
   END IF;
  END IF;
 ELSIF action_name IN ('approveLeave','declineLeave','grossPay','completePlan') THEN
  SELECT * INTO previous FROM branch_actions WHERE tenant_id=t AND branch=b AND id=target;
  PERFORM clinic_require(FOUND AND ver=1 AND NOT EXISTS(SELECT FROM branch_actions WHERE tenant_id=t AND parent=target),
   'Refresh this work item.','P4009','VERSION_CONFLICT','version');
  parent_id:=target; src:=previous.subject; topic_name:=previous.topic; deadline:=previous.due;
  IF action_name='completePlan' THEN
   PERFORM clinic_require(previous.action='carePlan' AND r='vet','Vet review required.','P4003','FORBIDDEN','action');
  ELSE
   PERFORM clinic_require(r='admin' AND who<>src,'Another administrator must review.','P4003','FORBIDDEN','action');
   IF action_name='grossPay' THEN
    PERFORM clinic_require(previous.action='clockOut' AND (previous.detail->>'seconds')::int>0,
      'Choose a completed shift.','P4009','SHIFT_CONFLICT','id');
    allowed:=ARRAY['amount']; shift_seconds:=(previous.detail->>'seconds')::int;
    cost:=accounting_amount(cmd->>'amount',currency);
    n:=round(cost*shift_seconds/3600,clinic_digits(currency));
    PERFORM clinic_require(n<1000000000000 AND n>0,'Check time and rate.','P4000','INVALID_MONEY','amount');
   ELSE
    PERFORM clinic_require(previous.action='leave','Choose a leave request.','P4009','SHIFT_CONFLICT','id');
   END IF;
  END IF;
 ELSIF action_name IN ('carePlan','fluid','contact') THEN
  PERFORM clinic_require(CASE WHEN action_name='contact' THEN r IN ('reception','vet','nurse')
   WHEN action_name='fluid' THEN r IN ('vet','nurse') ELSE r='vet' END,'Access denied.','P4003','FORBIDDEN','action');
  PERFORM clinic_require(EXISTS(SELECT FROM module_records WHERE tenant_id=t AND id=target AND module_id='appointments'
   AND data->>'branch_id'=b::text AND version=ver AND status NOT IN ('cancelled','no_show')),
   'Refresh the branch visit.','P4009','VERSION_CONFLICT','id');
  topic_name:=CASE WHEN action_name='contact' THEN 'contacts' ELSE 'rounds' END;
  IF action_name='carePlan' THEN
   allowed:=ARRAY['category','day'];
   PERFORM clinic_require(cmd->>'category' IN ('Cardiology','Dental','Dermatology','Oncology','Ophthalmology','Neurology','Rehabilitation','Nutrition','ICU','Teleconsultation'),
    'Select a specialty.','P4000','INVALID_CATEGORY','category');
  ELSIF action_name='fluid' THEN
   allowed:=ARRAY['category','value'];
   PERFORM clinic_require(cmd->>'category' IN ('Intake mL','Output mL') AND value_text ~ '^[0-9]{1,8}(\.[0-9]{1,3})?$',
    'Enter a measured volume.','P4000','INVALID_READING','value');
  ELSE
   allowed:=ARRAY['category'];
   PERFORM clinic_require(cmd->>'category' IN ('Confirmed by phone','Callback needed','No answer','Declined'),
    'Select a contact outcome.','P4000','INVALID_CATEGORY','category');
  END IF;
 ELSIF action_name IN ('temperature','holdLot','releaseLot') THEN
  topic_name:='stockLog';
  PERFORM clinic_require(service_access(r,topic_name),'Access denied.','P4003','FORBIDDEN','action');
  PERFORM clinic_require(EXISTS(SELECT FROM clinic_entries WHERE tenant_id=t AND branch=b AND kind='lot' AND id=target AND version=ver),
   'Refresh the batch.','P4009','VERSION_CONFLICT','id');
  IF action_name='temperature' THEN
   allowed:=ARRAY['value','reference'];
   PERFORM clinic_require(value_text ~ '^-?[0-9]{1,3}(\.[0-9]{1,2})?$','Enter the reading in Celsius.','P4000','INVALID_READING','value');
  ELSE
   SELECT * INTO previous FROM branch_actions WHERE tenant_id=t AND branch=b AND subject=target AND action IN ('holdLot','releaseLot') ORDER BY created DESC,id LIMIT 1;
   PERFORM clinic_require(CASE WHEN action_name='holdLot' THEN previous.action IS DISTINCT FROM 'holdLot'
     ELSE r='admin' AND previous.action='holdLot' END,'Refresh this lot. Only administrators release a hold.','P4009','LOT_HOLD_CONFLICT','id');
  END IF;
 ELSIF action_name IN ('supplierBill','adjudicate') THEN
  topic_name:='settlements';
  PERFORM clinic_require(service_access(r,topic_name),'Access denied.','P4003','FORBIDDEN','action');
  SELECT * INTO entry FROM clinic_entries WHERE tenant_id=t AND branch=b AND id=target AND version=ver
    AND clinic_entries.currency=clinic_currency(t,b) AND kind=CASE WHEN action_name='supplierBill' THEN 'purchase' ELSE 'claim' END;
  PERFORM clinic_require(FOUND AND NOT EXISTS(SELECT FROM branch_actions WHERE tenant_id=t AND branch=b AND subject=target AND action=action_name),
   'Refresh the source document.','P4009','VERSION_CONFLICT','id');
  allowed:=ARRAY['reference','amount'];
  n:=accounting_amount(cmd->>'amount',currency,true);
  IF action_name='supplierBill' THEN
   PERFORM clinic_require(n>0 AND n=(SELECT received FROM order_balances WHERE tenant_id=t AND branch=b AND id=target),
     'The invoice must equal net received value.','P4009','RECEIPT_VARIANCE','amount');
  ELSE
   PERFORM clinic_require(entry.state IN ('submitted','approved','authorised') AND n>=0 AND n<=entry.amount,
    'Check the authorised claim amount.','P4009','CLAIM_VARIANCE','amount');
  END IF;
 ELSE
  PERFORM clinic_require(false,'Unknown action.','P4000','INVALID_ACTION','action');
 END IF;
 PERFORM clinic_require(fields ?& allowed AND fields-allowed='{}' AND NOT EXISTS(
  SELECT FROM jsonb_each(fields) WHERE jsonb_typeof(value)<>'string'),
  'Check the fields for this action.','P4000','INVALID_FIELD','action');
 IF fields?'day' THEN
  deadline:=(cmd->>'day')::date;
  PERFORM clinic_require(deadline>=today AND deadline<=today+3650,'Check the date.','P4000','INVALID_DATE','day');
 END IF;
 IF fields?'reference' THEN
  PERFORM clinic_require(length(ref) BETWEEN 2 AND 100,'Enter a reference.','P4000','INVALID_REFERENCE','reference');
  fields:=fields||jsonb_build_object('reference',ref);
 END IF;
 IF shift_seconds IS NOT NULL THEN fields:=fields||jsonb_build_object('seconds',shift_seconds); END IF;
 INSERT INTO branch_actions(tenant_id,branch,subject,actor,topic,action,note,detail,due,amount,parent)
 VALUES(t,b,src,who,topic_name,action_name,evidence,fields,deadline,n,parent_id) RETURNING id INTO stamp;
 RETURN jsonb_build_object('id',stamp,'section',topic_name);
END $$;

CREATE FUNCTION protect_held_stock() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
 PERFORM clinic_require((SELECT action FROM branch_actions WHERE tenant_id=NEW.tenant_id AND branch=NEW.branch
   AND subject=coalesce((NEW.detail->>'lot')::uuid,NEW.ref) AND action IN ('holdLot','releaseLot')
   ORDER BY created DESC,id LIMIT 1) IS DISTINCT FROM 'holdLot',
   'This batch is on hold.','P4009','LOT_ON_HOLD','lot');
 RETURN NEW;
END $$;
CREATE TRIGGER protect_held BEFORE INSERT ON clinic_entries FOR EACH ROW
 WHEN (NEW.kind IN ('movement','dispense')) EXECUTE FUNCTION protect_held_stock();

-- Page only the requested operational queue. Apply invoice masking before
-- search as well as display. Do not use full-workspace totals from a page.
CREATE FUNCTION work_index(t uuid,who uuid,section text,filters jsonb,skip_rows bigint)
 RETURNS jsonb LANGUAGE plpgsql STABLE AS $$
DECLARE r text; forms jsonb; result jsonb; labels jsonb; statuses jsonb;
 site uuid:=nullif(filters->>'site','')::uuid; q text:=lower(btrim(filters->>'q')); state_filter text:=filters->>'status';
BEGIN
 SELECT role INTO r FROM app_users WHERE tenant_id=t AND id=who AND active AND desk_branch IS NULL;
 PERFORM clinic_require(r IS NOT NULL AND current_setting('app.tenant_id',true)=t::text,'Access denied.','P4003','FORBIDDEN','section');
 SELECT jsonb_object_agg(key,value) INTO forms FROM jsonb_each(clinic_form()) WHERE value->'read'?r;
 PERFORM clinic_require(forms?section,'Access denied.','P4003','FORBIDDEN','section');
 SELECT coalesce(jsonb_agg(st ORDER BY st),'[]') INTO statuses FROM (
   SELECT DISTINCT e.state st FROM clinic_entries e WHERE e.tenant_id=t AND e.kind=section AND (site IS NULL OR e.branch=site)
 ) states;
 WITH visible AS NOT MATERIALIZED (
  SELECT e.*,a.name AS pet,u.name AS clinician,linked.label AS source,branch_row.label AS branch_name,
    CASE WHEN section='invoice' AND r NOT IN ('admin','billing') THEN
      jsonb_set(e.detail,'{lines}',(SELECT coalesce(jsonb_agg(l-ARRAY['basis','commission','rule']),'[]') FROM jsonb_array_elements(e.detail->'lines') l))
     ELSE e.detail END AS safe
  FROM clinic_entries e
  LEFT JOIN animals a ON a.tenant_id=t AND a.id=e.patient
  LEFT JOIN app_users u ON u.tenant_id=t AND u.id=e.provider
  LEFT JOIN clinic_entries linked ON linked.tenant_id=t AND linked.id=e.ref AND forms?linked.kind
  LEFT JOIN clinic_entries branch_row ON branch_row.tenant_id=t AND branch_row.kind='branch' AND branch_row.id=e.branch
  WHERE e.tenant_id=t AND e.kind=section AND (site IS NULL OR e.branch=site)
   AND (state_filter='' OR e.state=state_filter)
 ), page AS (
  SELECT * FROM visible x WHERE q='' OR strpos(lower(concat_ws(' ',x.label,x.pet,x.clinician,x.state,x.source,x.branch_name,x.safe::text)),q)>0
  ORDER BY CASE WHEN section='queue' THEN CASE WHEN state='waiting' THEN CASE WHEN detail->>'priority'='Priority' THEN 0 ELSE 1 END WHEN state='called' THEN 2 ELSE 3 END
   WHEN section='result' THEN CASE WHEN state NOT IN ('review','signed') THEN 3 WHEN detail->>'flag'='Critical' THEN 0 WHEN detail->>'flag'='Urgent' THEN 1 ELSE 2 END END,
   CASE WHEN section='queue' THEN created WHEN section='shift' THEN starts END,created DESC,id
  LIMIT 51 OFFSET skip_rows
 )
 SELECT coalesce(jsonb_agg((to_jsonb(x)-ARRAY['tenant_id','actor','share_hash','detail','pet','clinician','source','safe','branch_name'])
   ||jsonb_build_object('patientName',x.pet,'providerName',x.clinician,'amount',x.amount::text,'detail',x.safe,'sourceName',x.source)),'[]')
 INTO result FROM page x;
 SELECT coalesce(jsonb_agg(jsonb_build_object('id',m.id,'name',m.name,'kind',m.kind,'amount',m.amount)),'[]') INTO labels
 FROM master_entries m WHERE m.tenant_id=t AND m.active AND m.id IN (
   SELECT value::uuid FROM jsonb_array_elements(result) AS page_items(obj) CROSS JOIN LATERAL jsonb_each_text(obj->'detail')
   WHERE value ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
 );
 RETURN jsonb_build_object('forms',forms,'rows',result-50,'more',jsonb_array_length(result)>50,'states',statuses,
   'branches',(SELECT coalesce(jsonb_agg(jsonb_build_object('id',id,'name',label,'currency',currency) ORDER BY label,id),'[]')
     FROM clinic_entries WHERE tenant_id=t AND kind='branch' AND forms?'branch'),
   'masters',labels,'stock','[]'::jsonb,'journal','[]'::jsonb,'slots','[]'::jsonb);
END $$;

-- Explicit household access is distinct from booking and clinician release codes.
CREATE TABLE household_grants (
 tenant_id uuid NOT NULL, owner_id uuid NOT NULL, branch uuid NOT NULL,
 actor uuid NOT NULL, token_hash text NOT NULL, consent text NOT NULL,
 issued timestamptz NOT NULL DEFAULT now(), expires timestamptz NOT NULL DEFAULT now()+interval '24 hours',
 PRIMARY KEY(tenant_id,owner_id,branch), UNIQUE(tenant_id,token_hash),
 FOREIGN KEY(tenant_id,owner_id) REFERENCES owners(tenant_id,id),
 FOREIGN KEY(tenant_id,actor) REFERENCES app_users(tenant_id,id)
);
ALTER TABLE household_grants ENABLE ROW LEVEL SECURITY;
ALTER TABLE household_grants FORCE ROW LEVEL SECURITY;
CREATE POLICY clinic_scope ON household_grants USING (tenant_id=NULLIF(current_setting('app.tenant_id',true),'')::uuid)
 WITH CHECK (tenant_id=NULLIF(current_setting('app.tenant_id',true),'')::uuid);
CREATE FUNCTION revoke_household() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
 DELETE FROM household_grants WHERE tenant_id=OLD.tenant_id AND owner_id IN (OLD.owner_id,NEW.owner_id);
 RETURN NEW;
END $$;
CREATE TRIGGER transfer_household AFTER UPDATE OF owner_id ON animals FOR EACH ROW
 WHEN (OLD.owner_id IS DISTINCT FROM NEW.owner_id) EXECUTE FUNCTION revoke_household();

CREATE FUNCTION household_access(t uuid,who uuid,pet uuid,cmd jsonb,digest text)
RETURNS jsonb LANGUAGE plpgsql AS $$
DECLARE b uuid:=(cmd->>'branch')::uuid; owner_ref uuid; expiry timestamptz;
BEGIN
 PERFORM clinic_lock(t);
 PERFORM clinic_require(desk_guard(t,b,who) IN ('admin','vet','reception','nurse'),'Access denied.','P4003','FORBIDDEN','action');
 SELECT owner_id INTO owner_ref FROM animals WHERE tenant_id=t AND id=pet FOR UPDATE;
 PERFORM clinic_require(FOUND,'Patient not found.','P4004','NOT_FOUND','patient');
 DELETE FROM household_grants WHERE tenant_id=t AND owner_id=owner_ref AND branch=b;
 IF cmd->>'action'='revokeFamily' THEN RETURN '{"state":"revoked"}'; END IF;
 PERFORM clinic_require(length(btrim(cmd->>'consent')) BETWEEN 2 AND 180,'Document consent for all pets.','P4000','CONSENT_REQUIRED','consent');
 INSERT INTO household_grants(tenant_id,owner_id,branch,actor,token_hash,consent)
 VALUES(t,owner_ref,b,who,digest,btrim(cmd->>'consent')) RETURNING expires INTO expiry;
 RETURN jsonb_build_object('state','family','expires',expiry);
END $$;

CREATE FUNCTION household_read(t uuid,digest text) RETURNS jsonb LANGUAGE sql STABLE AS $$
 SELECT jsonb_build_object('title','My pets','summary','Upcoming appointments at this branch and new owner balances since access was issued.',
 'expires',g.expires,'pets',(
   SELECT coalesce(jsonb_agg(jsonb_build_object('name',a.name,'species',a.species,
     'appointments',(SELECT coalesce(jsonb_agg(v.start_time ORDER BY v.start_time),'[]') FROM (
        SELECT to_char((m.data->>'starts_at')::timestamptz AT TIME ZONE desk_zone(t,g.branch),'YYYY-MM-DD HH24:MI')||' '||desk_zone(t,g.branch) AS start_time
        FROM module_records m WHERE m.tenant_id=t AND m.module_id='appointments'
          AND m.data->>'branch_id'=g.branch::text AND m.data->>'patient_id'=a.id::text
          AND m.status IN ('requested','confirmed') AND (m.data->>'starts_at')::timestamptz>now()
        ORDER BY (m.data->>'starts_at')::timestamptz LIMIT 10
     ) v),
     'balance',(SELECT coalesce(sum(s.owner_due),0)::text||' '||clinic_currency(t,g.branch) FROM desk_balances s
        JOIN clinic_entries i ON i.tenant_id=t AND i.id=s.id
        WHERE s.tenant_id=t AND s.branch=g.branch AND s.created>=g.issued AND i.patient=a.id AND s.owner_due>0)
    ) ORDER BY a.name,a.id),'[]') FROM animals a WHERE a.tenant_id=t AND a.owner_id=g.owner_id))
 FROM household_grants g JOIN app_users u ON u.tenant_id=t AND u.id=g.actor AND u.active
 WHERE g.tenant_id=t AND g.token_hash=digest AND g.expires>now() AND clinic_currency(t,g.branch) IS NOT NULL
$$;
