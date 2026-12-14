-- A register is evidence. Only an explicit, versioned command can start work.
-- One immutable chain per source, including the original document at each decision.
CREATE TABLE register_events (
  tenant_id uuid NOT NULL, record_id uuid NOT NULL, step integer NOT NULL CHECK(step>0),
  source_version bigint NOT NULL, source_document jsonb NOT NULL,
  actor uuid NOT NULL, request_id uuid NOT NULL, occurred_at timestamptz NOT NULL DEFAULT clock_timestamp(),
  action text NOT NULL, state text NOT NULL, note text NOT NULL,
  work_id uuid, target_id uuid NOT NULL, result jsonb NOT NULL,
  PRIMARY KEY (tenant_id,record_id,step),
  FOREIGN KEY (tenant_id,record_id) REFERENCES module_records(tenant_id,id),
  FOREIGN KEY (tenant_id,actor) REFERENCES app_users(tenant_id,id),
  FOREIGN KEY (tenant_id,work_id) REFERENCES clinic_entries(tenant_id,id)
);
ALTER TABLE register_events ENABLE ROW LEVEL SECURITY;
ALTER TABLE register_events FORCE ROW LEVEL SECURITY;
CREATE POLICY register_scope ON register_events
 USING (tenant_id=NULLIF(current_setting('app.tenant_id',true),'')::uuid)
 WITH CHECK (tenant_id=NULLIF(current_setting('app.tenant_id',true),'')::uuid);
CREATE TRIGGER immutable_register_events BEFORE UPDATE OR DELETE OR TRUNCATE ON register_events
 FOR EACH STATEMENT EXECUTE FUNCTION reject_audit_mutation();
CREATE UNIQUE INDEX register_work_link ON register_events(tenant_id,work_id) WHERE work_id IS NOT NULL;
CREATE UNIQUE INDEX register_single_witness ON register_events(tenant_id,target_id) WHERE action='witness';
CREATE INDEX register_targets ON register_events(tenant_id,target_id,action);
CREATE INDEX register_tasks ON register_events(tenant_id,state,occurred_at);

-- Reuse operational forms and their complete move/stock/ledger rules. Only
-- these create commands can be attached to the corresponding source.
CREATE FUNCTION register_kind(m text,d jsonb) RETURNS text LANGUAGE sql IMMUTABLE AS $$
 SELECT CASE m
 WHEN 'animal_groups' THEN 'herd' WHEN 'waitlist' THEN 'offer'
 WHEN 'triage' THEN 'queue' WHEN 'consultations' THEN 'encounter'
 WHEN 'surgery' THEN 'surgery' WHEN 'anesthesia' THEN 'anaesthesia'
 WHEN 'laboratory' THEN 'lab' WHEN 'imaging' THEN 'imaging' WHEN 'result_reviews' THEN 'result'
 WHEN 'prescriptions' THEN 'prescription' WHEN 'dispensing' THEN 'dispense'
 WHEN 'preventive_care' THEN 'prevention' WHEN 'telehealth' THEN 'video'
 WHEN 'travel_certificates' THEN 'travel' WHEN 'end_of_life' THEN 'aftercare'
 WHEN 'farm_health' THEN 'herd' WHEN 'equine_field_care' THEN 'field'
 WHEN 'shelters' THEN 'adoption' WHEN 'reproduction' THEN 'breeding'
 WHEN 'rehabilitation_behavior_nutrition' THEN 'planCare'
 WHEN 'inventory' THEN CASE WHEN d?'batch_number' THEN 'lot' END
 WHEN 'purchasing' THEN 'purchase'
 WHEN 'stock_movements' THEN CASE d->>'movement_type' WHEN 'Receipt' THEN 'lot' WHEN 'Dispense' THEN 'dispense'
   WHEN 'Return' THEN 'return' WHEN 'Adjustment' THEN NULL ELSE 'movement' END
 WHEN 'estimates' THEN 'invoice' WHEN 'invoices' THEN 'invoice'
 WHEN 'payments' THEN CASE d->>'event_type' WHEN 'Refund' THEN 'refund' WHEN 'Deposit' THEN 'deposit' WHEN 'Payment' THEN 'payment' END
 WHEN 'insurance' THEN 'claim' WHEN 'wellness_plans' THEN 'plan'
 WHEN 'communications' THEN 'message' WHEN 'owner_portal' THEN 'share'
 WHEN 'boarding_grooming_retail' THEN 'stay' WHEN 'resources_staffing' THEN CASE WHEN d->>'resource_type'='Staff shift' THEN 'shift' END
 WHEN 'configuration_jurisdictions' THEN 'policy' WHEN 'integrations_sync' THEN 'exchange' END
$$;

-- These commands run here because no existing work form owns their effect.
-- The same policy drives discovery and the mutating command. Never derive
-- permitted moves from the user-editable documentation status.
CREATE FUNCTION register_steps() RETURNS TABLE(module text,prior text,action text,label text,destination text,roles text)
LANGUAGE sql IMMUTABLE AS $$ VALUES
 ('clients','','owner','Register owner','registered','admin vet nurse reception'),
 ('patients','','animal','Register animal','registered','admin vet nurse reception'),
 ('intake','','submitIntake','Send intake for review','pending','admin reception nurse vet'),
 ('intake','pending','reviewIntake','Complete clinical review','reviewed','vet nurse'),
 ('problems','','confirmProblem','Add to active problems','active','vet'),
 ('problems','active','resolveProblem','Resolve problem','resolved','vet'),
 ('observations','','chart','Chart ward measurement','recorded','vet nurse'),
 ('care_plans','','startPlan','Activate care plan','active','vet'),
 ('care_plans','active','completePlan','Complete care plan','completed','vet'),
 ('consents','','consent','Verify consent evidence','verified','vet'),
 ('consents','verified','withdraw','Withdraw consent','withdrawn','vet'),
 ('inpatient_admissions','','admit','Admit to ward','admitted','vet nurse reception admin'),
 ('inpatient_care','','schedule','Schedule ward task','scheduled','vet'),
 ('handovers','','handover','Offer handover','offered','vet nurse'),
 ('discharges','','prepare','Start discharge preparation','discharge_preparation','vet'),
 ('dentistry','','scheduleDental','Schedule dental procedure','scheduled','vet'),
 ('referrals','','refer','Assign referral follow-up','pending','vet'),
 ('referrals','pending','returnCare','Accept return of care','completed','vet'),
 ('medication_administrations','','administer','Complete medication occurrence','completed','vet nurse'),
 ('controlled_drugs','','submitWitness','Request independent witness','pending','vet'),
 ('controlled_drugs','pending','witness','Witness stock event','witnessed','vet nurse'),
 ('chronic_specialty_care','','specialty','Start specialty follow-up','active','vet'),
 ('chronic_specialty_care','active','finishSpecialty','Complete specialty follow-up','completed','vet'),
 ('infection_control','','isolate','Activate isolation precautions','active','vet'),
 ('infection_control','active','clearIsolation','Clear isolation','cleared','vet'),
 ('food_chain_restrictions','','restrict','Activate restriction','active','vet'),
 ('food_chain_restrictions','active','release','Release restriction','released','vet'),
 ('exotic_wildlife_aquatic','','custody','Assign husbandry review','pending','vet'),
 ('exotic_wildlife_aquatic','pending','finishCustody','Complete husbandry review','reviewed','vet'),
 ('inventory','','product','Create product master','created','admin'),
 ('stock_movements','','reconcileStock','Reconcile stock adjustment','reconciled','inventory admin'),
 ('stock_recalls','','hold','Quarantine listed batches','held','inventory admin'),
 ('stock_recalls','held','reconcile','Reconcile held batches','reconciled','admin'),
 ('payments','','reconcilePayment','Assign cashier review','pending','admin billing'),
 ('payments','','cashClose','Close cash day','closed','admin'),
 ('payments','pending','finishPayment','Complete cashier review','reviewed','admin billing'),
 ('resources_staffing','','reserve','Reserve resource','reserved','admin reception'),
 ('resources_staffing','reserved','freeResource','Release resource','released','admin reception'),
 ('quality_incidents','','investigate','Assign investigation','pending','admin vet nurse reception inventory billing'),
 ('quality_incidents','pending','closeIncident','Verify corrective action','closed','admin'),
 ('reports_quality','','report','Generate register activity report','generated','admin'),
 ('users_permissions','','invite','Create staff invitation','invited','admin'),
 ('records_privacy_documents','','privacy','Open privacy review','pending','admin'),
 ('records_privacy_documents','pending','approvePrivacy','Approve request scope','approved','admin'),
 ('records_privacy_documents','pending','denyPrivacy','Reject request','rejected','admin'),
 ('records_privacy_documents','approved','fulfilPrivacy','Verify fulfilment evidence','completed','admin'),
 ('platform_operations','','requestChange','Submit change for approval','pending','admin'),
 ('platform_operations','pending','approveChange','Approve change plan','approved','admin'),
 ('platform_operations','pending','rejectChange','Reject change plan','rejected','admin'),
 ('platform_operations','approved','verifyChange','Verify change evidence','verified','admin')
$$;

CREATE FUNCTION register_actions(m text,d jsonb,prior text,r text) RETURNS jsonb LANGUAGE sql STABLE AS $$
 WITH form AS (SELECT k,clinic_form()->k AS spec FROM register_kind(m,d) k)
 SELECT coalesce(jsonb_agg(item),'[]'::jsonb) FROM (
   SELECT jsonb_build_object('action',k,'label',spec->>'title','work',true) item
   FROM form WHERE prior='' AND spec->'write' ? r
     AND (m NOT IN ('surgery','anesthesia','prescriptions','travel_certificates','end_of_life') OR r='vet')
     AND (m<>'triage' OR r IN ('nurse','vet'))
   UNION ALL
   SELECT jsonb_build_object('action',s.action,'label',s.label,'work',false)
   FROM register_steps() s WHERE s.module=m AND s.prior=register_actions.prior
     AND r=ANY(string_to_array(s.roles,' ')) AND register_kind(m,d) IS NULL
     AND (m<>'payments' OR (s.action='cashClose')=(d->>'event_type'='Cash close'))
 ) q
$$;

CREATE FUNCTION register_can_start(status text) RETURNS boolean LANGUAGE sql IMMUTABLE AS $$
 SELECT status NOT IN ('cancelled','withdrawn','revoked','declined','rejected','archived','expired','entered_in_error',
   'superseded','deceased','merged','inactive','no_show','failed','suppressed','ruled_out','recalled','quarantined')
$$;

CREATE FUNCTION register_view(t uuid,who uuid,m text,rid uuid) RETURNS jsonb LANGUAGE plpgsql STABLE AS $$
DECLARE src module_records; last_event register_events; r text; work jsonb;
BEGIN
 SELECT role INTO r FROM app_users WHERE tenant_id=t AND id=who AND active AND desk_branch IS NULL;
 PERFORM clinic_require(FOUND,'Access denied.','P4003','FORBIDDEN','action');
 SELECT * INTO src FROM module_records WHERE tenant_id=t AND id=rid AND module_id=m;
 PERFORM clinic_require(FOUND,'Record unavailable.','P4004','NOT_FOUND','id');
 SELECT * INTO last_event FROM register_events WHERE tenant_id=t AND record_id=rid ORDER BY step DESC LIMIT 1;
 SELECT jsonb_build_object('id',id,'kind',kind,'state',state,'label',label) INTO work
 FROM clinic_entries WHERE tenant_id=t AND id=last_event.work_id AND clinic_form()->kind->'read' ? r;
 RETURN jsonb_build_object('step',coalesce(last_event.step,0),'version',src.version,'work',work,
   'actions',CASE WHEN last_event.step IS NULL AND NOT register_can_start(src.status)
     OR last_event.action='submitWitness' AND last_event.result->>'assigned' IS DISTINCT FROM who::text
     THEN '[]'::jsonb ELSE register_actions(m,src.data,coalesce(last_event.state,''),r) END,
   'history',coalesce((SELECT jsonb_agg(jsonb_build_object('at',e.occurred_at,'by',u.name,
      'action',e.action,'version',e.source_version,'state',e.state,'note',e.note,
      'id',e.target_id,'result',e.result) ORDER BY e.step DESC)
     FROM register_events e JOIN app_users u ON u.tenant_id=e.tenant_id AND u.id=e.actor
     WHERE e.tenant_id=t AND e.record_id=rid),'[]'::jsonb));
END $$;

-- Cross-check the saved objects as well as user input. A mismatch rolls back
-- the domain command, including any journal legs, lot consumption and history.
CREATE FUNCTION register_work(src module_records,who uuid,k text,cmd jsonb) RETURNS jsonb LANGUAGE plpgsql AS $$
DECLARE d jsonb:=src.data; t uuid:=src.tenant_id; saved jsonb; e clinic_entries; parent clinic_entries;
 pet text:=coalesce(d->>'patient_id',d->>'dam_patient_id'); client text;
BEGIN
 PERFORM clinic_require(jsonb_typeof(cmd->'fields')='object' AND cmd-ARRAY['fields','visitId']='{}',
   'Use the creation form.','P4000','INVALID_FIELDS','command');
 IF k IN ('lab','imaging') THEN
   SELECT * INTO parent FROM clinic_entries WHERE tenant_id=t AND id=(d->>'encounter_id')::uuid
     AND patient::text=pet AND kind='encounter' AND state<>'cancelled';
   PERFORM clinic_require(FOUND AND parent.branch::text=cmd->'fields'->>'branch'
     AND (NOT cmd?'visitId' OR parent.visit_id::text=cmd->>'visitId'),
     'Check the source encounter.','P4009','REGISTER_CONTEXT','encounter_id');
   IF parent.visit_id IS NOT NULL THEN cmd:=cmd||jsonb_build_object('visitId',parent.visit_id); END IF;
 END IF;
 saved:=hospital_command(t,who,k,cmd);
 SELECT * INTO STRICT e FROM clinic_entries WHERE tenant_id=t AND id=(saved->>'id')::uuid AND kind=k;
 SELECT * INTO parent FROM clinic_entries WHERE tenant_id=t AND id=e.ref;
 PERFORM clinic_require((pet IS NULL OR e.patient::text=pet)
    AND (NOT d?'branch_id' OR e.branch::text=d->>'branch_id')
    AND (NOT d?'currency' OR e.currency=d->>'currency'),
    'The patient, branch or currency does not match the register.','P4009','REGISTER_CONTEXT','fields.patient');
 client:=coalesce(d->>'payer_client_id',d->>'recipient_client_id',d->>'client_id');
 IF client IS NOT NULL THEN
   PERFORM clinic_require(EXISTS(SELECT FROM animals WHERE tenant_id=t AND id=e.patient AND owner_id::text=client)
     AND coalesce(parent.detail->>'owner',client)=client,
    'Verify the patient and owner against this register.','P4009','REGISTER_OWNER','fields.patient');
 END IF;
 PERFORM clinic_require(CASE
   WHEN k IN ('deposit','payment','refund') THEN e.amount=(d->>'amount')::numeric
     AND (k<>'payment' OR e.detail->>'method'=CASE d->>'method' WHEN 'Bank transfer' THEN 'Transfer'
       WHEN 'Card provider' THEN 'Card' WHEN 'UPI provider' THEN 'UPI' ELSE d->>'method' END)
   WHEN k='claim' THEN e.ref::text=d->>'invoice_id' AND (NOT d?'claimed_amount' OR e.amount=(d->>'claimed_amount')::numeric)
   WHEN k='invoice' AND src.module_id='estimates' THEN d->>'patient_or_household_id' IN (e.patient::text,e.detail->>'owner')
   WHEN k='dispense' THEN e.detail->>'lot'=d->>'batch_id' AND e.quantity=(d->>'quantity')::numeric
     AND e.detail->>'product'=d->>'product_id' AND e.ref::text=coalesce(d->>'prescription_id',d->>'source_event_id')
   WHEN k='movement' THEN e.ref::text=d->>'batch_id' AND e.quantity=(d->>'quantity')::numeric
     AND e.detail->>'product'=d->>'product_id' AND e.detail->>'method'=CASE WHEN d->>'movement_type'='Transfer' THEN 'Transfer' ELSE 'Issue' END
     AND (NOT d?'source_location_id' OR e.branch::text=d->>'source_location_id')
     AND (d->>'movement_type'<>'Transfer' OR e.detail->>'destination'=d->>'destination_location_id')
   WHEN k='return' THEN e.ref::text=d->>'source_event_id' AND e.quantity=(d->>'quantity')::numeric
     AND parent.detail->>'lot'=d->>'batch_id' AND parent.detail->>'product'=d->>'product_id'
   WHEN k='lot' AND src.module_id='stock_movements' THEN e.ref::text=d->>'source_event_id' AND e.quantity=(d->>'quantity')::numeric
     AND e.detail->>'product'=d->>'product_id' AND e.detail->>'name'=d->>'batch_id'
   WHEN k='lot' THEN e.detail->>'name'=d->>'batch_number' AND EXISTS(SELECT FROM master_entries
     WHERE tenant_id=t AND kind='products' AND id::text=e.detail->>'product' AND code=upper(d->>'product_code'))
   WHEN k='prescription' THEN (NOT d?'quantity_authorized' OR e.quantity=(d->>'quantity_authorized')::numeric)
     AND e.detail->>'route'=d->>'route' AND e.detail->>'frequency'=d->>'frequency'
     AND (NOT d?'valid_until' OR (e.detail->>'through')::date=((d->>'valid_until')::timestamptz AT TIME ZONE desk_zone(t,e.branch))::date)
     AND EXISTS(SELECT FROM master_entries WHERE tenant_id=t AND id=(e.detail->>'product')::uuid
       AND kind='products' AND lower(btrim(d->>'medicine')) IN (lower(code),lower(name),id::text))
   WHEN k='queue' THEN e.detail->>'priority'=CASE d->>'recorded_priority' WHEN 'Routine assessment' THEN 'Routine'
     WHEN 'Urgent assessment' THEN 'Priority' WHEN 'Immediate assessment' THEN 'Priority' END
   WHEN k='lab' THEN EXISTS(SELECT FROM master_entries WHERE tenant_id=t AND id=(e.detail->>'test')::uuid
     AND kind='tests' AND lower(btrim(d->>'test_name')) IN (lower(code),lower(name),id::text))
   WHEN k='imaging' THEN e.detail->>'method'=CASE d->>'modality' WHEN 'Radiography' THEN 'X-ray' WHEN 'Endoscopy' THEN 'Other' ELSE d->>'modality' END
   WHEN k='prevention' THEN e.detail->>'name'=d->>'care_item'
     AND (NOT d?'product_batch' OR e.detail->>'batch'=d->>'product_batch')
     AND e.detail->>'method'=CASE d->>'prevention_type' WHEN 'Vaccination' THEN 'Vaccination' WHEN 'Parasite prevention' THEN 'Deworming' END
   WHEN k='herd' AND src.module_id='animal_groups' THEN e.quantity=(d->>'head_count')::numeric AND e.label=d->>'group_name'
   WHEN k='herd' THEN EXISTS(SELECT FROM module_records g WHERE g.tenant_id=t AND g.module_id='animal_groups'
     AND g.id=(d->>'group_id')::uuid AND g.data->>'keeper_client_id'=d->>'keeper_client_id' AND g.data->>'premises_id'=d->>'premises_id')
   WHEN k='anaesthesia' THEN e.ref::text=d->>'procedure_id'
   WHEN k='result' THEN e.ref::text=d->>'order_id' AND e.detail->>'externalId'=d->>'source_result_id'
   WHEN k='message' THEN e.detail->>'method'=d->>'channel' AND e.detail->>'body'=d->>'message' AND e.detail->>'authority'=d->>'consent_scope'
   WHEN k='share' THEN e.patient::text=d->>'patient_scope' AND (NOT d?'expires_at' OR e.ends<=(d->>'expires_at')::timestamptz)
   WHEN k='field' THEN e.patient::text=d->>'patient_or_visit_group'
   WHEN k='shift' THEN (NOT d?'staff_id' OR e.provider::text=d->>'staff_id') AND (e.detail->>'weeks')::int=1
     AND (NOT d?'available_from' OR e.starts=(d->>'available_from')::timestamptz)
     AND (NOT d?'available_until' OR e.ends=(d->>'available_until')::timestamptz)
   WHEN k='surgery' THEN e.provider::text=d->>'surgeon_staff_id' AND e.starts=(d->>'planned_at')::timestamptz
   WHEN k='offer' THEN (e.starts AT TIME ZONE desk_zone(t,e.branch))::date BETWEEN (d->>'earliest_date')::date AND coalesce((d->>'latest_date')::date,'infinity')
   WHEN k='purchase' THEN e.detail->>'name'=d->>'purchase_reference'
     AND EXISTS(SELECT FROM owners o JOIN master_entries s ON s.tenant_id=o.tenant_id AND lower(s.name)=lower(o.name)
       WHERE o.tenant_id=t AND o.id=(d->>'supplier_client_id')::uuid AND s.kind='suppliers' AND s.id=(e.detail->>'supplier')::uuid)
   WHEN k='policy' THEN (NOT d?'branch_or_entity_id' OR d->>'branch_or_entity_id'=e.branch::text)
     AND e.detail->>'effective'=d->>'effective_from'
   WHEN k='exchange' THEN e.detail->>'system'=d->>'provider'
   WHEN k='video' THEN (NOT d?'scheduled_at' OR e.starts=(d->>'scheduled_at')::timestamptz)
     AND (NOT d?'consent_id' OR register_consent(t,e.patient,d->>'consent_id'))
   WHEN k='stay' THEN e.starts=(d->>'starts_at')::timestamptz AND (NOT d?'ends_at' OR e.ends=(d->>'ends_at')::timestamptz)
   ELSE true END,'Check the reference, amount and details against the source record.','P4009','REGISTER_MISMATCH','command');
 RETURN saved;
END $$;

-- Only verified operational consent for the same patient is eligible.
CREATE FUNCTION register_consent(t uuid,pet uuid,ref text) RETURNS boolean LANGUAGE sql STABLE AS $$
 SELECT coalesce((SELECT e.state='verified' AND e.source_document->'data'->>'patient_id'=pet::text
   FROM register_events e WHERE e.tenant_id=t AND e.record_id=ref::uuid AND e.action IN ('consent','withdraw')
   ORDER BY step DESC LIMIT 1),false)
$$;

CREATE FUNCTION register_ward(src module_records,who uuid,act text,reason text,request uuid,task_kind text)
 RETURNS uuid LANGUAGE plpgsql AS $$
DECLARE d jsonb:=src.data; t uuid:=src.tenant_id; pet uuid:=(d->>'patient_id')::uuid;
 stay admissions; task care_tasks; target uuid:=gen_random_uuid(); staff text; receiver text; reading text;
 at_time timestamptz; rx clinic_entries; entry_text text;
BEGIN
 SELECT name INTO STRICT staff FROM app_users WHERE tenant_id=t AND id=who;
 IF act='admit' THEN
   PERFORM clinic_require((d->>'branch_id')::uuid=t AND length(d->>'ward')<=80 AND length(d->>'admission_reason')<=2000,
     'Check the main ward and reason for admission.','P4000','INVALID_WARD','ward');
   PERFORM clinic_require((NOT d?'attending_staff_id' OR EXISTS(SELECT FROM app_users WHERE tenant_id=t AND id=(d->>'attending_staff_id')::uuid AND role='vet' AND active))
    AND (NOT d?'nursing_staff_id' OR EXISTS(SELECT FROM app_users WHERE tenant_id=t AND id=(d->>'nursing_staff_id')::uuid AND role IN ('vet','nurse') AND active)),
    'Choose an active staff member.','P4000','INVALID_STAFF','attending_staff_id');
   INSERT INTO admissions(id,tenant_id,animal_id,ward,reason,attending,nurse)
   VALUES(target,t,pet,d->>'ward',d->>'admission_reason',
     coalesce((SELECT name FROM app_users WHERE tenant_id=t AND role='vet' AND active AND id=(d->>'attending_staff_id')::uuid),''),
     coalesce((SELECT name FROM app_users WHERE tenant_id=t AND role IN ('vet','nurse') AND active AND id=(d->>'nursing_staff_id')::uuid),''));
   RETURN target;
 END IF;
 -- The parent admission is locked before a care task or handover.
 SELECT * INTO stay FROM admissions WHERE tenant_id=t AND animal_id=pet AND discharged_at IS NULL FOR UPDATE;
 PERFORM clinic_require(FOUND AND CASE act
   WHEN 'chart' THEN stay.id::text=d->>'admission_or_encounter_id'
   WHEN 'prepare' THEN stay.id::text=d->>'admission_or_encounter_id'
   WHEN 'handover' THEN stay.id::text=d->>'admission_or_episode_id'
   WHEN 'schedule' THEN stay.id::text=d->>'admission_id' ELSE true END,
   'Select the active admission for this patient.','P4009','REGISTER_ADMISSION','admission');
 IF act='prepare' THEN
   PERFORM clinic_require(stay.stage IN ('admitted','active_care','recovery'),
     'Check the current ward stage.','P4009','INVALID_STAGE','stage');
   UPDATE admissions SET stage='discharge_preparation' WHERE tenant_id=t AND id=stay.id;
   target:=stay.id;
 ELSIF act='handover' THEN
   SELECT name INTO receiver FROM app_users WHERE tenant_id=t AND active AND role IN ('vet','nurse')
     AND id=(d->>'incoming_staff_id')::uuid AND id<>who;
   PERFORM clinic_require(FOUND AND d->>'outgoing_staff_id'=who::text,
    'Choose a different clinical recipient and offer your own handover.','P4003','HANDOVER_RECIPIENT','incoming_staff_id');
   INSERT INTO handovers(tenant_id,admission_id,note,from_staff,to_staff,to_staff_id)
   VALUES(t,stay.id,concat_ws(E'\n',d->>'clinical_summary',d->>'outstanding_work',d->>'escalation_plan',reason),
     staff,receiver,(d->>'incoming_staff_id')::uuid)
   ON CONFLICT(tenant_id,admission_id) DO UPDATE SET note=excluded.note,from_staff=excluded.from_staff,
     to_staff=excluded.to_staff,to_staff_id=excluded.to_staff_id,accepted_at=NULL,accepted_by=NULL,version=handovers.version+1
   WHERE handovers.accepted_at IS NOT NULL;
   PERFORM clinic_require(FOUND,'An offer is still pending.','P4009','HANDOVER_PENDING','admission');
   target:=stay.id;
 ELSIF act IN ('schedule','scheduleDental') THEN
   at_time:=coalesce((d->>'scheduled_at')::timestamptz,CASE WHEN d->>'timing_type'='Immediate' THEN now() END);
   entry_text:=d->>'care_action';
   IF act='scheduleDental' THEN
     PERFORM clinic_require(register_consent(t,pet,d->>'consent_id') AND EXISTS(SELECT FROM clinic_entries
       WHERE tenant_id=t AND patient=pet AND id=(d->>'encounter_id')::uuid AND kind='encounter' AND state<>'cancelled'),
       'Verify the encounter and consent for this patient.','P4009','CONSENT_REQUIRED','consent_id');
     task_kind:='procedure'; entry_text:=d->>'proposed_procedures'; at_time:=(d->>'review_due_at')::timestamptz;
   END IF;
   IF task_kind='medication' THEN
     PERFORM clinic_require(EXISTS(SELECT FROM clinic_entries WHERE tenant_id=t AND patient=pet
       AND kind='prescription' AND state IN ('authorised','partial','filled') AND id=(d->>'order_id')::uuid),
       'Choose an authorized order for this patient.','P4009','REGISTER_CONTEXT','order_id');
   END IF;
   PERFORM clinic_require(task_kind IN ('observation','medication','feeding','procedure','communication','other')
     AND length(btrim(entry_text)) BETWEEN 1 AND 200 AND at_time>=stay.admitted_at
     AND (SELECT count(*) FROM care_tasks WHERE tenant_id=t AND admission_id=stay.id)<2000,
     'Check the task type, due time and admission.','P4000','INVALID_TASK','taskKind');
   INSERT INTO care_tasks(id,tenant_id,admission_id,name,kind,due_at) VALUES(target,t,stay.id,entry_text,task_kind,at_time);
 ELSIF act='chart' THEN
   reading:=CASE lower(d->>'observation_name') WHEN 'weight' THEN 'weightKg' WHEN 'temperature' THEN 'temperatureC'
      WHEN 'pulse' THEN 'pulse' WHEN 'respirations' THEN 'respirations' END;
   PERFORM clinic_require(d->>'performed_by_staff_id'=who::text AND d->>'source'='Direct observation'
     AND (d->>'observed_at')::timestamptz BETWEEN stay.admitted_at AND now()
     AND (d->>'value')::numeric>0 AND (d->>'value')::numeric<1000000
     AND CASE reading WHEN 'weightKg' THEN lower(d->>'unit')='kg' WHEN 'temperatureC' THEN lower(d->>'unit') IN ('c','°c')
       WHEN 'pulse' THEN lower(d->>'unit')='bpm' AND (d->>'value')::numeric%1=0
       WHEN 'respirations' THEN lower(d->>'unit') IN ('breaths/min','rpm') AND (d->>'value')::numeric%1=0 ELSE false END,
     'Check the observation, units, observer and time.','P4000','INVALID_READING','value');
   INSERT INTO ward_observations(id,tenant_id,admission_id,actor,request_id,readings)
   VALUES(target,t,stay.id,who,request,jsonb_build_object(reading,(d->>'value')::numeric,'note',concat(d->>'observed_at',' · ',reason)));
 ELSIF act='administer' THEN
   SELECT * INTO task FROM care_tasks WHERE tenant_id=t AND admission_id=stay.id AND id=(d->>'occurrence_id')::uuid FOR UPDATE;
   SELECT * INTO rx FROM clinic_entries WHERE tenant_id=t AND patient=pet AND id=(d->>'order_id')::uuid AND kind='prescription';
   at_time:=(d->>'administered_at')::timestamptz;
   PERFORM clinic_require(task.status='scheduled' AND task.kind='medication' AND rx.state IN ('authorised','partial','filled')
    AND rx.detail->>'product'=d->>'product_id' AND d->>'performed_by_staff_id'=who::text
    AND (d->>'actual_quantity')::numeric>0 AND at_time BETWEEN stay.admitted_at AND now()
    AND rx.detail->>'route'=d->>'route' AND EXISTS(SELECT FROM register_events e
      WHERE e.tenant_id=t AND e.target_id=task.id AND e.action='schedule' AND e.source_document->'data'->>'order_id'=rx.id::text),
    'Verify the signed order, scheduled medication, product, performer and time.','P4009','MEDICATION_MISMATCH','occurrence_id');
   UPDATE care_tasks SET status='completed',actual_at=at_time,recorded_at=now(),performed_by=staff,
     note=concat_ws(' ',d->>'actual_quantity',d->>'quantity_unit',d->>'route',reason),version=version+1 WHERE tenant_id=t AND id=task.id;
   target:=task.id;
 ELSE
   RAISE EXCEPTION 'Unknown ward action' USING ERRCODE='P4000';
 END IF;
 UPDATE admissions SET version=version+1 WHERE tenant_id=t AND id=stay.id;
 RETURN target;
END $$;

CREATE FUNCTION register_command(t uuid,who uuid,m text,rid uuid,cmd jsonb) RETURNS jsonb LANGUAGE plpgsql AS $$
DECLARE
 src module_records; d jsonb; last_event register_events; prior text; action_name text:=cmd->>'action';
 reason text:=btrim(coalesce(cmd->>'note','')); request uuid:=current_setting('app.request_id')::uuid;
 r text; dest text; target uuid:=rid; linked uuid; info jsonb:='{}'; saved jsonb; pet uuid;
 ref uuid; lot clinic_entries; item text; user_role text; branch_id uuid; assigned uuid; field_name text;
BEGIN
 PERFORM clinic_lock(t);
 SELECT role INTO r FROM app_users WHERE tenant_id=t AND id=who AND active AND desk_branch IS NULL;
 PERFORM clinic_require(FOUND AND t=current_setting('app.tenant_id')::uuid,'Access denied.','P4003','FORBIDDEN','action');
 SELECT * INTO src FROM module_records WHERE tenant_id=t AND id=rid AND module_id=m FOR UPDATE;
 PERFORM clinic_require(FOUND,'Record unavailable.','P4004','NOT_FOUND','id');
 SELECT * INTO last_event FROM register_events WHERE tenant_id=t AND record_id=rid ORDER BY step DESC LIMIT 1;
 prior:=coalesce(last_event.state,''); d:=src.data;
 PERFORM clinic_require(src.version=(cmd->>'version')::bigint AND coalesce(last_event.step,0)=(cmd->>'step')::int,
   'Refresh this register and review its transactions.','P4009','VERSION_CONFLICT','version');
 PERFORM clinic_require(EXISTS(SELECT FROM jsonb_array_elements(register_actions(m,d,prior,r)) opt WHERE opt->>'action'=action_name),
   'Action unavailable.','P4003','ACTION_FORBIDDEN','action');
 PERFORM clinic_require(prior<>'' OR register_can_start(src.status),
   'This document cannot start new work.','P4009','REGISTER_INACTIVE','status');

 -- Check clinic-owned references again inside the command transaction.
 pet:=(coalesce(d->>'patient_id',d->>'dam_patient_id'))::uuid;
 IF pet IS NOT NULL THEN
   PERFORM clinic_require(EXISTS(SELECT FROM animals WHERE tenant_id=t AND id=pet),'Patient unavailable.','P4004','NOT_FOUND','patient_id');
 END IF;
 FOR field_name IN SELECT jsonb_object_keys(d) LOOP
   IF field_name IN ('client_id','owner_id','receiving_party_id') OR right(field_name,10)='_client_id' THEN
     PERFORM clinic_require(EXISTS(SELECT FROM owners WHERE tenant_id=t AND id=(d->>field_name)::uuid),
       'Choose an owner in this clinic.','P4000','REGISTER_OWNER',field_name);
   ELSIF field_name ~ '(_staff_id|_clinician_id|^staff_id|^anesthetic_lead_id|^authorized_issuer_id)$' THEN
     PERFORM clinic_require(EXISTS(SELECT FROM app_users WHERE tenant_id=t AND active AND id=(d->>field_name)::uuid),
       'Choose an active staff member.','P4000','INVALID_STAFF',field_name);
   END IF;
 END LOOP;
 IF action_name IN ('surgery','scheduleDental') OR (action_name='startPlan' AND d?'consent_id') THEN
   PERFORM clinic_require(register_consent(t,pet,d->>'consent_id'),'Verify consent for this patient.','P4009','CONSENT_REQUIRED','consent_id');
 END IF;
 IF register_kind(m,d) IS NOT NULL THEN
   saved:=register_work(src,who,action_name,cmd->'command');
   linked:=(saved->>'id')::uuid; target:=linked; dest:=saved->>'state';
 ELSE
   PERFORM clinic_require(NOT cmd?'command' AND length(reason) BETWEEN 2 AND 600,
     'Enter a decision or reference.','P4000','INVALID_NOTE','note');
   SELECT s.destination INTO STRICT dest FROM register_steps() s WHERE s.module=m AND s.prior=coalesce(last_event.state,'') AND s.action=action_name;
   IF action_name='owner' THEN
     PERFORM clinic_require(length(d->>'display_name')<=200 AND length(coalesce(d->>'phone',''))<=60 AND length(coalesce(d->>'email',''))<=254,
       'Check owner contact details.','P4000','INVALID_OWNER','display_name');
     target:=gen_random_uuid();
     INSERT INTO owners(id,tenant_id,name,phone,email) VALUES(target,t,d->>'display_name',coalesce(d->>'phone',''),coalesce(d->>'email',''));
   ELSIF action_name='animal' THEN
     PERFORM clinic_require(d?'owner_id' AND length(d->>'name')<=200 AND length(d->>'species')<=80
       AND length(coalesce(d->>'breed',''))<=120 AND length(coalesce(d->>'sex',''))<=60
       AND length(coalesce(d->>'alerts',''))<=200
       AND (NOT d?'birth_date' OR (d->>'birth_date')::date<=(now() AT TIME ZONE desk_zone(t,t))::date)
       AND EXISTS(SELECT FROM master_entries WHERE tenant_id=t AND active AND kind='species' AND lower(name)=lower(d->>'species')),
       'Check owner, species, birth date and alerts.','P4000','INVALID_PATIENT','owner_id');
     target:=gen_random_uuid();
     INSERT INTO animals(id,tenant_id,owner_id,name,species,breed,sex,birth_date,alerts)
     VALUES(target,t,(d->>'owner_id')::uuid,d->>'name',d->>'species',coalesce(d->>'breed',''),coalesce(d->>'sex','unknown'),
       (d->>'birth_date')::date,CASE WHEN d?'alerts' THEN jsonb_build_array(d->>'alerts') ELSE '[]'::jsonb END);
   ELSIF action_name='product' THEN
     INSERT INTO master_entries(tenant_id,kind,code,name,notes)
     VALUES(t,'products',upper(d->>'product_code'),btrim(d->>'product_name'),d->>'stock_unit') RETURNING id INTO target;
   ELSIF action_name IN ('admit','prepare','chart','handover','schedule','scheduleDental','administer') THEN
     target:=register_ward(src,who,action_name,reason,request,cmd->>'taskKind');
   ELSIF action_name='cashClose' THEN
     branch_id:=(cmd->>'branch')::uuid;
     PERFORM clinic_require(clinic_currency(t,branch_id)=d->>'currency' AND d->>'method'='Cash',
       'Check branch, currency and cash method.','P4009','REGISTER_CONTEXT','branch');
     saved:=desk_finance(t,branch_id,who,jsonb_build_object('action','close','day',cmd->>'day',
       'opening',cmd->>'opening','amount',d->>'amount','note',reason));
     target:=(saved->>'id')::uuid;
   ELSIF action_name='reserve' THEN
     PERFORM clinic_require(clinic_currency(t,(d->>'branch_id')::uuid) IS NOT NULL
       AND (d->>'available_from')::timestamptz < (d->>'available_until')::timestamptz
       AND NOT EXISTS(SELECT FROM register_events e
         WHERE e.tenant_id=t AND e.action='reserve' AND e.source_document->'data'->>'branch_id'=d->>'branch_id'
           AND lower(e.source_document->'data'->>'resource_name')=lower(d->>'resource_name')
           AND (e.source_document->'data'->>'available_from')::timestamptz < (d->>'available_until')::timestamptz
           AND (e.source_document->'data'->>'available_until')::timestamptz > (d->>'available_from')::timestamptz
           AND NOT EXISTS(SELECT FROM register_events n WHERE n.tenant_id=t AND n.record_id=e.record_id AND n.step>e.step)),
       'Check the resource, branch and time window.','P4009','RESOURCE_CONFLICT','available_from');
     info:=jsonb_build_object('assigned',coalesce((d->>'staff_id')::uuid,who),'due',d->>'available_until');
   ELSIF action_name='consent' THEN
     PERFORM clinic_require(d?'signature_evidence' AND (d->>'decided_at')::timestamptz<=now()
       AND src.status='authorized' AND EXISTS(SELECT FROM animals WHERE tenant_id=t AND id=pet AND owner_id::text=d->>'decision_maker_client_id'),
       'Check the owner, authorization, signature and decision time.','P4009','CONSENT_REQUIRED','signature_evidence');
   ELSIF action_name='submitIntake' THEN
     PERFORM clinic_require(NOT d?'appointment_id' OR EXISTS(SELECT FROM module_records WHERE tenant_id=t AND id=(d->>'appointment_id')::uuid
       AND module_id='appointments' AND data->>'patient_id'=pet::text AND status NOT IN ('cancelled','no_show')),
       'Choose this patient’s appointment.','P4009','REGISTER_CONTEXT','appointment_id');
   ELSIF action_name='confirmProblem' AND d?'source_encounter_id' THEN
     PERFORM clinic_require(EXISTS(SELECT FROM clinic_entries WHERE tenant_id=t AND id=(d->>'source_encounter_id')::uuid
       AND patient=pet AND kind='encounter'),'Check the source encounter.','P4009','REGISTER_CONTEXT','source_encounter_id');
   ELSIF action_name IN ('restrict','custody') THEN
     ref:=(d->>'patient_or_group_id')::uuid;
     PERFORM clinic_require(EXISTS(SELECT FROM animals WHERE tenant_id=t AND id=ref) OR EXISTS(
       SELECT FROM module_records WHERE tenant_id=t AND module_id='animal_groups' AND id=ref),
       'Check the animal or group.','P4009','REGISTER_CONTEXT','patient_or_group_id');
     IF action_name='restrict' THEN
       PERFORM clinic_require(EXISTS(SELECT FROM clinic_entries WHERE tenant_id=t AND id=(d->>'treatment_event_id')::uuid
         AND kind IN ('treatment','dispense','prevention') AND patient=ref)
         OR EXISTS(SELECT FROM register_events e WHERE e.tenant_id=t AND e.record_id=ref AND e.work_id=(d->>'treatment_event_id')::uuid AND e.action='herd'),
         'Choose a treatment for this animal or group.','P4009','REGISTER_CONTEXT','treatment_event_id');
     END IF;
   ELSIF action_name='release' THEN
     PERFORM clinic_require(coalesce((last_event.source_document->'data'->>'permanent')::boolean,false)=false
       AND (last_event.source_document->'data'->>'earliest_release_at')::timestamptz<=now()
       AND (last_event.source_document->'data'->>'starts_at')::timestamptz<=now() AND d?'release_evidence',
       'Check the original restriction, release time and evidence.','P4009','RESTRICTION_ACTIVE','earliest_release_at');
   ELSIF action_name IN ('submitWitness','witness') THEN
     SELECT * INTO lot FROM clinic_entries WHERE tenant_id=t AND id=(d->>'source_event_id')::uuid;
   PERFORM clinic_require(FOUND AND lot.kind=CASE d->>'event_type' WHEN 'Receipt' THEN 'lot' WHEN 'Supply' THEN 'dispense'
       WHEN 'Return' THEN 'return' WHEN 'Wastage' THEN 'movement' WHEN 'Authorized adjustment' THEN 'movement'
       WHEN 'Administration' THEN 'movement' END AND lot.quantity=(d->>'quantity')::numeric
       AND lot.detail->>'product'=d->>'product_id' AND lot.branch::text=d->>'stock_location_id'
       AND CASE lot.kind WHEN 'dispense' THEN lot.detail->>'lot' WHEN 'lot' THEN lot.id::text
         WHEN 'return' THEN (SELECT detail->>'lot' FROM clinic_entries WHERE tenant_id=t AND id=lot.ref) ELSE lot.ref::text END=d->>'batch_id'
       AND d->>'witness_staff_id'<>d->>'authorized_staff_id'
       AND CASE WHEN action_name='witness' THEN last_event.actor<>who AND last_event.target_id=lot.id
         AND d=last_event.source_document->'data' AND d->>'witness_staff_id'=who::text
         ELSE d->>'authorized_staff_id'=who::text END,
       'Check the stock event, quantity, author and independent witness.','P4009','WITNESS_REQUIRED','source_event_id');
     target:=lot.id;
   ELSIF action_name='reconcileStock' THEN
     SELECT * INTO lot FROM clinic_entries WHERE tenant_id=t AND id=(d->>'source_event_id')::uuid AND kind='movement';
     PERFORM clinic_require(FOUND AND lot.ref::text=d->>'batch_id' AND lot.detail->>'product'=d->>'product_id'
       AND lot.quantity=(d->>'quantity')::numeric AND d?'reason' AND NOT EXISTS(SELECT FROM register_events
         WHERE tenant_id=t AND target_id=lot.id AND action='reconcileStock'),
       'Check the stock adjustment and reason.','P4009','REGISTER_MISMATCH','source_event_id');
     target:=lot.id;
   ELSIF action_name='hold' THEN
     info:=jsonb_build_object('batches','[]'::jsonb,'assigned',d->>'responsible_staff_id');
     FOREACH item IN ARRAY regexp_split_to_array(btrim(d->>'batch_ids'), '[,[:space:]]+') LOOP
       SELECT * INTO lot FROM clinic_entries WHERE tenant_id=t AND kind='lot' AND id=item::uuid AND detail->>'product'=d->>'product_id';
       PERFORM clinic_require(FOUND AND jsonb_array_length(info->'batches')<100,'Check the product and batch list.','P4009','REGISTER_BATCH','batch_ids');
       PERFORM service_save(t,lot.branch,who,jsonb_build_object('action','holdLot','id',lot.id,'version',lot.version,'note',reason));
       info:=jsonb_set(info,'{batches}',(info->'batches')||jsonb_build_array(lot.id));
     END LOOP;
   ELSIF action_name='reconcile' THEN
     PERFORM clinic_require(d?'reconciliation' AND NOT EXISTS(SELECT FROM jsonb_array_elements_text(last_event.result->'batches') b
       WHERE (SELECT action FROM branch_actions WHERE tenant_id=t AND subject=b.value::uuid AND action IN ('holdLot','releaseLot')
         ORDER BY created DESC,id LIMIT 1) IS DISTINCT FROM 'releaseLot'),
       'Reconcile every batch in Batch checks first.','P4009','LOT_HOLD_CONFLICT','batch_ids');
   ELSIF action_name='invite' THEN
     user_role:=CASE d->>'role' WHEN 'Veterinarian' THEN 'vet' WHEN 'Nurse / technician' THEN 'nurse'
       WHEN 'Reception' THEN 'reception' WHEN 'Pharmacy' THEN 'inventory' WHEN 'Billing' THEN 'billing' END;
     IF d->>'branch_scope'<>'clinic' THEN branch_id:=(d->>'branch_scope')::uuid; END IF;
     PERFORM clinic_require(user_role IS NOT NULL AND length(d->>'display_name')<=110 AND length(d->>'email')<=200
       AND d->>'email' ~ '^[^@[:space:]]+@[^@[:space:]]+[.][^@[:space:]]+$'
       AND (d->>'branch_scope'='clinic' OR clinic_currency(t,branch_id) IS NOT NULL)
       AND nullif(current_setting('app.share_hash',true),'') IS NOT NULL,
       'Check email, supported staff role and branch scope.','P4000','INVALID_INVITATION','role');
     target:=gen_random_uuid();
     INSERT INTO app_users(id,tenant_id,name,email,role,desk_branch,password_hash,active,invite_hash,invite_until)
     VALUES(target,t,d->>'display_name',lower(d->>'email'),user_role,branch_id,'!',false,current_setting('app.share_hash'),now()+interval '24 hours');
   ELSIF action_name='report' THEN
     PERFORM clinic_require((d->>'period_to')::date-(d->>'period_from')::date BETWEEN 0 AND 365
       AND coalesce(d->>'branch_scope','clinic')='clinic','Use a clinic period up to 366 days.','P4000','INVALID_PERIOD','period_to');
     SELECT jsonb_build_object('records',count(*),'transactions',count(e.record_id),'periodFrom',d->>'period_from','periodTo',d->>'period_to')
       INTO info FROM module_records mr LEFT JOIN register_events e ON e.tenant_id=t AND e.record_id=mr.id AND e.step=1
       WHERE mr.tenant_id=t AND mr.created_at>=((d->>'period_from')::date::timestamp AT TIME ZONE desk_zone(t,t))
         AND mr.created_at<(((d->>'period_to')::date+1)::timestamp AT TIME ZONE desk_zone(t,t));
   END IF;
   PERFORM clinic_require(CASE action_name
     WHEN 'isolate' THEN d?'approved_precautions'
     WHEN 'returnCare' THEN d?'specialist_response' AND d?'return_care_owner'
     WHEN 'closeIncident' THEN d?'investigation' AND d?'actions'
     WHEN 'fulfilPrivacy' THEN d?'delivery_evidence'
     WHEN 'approveChange' THEN d?'plan'
     WHEN 'verifyChange' THEN d?'verification_evidence'
     WHEN 'finishSpecialty' THEN d?'outcomes'
     WHEN 'reviewIntake' THEN d?'review_notes'
     ELSE true END,'Complete the required evidence in the source record.','P4009','REGISTER_EVIDENCE','data');
   IF dest IN ('pending','active','approved','verified') THEN
     assigned:=coalesce((d->>'responsible_staff_id')::uuid,(d->>'referring_staff_id')::uuid,(d->>'witness_staff_id')::uuid,who);
     info:=info||jsonb_build_object('assigned',assigned,'due',d->>'review_due_at');
   END IF;
   saved:=jsonb_build_object('id',target,'label',src.title,'state',dest);
 END IF;
 INSERT INTO register_events(tenant_id,record_id,step,source_version,source_document,actor,request_id,action,state,note,work_id,target_id,result)
 VALUES(t,rid,coalesce(last_event.step,0)+1,src.version,jsonb_build_object('title',src.title,'status',src.status,'data',d),
   who,request,action_name,dest,reason,linked,target,info);
 RETURN saved;
END $$;

-- A later amendment may add outcome evidence but cannot reassign a transaction
-- to another patient, branch, owner, order, or controlled item.
CREATE FUNCTION protect_register_subject() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
 IF EXISTS(SELECT FROM register_events WHERE tenant_id=OLD.tenant_id AND record_id=OLD.id)
   AND EXISTS(SELECT FROM unnest(ARRAY['patient_id','dam_patient_id','patient_or_group_id','patient_or_household_id','patient_or_visit_group',
     'client_id','owner_id','payer_client_id','decision_maker_client_id','branch_id','admission_id','order_id','product_id','batch_ids',
     'source_event_id','treatment_event_id','scope','permanent','earliest_release_at','branch_scope','event_type','batch_number',
     'resource_type','resource_name','available_from','available_until','prescription_id','batch_id','occurrence_id','consent_id',
     'admission_or_encounter_id','admission_or_episode_id','supplier_client_id','recipient_client_id','decision_maker_client_id',
     'witness_staff_id','authorized_staff_id','patient_scope','amount','currency','method','quantity']) k
     WHERE OLD.data->k IS DISTINCT FROM NEW.data->k) THEN
   PERFORM clinic_require(false,'The subject of a linked transaction cannot change.','P4009','REGISTER_SUBJECT','data');
 END IF;
 RETURN NEW;
END $$;
CREATE TRIGGER register_subject BEFORE UPDATE OF data ON module_records FOR EACH ROW
 WHEN(OLD.module_id<>'appointments') EXECUTE FUNCTION protect_register_subject();
