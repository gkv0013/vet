-- Run as the restricted test role against the existing fictional fixtures.
CREATE FUNCTION pg_temp.document(m text,d jsonb) RETURNS uuid LANGUAGE sql AS $$
 INSERT INTO module_records(id,tenant_id,module_id,title,status,data)
 VALUES(gen_random_uuid(),current_setting('app.tenant_id')::uuid,m,'Source','draft',d) RETURNING id
$$;
CREATE FUNCTION pg_temp.act(who uuid,rid uuid,act text,fields jsonb DEFAULT NULL,step int DEFAULT 0) RETURNS jsonb LANGUAGE sql AS $$
 SELECT register_command(tenant_id,who,module_id,id,jsonb_build_object('action',act,'version',version,'step',step)||
  CASE WHEN fields IS NULL THEN '{"note":"Checked evidence"}'::jsonb ELSE jsonb_build_object('command',jsonb_build_object('fields',fields)) END)
 FROM module_records WHERE id=rid
$$;
DO $test$
DECLARE
 t uuid:='11111111-1111-4111-8111-111111111111'; other uuid:='22222222-2222-4222-8222-222222222222';
 adm uuid; vet uuid; nurse uuid; pet uuid; client uuid; doc uuid; target uuid; product uuid; supplier uuid;
 tariff uuid; invoice uuid; ord uuid; lot uuid; rx uuid; stay uuid; task uuid; data jsonb; ctx jsonb; n int; info jsonb;
BEGIN
 PERFORM set_config('app.tenant_id',t::text,true);
 PERFORM set_config('app.request_id',gen_random_uuid()::text,true);
 SELECT id INTO STRICT adm FROM app_users WHERE tenant_id=t AND email='a';
 SELECT id INTO STRICT vet FROM app_users WHERE tenant_id=t AND email='v';
 SELECT id INTO STRICT nurse FROM app_users WHERE tenant_id=t AND email='n';
 PERFORM set_config('app.actor_id',adm::text,true);
 SELECT id INTO STRICT tariff FROM master_entries WHERE kind='tariffs' AND code='V';
 SELECT id INTO STRICT product FROM master_entries WHERE kind='products' AND code='P';
 SELECT id INTO STRICT supplier FROM master_entries WHERE kind='suppliers' AND code='S';
 doc:=pg_temp.document('clients','{"display_name":"Register owner"}');
 ASSERT (register_view(t,adm,'clients',doc)->'actions'->0->>'action')='owner';
 BEGIN PERFORM register_command(t,adm,'clients',doc,'{"version":2,"step":0,"action":"owner","note":"bad"}');
  RAISE EXCEPTION 'stale document accepted'; EXCEPTION WHEN SQLSTATE 'P4009' THEN NULL; END;
 client:=(pg_temp.act(adm,doc,'owner')->>'id')::uuid;
 ASSERT EXISTS(SELECT FROM owners WHERE id=client);
 BEGIN PERFORM pg_temp.act(adm,doc,'owner'); RAISE EXCEPTION 'duplicate owner'; EXCEPTION WHEN SQLSTATE 'P4009' THEN NULL; END;
 BEGIN UPDATE register_events SET note='changed' WHERE record_id=doc; RAISE EXCEPTION 'mutable history'; EXCEPTION WHEN SQLSTATE '42501' OR SQLSTATE 'P4009' THEN NULL; END;
 doc:=pg_temp.document('patients',jsonb_build_object('name','Example','species','Dog','owner_id',client));
 pet:=(pg_temp.act(adm,doc,'animal')->>'id')::uuid;
 ctx:=jsonb_build_object('patient',pet,'branch',t,'provider',vet);
 doc:=pg_temp.document('invoices',jsonb_build_object('payer_client_id',client,'currency','INR'));
 data:=ctx||jsonb_build_object('lines',jsonb_build_array(jsonb_build_object('tariff',tariff,'qty',2)));
 invoice:=(pg_temp.act(adm,doc,'invoice',data)->>'id')::uuid;
 PERFORM pg_temp.advance(invoice,'issued');
 ASSERT register_view(t,adm,'invoices',doc)->'work'->>'state'='issued';
 ASSERT jsonb_array_length(register_view(t,adm,'invoices',doc)->'actions')=0;
 doc:=pg_temp.document('payments',jsonb_build_object('payer_client_id',client,'event_type','Payment','method','Cash','currency','INR','amount',15));
 data:=jsonb_build_object('ref',invoice,'name','register payment','method','Cash','amount',15);
 SELECT count(*) INTO n FROM clinic_journal;
 BEGIN PERFORM pg_temp.act(adm,doc,'payment',data||'{"amount":10}');
  RAISE EXCEPTION 'payment mismatch accepted'; EXCEPTION WHEN SQLSTATE 'P4009' THEN NULL; END;
 ASSERT (SELECT count(*) FROM clinic_journal)=n AND NOT EXISTS(SELECT FROM register_events WHERE record_id=doc);
 PERFORM pg_temp.act(adm,doc,'payment',data);
 ASSERT (SELECT count(*) FROM clinic_journal)>n;
 ord:=pg_temp.add_item('purchase',jsonb_build_object('branch',t,'product',product,'supplier',supplier,'quantity',10,'price',10,'name','register PO'));
 PERFORM pg_temp.advance(ord,'approved');
 lot:=pg_temp.add_item('lot',jsonb_build_object('ref',ord,'name','register LOT','quantity',10,'through',current_date+30));
 doc:=pg_temp.document('prescriptions',jsonb_build_object('patient_id',pet,'medicine','P','quantity_authorized',3,'route','demo','frequency','demo'));
 data:=ctx||jsonb_build_object('product',product,'quantity',3,'body','Example','route','demo','frequency','demo');
 BEGIN PERFORM pg_temp.act(adm,doc,'prescription',data); RAISE EXCEPTION 'admin prescribed'; EXCEPTION WHEN SQLSTATE 'P4003' THEN NULL; END;
 rx:=(pg_temp.act(vet,doc,'prescription',data)->>'id')::uuid;
 PERFORM set_config('app.actor_id',vet::text,true);
 PERFORM pg_temp.advance(rx,'authorised');
 doc:=pg_temp.document('dispensing',jsonb_build_object('patient_id',pet,'quantity',2,'prescription_id',rx,'batch_id',lot,'product_id',product));
 data:=jsonb_build_object('ref',rx,'lot',lot,'quantity',2,'name','register supply');
 BEGIN PERFORM pg_temp.act(vet,doc,'dispense',data||'{"quantity":1}'); RAISE EXCEPTION 'mismatched supply'; EXCEPTION WHEN SQLSTATE 'P4009' THEN NULL; END;
 ASSERT (SELECT available FROM clinic_stock WHERE clinic_stock.lot=(data->>'lot')::uuid AND branch=t)=10;
 PERFORM pg_temp.act(vet,doc,'dispense',data);
 ASSERT (SELECT state FROM clinic_entries WHERE id=rx)='partial';
 SELECT work_id INTO target FROM register_events WHERE record_id=doc;
 doc:=pg_temp.document('controlled_drugs',jsonb_build_object('event_type','Supply','product_id',product,
   'batch_id',lot,'stock_location_id',t,'quantity',2,'source_event_id',target,'authorized_staff_id',vet,'witness_staff_id',nurse));
 PERFORM pg_temp.act(vet,doc,'submitWitness');
 BEGIN PERFORM pg_temp.act(vet,doc,'witness',NULL,1); RAISE EXCEPTION 'self-witness'; EXCEPTION WHEN SQLSTATE 'P4009' THEN NULL; END;
 PERFORM pg_temp.act(nurse,doc,'witness',NULL,1);
 ASSERT (SELECT available FROM clinic_stock WHERE clinic_stock.lot=(data->>'lot')::uuid AND branch=t)=8;
 doc:=pg_temp.document('stock_recalls',jsonb_build_object('product_id',product,'batch_ids',lot));
 PERFORM pg_temp.act(adm,doc,'hold');
 BEGIN PERFORM pg_temp.add_item('dispense',data||'{"quantity":1,"name":"held register supply"}');
  RAISE EXCEPTION 'held stock dispensed'; EXCEPTION WHEN SQLSTATE 'P4009' THEN NULL; END;
 doc:=pg_temp.document('inpatient_admissions',jsonb_build_object('patient_id',pet,'branch_id',t,'ward','General','admission_reason','Test'));
 stay:=(pg_temp.act(vet,doc,'admit')->>'id')::uuid;
 doc:=pg_temp.document('inpatient_care',jsonb_build_object('patient_id',pet,'admission_id',stay,'order_id',rx,'timing_type','Immediate','care_action','Example'));
 task:=(register_command(t,vet,'inpatient_care',doc,'{"version":1,"step":0,"action":"schedule","taskKind":"medication","note":"reviewed"}')->>'id')::uuid;
 doc:=pg_temp.document('medication_administrations',jsonb_build_object('patient_id',pet,'occurrence_id',task,'order_id',rx,'product_id',product,
   'performed_by_staff_id',nurse,'actual_quantity',1,'quantity_unit','unit','route','demo','administered_at',now()));
 PERFORM pg_temp.act(nurse,doc,'administer');
 ASSERT (SELECT status FROM care_tasks WHERE id=task)='completed';
 doc:=pg_temp.document('problems',jsonb_build_object('patient_id',pet,'responsible_staff_id',vet));
 PERFORM pg_temp.act(vet,doc,'confirmProblem');
 BEGIN UPDATE module_records SET data='{}' WHERE id=doc; RAISE EXCEPTION 'patient changed'; EXCEPTION WHEN SQLSTATE 'P4009' THEN NULL; END;
 BEGIN PERFORM pg_temp.act(nurse,doc,'resolveProblem',NULL,1); RAISE EXCEPTION 'nurse resolved'; EXCEPTION WHEN SQLSTATE 'P4003' THEN NULL; END;
 PERFORM pg_temp.act(vet,doc,'resolveProblem',NULL,1);
 ASSERT jsonb_array_length(register_view(t,vet,'problems',doc)->'history')=2;
 doc:=pg_temp.document('consents',jsonb_build_object('patient_id',pet,'decision_maker_client_id',client,'decided_at',now(),'signature_evidence','Demo'));
 UPDATE module_records SET status='authorized' WHERE id=doc;
 PERFORM pg_temp.act(vet,doc,'consent');
 ASSERT register_consent(t,pet,doc::text);
 PERFORM pg_temp.act(vet,doc,'withdraw',NULL,1);
 ASSERT NOT register_consent(t,pet,doc::text);
 doc:=pg_temp.document('observations',jsonb_build_object('patient_id',pet,'performed_by_staff_id',nurse,
   'source','Direct observation','admission_or_encounter_id',stay,'observed_at',now(),'observation_name','Weight','value',10,'unit','kg'));
 PERFORM pg_temp.act(nurse,doc,'chart');
 ASSERT EXISTS(SELECT FROM ward_observations WHERE admission_id=stay AND readings->>'weightKg'='10');
 doc:=pg_temp.document('handovers',jsonb_build_object('patient_id',pet,'admission_or_episode_id',stay,'outgoing_staff_id',vet,
   'incoming_staff_id',nurse,'clinical_summary','Demo','outstanding_work','Review'));
 PERFORM pg_temp.act(vet,doc,'handover');
 ASSERT EXISTS(SELECT FROM handovers WHERE admission_id=stay AND to_staff_id=nurse AND accepted_at IS NULL);
 doc:=pg_temp.document('discharges',jsonb_build_object('patient_id',pet,'admission_or_encounter_id',stay));
 PERFORM pg_temp.act(vet,doc,'prepare');
 ASSERT EXISTS(SELECT FROM admissions WHERE id=stay AND stage='discharge_preparation' AND discharged_at IS NULL);
 data:=jsonb_build_object('branch_id',t,'resource_type','Room','resource_name','Room 9','available_from',now(),'available_until',now()+interval '2 hours');
 doc:=pg_temp.document('resources_staffing',data);
 target:=pg_temp.document('resources_staffing',data);
 PERFORM pg_temp.act(adm,doc,'reserve');
 BEGIN PERFORM pg_temp.act(adm,target,'reserve'); RAISE EXCEPTION 'double reservation'; EXCEPTION WHEN SQLSTATE 'P4009' THEN NULL; END;
 PERFORM pg_temp.act(adm,doc,'freeResource',NULL,1);
 PERFORM pg_temp.act(adm,target,'reserve');
 doc:=pg_temp.document('payments','{"event_type":"Cash close","method":"Cash","currency":"INR","amount":25}');
 ASSERT register_view(t,adm,'payments',doc)->'actions'->0->>'action'='cashClose';
 PERFORM register_command(t,adm,'payments',doc,jsonb_build_object('version',1,'step',0,'action','cashClose','branch',t,
    'day',current_date-8,'opening','0','note','counted'));
 ASSERT EXISTS(SELECT FROM desk_records WHERE business_day=current_date-8 AND kind='close');
 doc:=pg_temp.document('reports_quality',jsonb_build_object('period_from',current_date-10,'period_to',current_date+1));
 PERFORM pg_temp.act(adm,doc,'report');
 ASSERT (register_view(t,adm,'reports_quality',doc)->'history'->0->'result'->>'transactions')::int>0;
 PERFORM set_config('app.share_hash','test-hash',true);
 doc:=pg_temp.document('users_permissions',jsonb_build_object('display_name','New staff','email','tester@demo.test','role','Reception','branch_scope',t));
 target:=(pg_temp.act(adm,doc,'invite')->>'id')::uuid;
 ASSERT EXISTS(SELECT FROM app_users WHERE id=target AND NOT active AND invite_hash='test-hash' AND desk_branch=t);
 ASSERT register_view(t,adm,'users_permissions',doc)::text NOT LIKE '%test-hash%';
 doc:=pg_temp.document('platform_operations',jsonb_build_object('plan','Demo plan','responsible_staff_id',adm));
 PERFORM pg_temp.act(adm,doc,'requestChange');
 PERFORM pg_temp.act(adm,doc,'approveChange',NULL,1);
 BEGIN PERFORM pg_temp.act(adm,doc,'verifyChange',NULL,2); RAISE EXCEPTION 'no evidence'; EXCEPTION WHEN SQLSTATE 'P4009' THEN NULL; END;
 UPDATE module_records SET data=module_records.data||'{"verification_evidence":"Demo"}'::jsonb,version=version+1 WHERE id=doc;
 PERFORM pg_temp.act(adm,doc,'verifyChange',NULL,2);
 ASSERT (register_view(t,adm,'platform_operations',doc)->'history'->0->>'version')::int=2;
 PERFORM set_config('app.tenant_id',other::text,true);
 ASSERT NOT EXISTS(SELECT FROM register_events WHERE record_id=doc);
 BEGIN PERFORM register_command(other,vet,'problems',doc,'{"version":1,"step":0,"action":"confirmProblem","note":"wrong"}');
  RAISE EXCEPTION 'cross clinic action'; EXCEPTION WHEN SQLSTATE 'P4003' OR SQLSTATE 'P4004' THEN NULL; END;
 RAISE NOTICE 'Verified register commands, linked billing, rollback, pharmacy, ward actions, audit immutability, roles and isolation.';
END $test$;
