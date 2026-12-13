-- Run after operations.sql with its restricted role and fictional records.
DO $test$
DECLARE
 t uuid:='11111111-1111-4111-8111-111111111111'; who uuid; clinical uuid; pet uuid; visit uuid;
 slot_doc jsonb; lo date; cmd jsonb; receipt jsonb; encounter_id uuid; lab_id uuid; result_id uuid; prescription_id uuid;
BEGIN
 PERFORM set_config('app.tenant_id',t::text,true);
 SELECT id INTO STRICT who FROM app_users WHERE tenant_id=t AND role='admin';
 SELECT id INTO STRICT clinical FROM app_users WHERE tenant_id=t AND role='vet';
 SELECT id INTO STRICT pet FROM animals WHERE tenant_id=t AND name='Dust';
 SELECT (min(starts) AT TIME ZONE 'Asia/Kolkata')::date INTO lo FROM clinic_entries WHERE tenant_id=t AND kind='shift';
 PERFORM manage_booking(t,who,pet,'{"action":"issue"}','abc');
 slot_doc:=owner_booking(t,'abc',jsonb_build_object('action','slots','day',lo),gen_random_uuid(),'view');
 ASSERT jsonb_array_length(slot_doc->'slots')>0 AND NOT (slot_doc->'slots'->0?'provider');
 cmd:=jsonb_build_object('action','book','day',lo,'shift',slot_doc->'slots'->0->>'shift','starts',slot_doc->'slots'->0->>'starts');
 receipt:=owner_booking(t,'abc',cmd,gen_random_uuid(),'submit');
 ASSERT receipt->>'state'='confirmed';
 ASSERT owner_booking(t,'abc',cmd,gen_random_uuid(),'submit')=receipt;
 SELECT id INTO STRICT visit FROM module_records WHERE tenant_id=t AND module_id='appointments' AND data->>'booking_channel'='Owner portal';
 cmd:=jsonb_build_object('visitId',visit,'version',1);
 PERFORM manage_booking(t,who,pet,cmd||'{"action":"remind","consent":"demo","channel":"Phone"}','');
 ASSERT EXISTS(SELECT FROM clinic_entries WHERE kind='message' AND state='queued' AND detail->>'appointment'=visit::text);
 PERFORM manage_booking(t,who,pet,cmd||'{"action":"issue"}','def');
 slot_doc:=owner_booking(t,'def',jsonb_build_object('action','slots','day',lo),gen_random_uuid(),'view');
 ASSERT NOT EXISTS(SELECT FROM jsonb_array_elements(slot_doc->'slots') item WHERE item->>'starts'=slot_doc->>'current');
 ASSERT jsonb_array_length(slot_doc->'slots')>0;
 cmd:=jsonb_build_object('action','book','day',lo,'shift',slot_doc->'slots'->0->>'shift','starts',slot_doc->'slots'->0->>'starts');
 PERFORM owner_booking(t,'def',cmd,gen_random_uuid(),'reschedule');
 ASSERT (SELECT count(*) FROM clinic_entries WHERE kind='message' AND state='queued' AND detail->>'appointment'=visit::text)=1;
 PERFORM manage_booking(t,who,pet,jsonb_build_object('action','issue','visitId',visit,'version',2),'ghi');
 PERFORM owner_booking(t,'ghi','{"action":"cancel"}',gen_random_uuid(),'cancel');
 ASSERT (SELECT status FROM module_records WHERE id=visit)='cancelled';
 ASSERT NOT EXISTS(SELECT FROM clinic_entries WHERE kind='message' AND state='queued' AND detail->>'appointment'=visit::text);
 SELECT id INTO encounter_id FROM clinic_entries WHERE kind='encounter' AND state='signed' LIMIT 1;
 ASSERT encounter_id IS NOT NULL;
 SELECT jsonb_build_object('id',id,'version',version,'move','addendum','reason','Fictional correction') INTO cmd FROM clinic_entries WHERE id=encounter_id;
 BEGIN
   PERFORM hospital_command(t,who,'encounter',cmd);
   RAISE EXCEPTION 'Non-vet addendum accepted';
 EXCEPTION WHEN SQLSTATE 'P4003' THEN NULL; END;
 PERFORM hospital_command(t,clinical,'encounter',cmd);
 ASSERT EXISTS(SELECT FROM clinic_history WHERE entry_id=encounter_id AND event_name='addendum' AND clinical_note?'body');
 BEGIN
   PERFORM hospital_command(t,clinical,'encounter',cmd);
   RAISE EXCEPTION 'Stale addendum';
 EXCEPTION WHEN SQLSTATE 'P4009' THEN NULL; END;
 SELECT id INTO STRICT result_id FROM clinic_entries WHERE kind='result' AND state='signed';
 SELECT jsonb_build_object('id',id,'version',version,'move','communicated','reason','Demo callback') INTO cmd FROM clinic_entries WHERE id=result_id;
 PERFORM hospital_command(t,clinical,'result',cmd);
 ASSERT (SELECT state='communicated' FROM clinic_entries WHERE id=result_id);
 SELECT id INTO STRICT prescription_id FROM clinic_entries WHERE kind='prescription' AND state='partial';
 SELECT jsonb_build_object('id',id,'version',version,'move','stopped','reason','Demo stop') INTO cmd FROM clinic_entries WHERE id=prescription_id;
 PERFORM hospital_command(t,clinical,'prescription',cmd);
 ASSERT (SELECT state='stopped' AND detail->>'filled' IS NOT NULL FROM clinic_entries WHERE id=prescription_id);
 PERFORM set_config('app.tenant_id','22222222-2222-4222-8222-222222222222',true);
 ASSERT NOT EXISTS(SELECT FROM booking_access);
 RAISE NOTICE 'Hospital booking, reminder, sign-off, communication and stop checks passed.';
END $test$;
