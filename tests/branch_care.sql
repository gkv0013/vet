DO $ward$
DECLARE t uuid:='11111111-1111-4111-8111-111111111111'; b uuid; v uuid:=gen_random_uuid(); n uuid:=gen_random_uuid();
 admin uuid; patient uuid:=gen_random_uuid(); visit uuid:=gen_random_uuid(); stay uuid; product uuid:=gen_random_uuid();
 c jsonb; d jsonb; prescription uuid; med uuid; task uuid; plan_id uuid; k text;
BEGIN
 PERFORM set_config('app.tenant_id',t::text,true);
 PERFORM set_config('app.request_id',gen_random_uuid()::text,true);
 SELECT id INTO STRICT admin FROM app_users WHERE email='a';
 SELECT id INTO STRICT b FROM clinic_entries WHERE kind='branch' AND label='London';
 INSERT INTO app_users(id,tenant_id,name,email,role,password_hash,desk_branch) VALUES
  (v,t,'Branch vet','visit-vet@example.invalid','vet','!',b),(n,t,'Branch nurse','visit-nurse@example.invalid','nurse','!',b);
 INSERT INTO animals(id,tenant_id,name,owner_id,species,weight_kg,alerts)
  SELECT patient,t,'Ward example',owner_id,'Dog',5,'["Fixture alert"]' FROM animals WHERE name='Echo';
 INSERT INTO master_entries(id,tenant_id,kind,code,name) VALUES(product,t,'products','WARD-F','Fixture product');
 INSERT INTO module_records(tenant_id,id,module_id,title,status,data) VALUES(t,visit,'appointments','Example','confirmed',
  jsonb_build_object('branch_id',b,'patient_id',patient,'clinician_id',v,'starts_at',now(),'duration_minutes',30,'service','Fixture'));
 ASSERT EXISTS(SELECT FROM ward_v2_rows(t,b,n,'{"action":"visits"}') x WHERE x->>'id'=visit::text AND x->>'state'='confirmed');
 BEGIN PERFORM * FROM ward_v2_rows(t,t,v,'{"action":"visits"}');RAISE EXCEPTION 'Other site access';
 EXCEPTION WHEN SQLSTATE 'P4003' THEN NULL; END;
 BEGIN PERFORM * FROM ward_v2_rows(t,b,admin,'{"action":"stays"}');RAISE EXCEPTION 'Non-clinician access';
 EXCEPTION WHEN SQLSTATE 'P4003' THEN NULL; END;
 c:=jsonb_build_object('id',visit,'version',1,'action','arrive','checked',true);
 PERFORM ward_v2_command(t,b,n,c);
 BEGIN PERFORM ward_v2_command(t,b,n,c);RAISE EXCEPTION 'Stale check-in';
 EXCEPTION WHEN SQLSTATE 'P4009' THEN NULL; END;
 c:=c||'{"version":2,"queueVersion":1,"action":"call"}';
 PERFORM ward_v2_command(t,b,n,c);
 PERFORM ward_v2_command(t,b,n,c||'{"queueVersion":2,"action":"begin"}');
 c:=c||'{"queueVersion":3,"action":"startNote","reason":"Observation","body":"History","objective":"Exam","assessment":"Review","plan":"Observe"}';
 PERFORM ward_v2_command(t,b,v,c);
 c:=c||'{"encounterVersion":1,"action":"revise","body":"Revised history","note":"New history"}';
 PERFORM ward_v2_command(t,b,v,c);
 c:=c||'{"encounterVersion":2,"action":"admit","ward":"Test branch","bed":"B1"}'||jsonb_build_object('nurse',n);
 BEGIN PERFORM ward_v2_command(t,b,n,c); RAISE EXCEPTION 'Nurse admitted patient';
 EXCEPTION WHEN SQLSTATE 'P4003' THEN NULL; END;
 stay:=(ward_v2_command(t,b,v,c)->>'id')::uuid;
 ASSERT EXISTS (SELECT FROM operation_stays WHERE id=stay AND branch=b AND visit_id=visit);
 d:=jsonb_build_object('id',stay,'checked',true,'version',1,'action','schedule','type','observation','due',now(),'note','Review patient');
 task:=(ward_v2_command(t,b,n,d)->>'id')::uuid;
 PERFORM ward_v2_command(t,b,n,d||jsonb_build_object('action','outcome','version',2,'task',task,'taskVersion',1,'status','completed','actual',now()));
 prescription:=(clinical_v2_command(t,b,v,jsonb_build_object('action','prescribe','id',patient,'patientVersion',1,'product',product,
   'quantity',4,'through',current_date+10,'route','Example route','frequency','Example only','body','Fixture instruction'))->>'id')::uuid;
 PERFORM clinical_v2_command(t,b,v,jsonb_build_object('action','authorise','id',prescription,'version',1,'patientVersion',1,'checked',true));
 d:=jsonb_build_object('id',stay,'checked',true,'version',3,'action','dose','patientVersion',1,'order',prescription,'orderVersion',2,
    'due',now(),'dose','1.25','unit','fixture','note','Observe');
 med:=(ward_v2_command(t,b,v,d)->>'id')::uuid;
 BEGIN PERFORM ward_v2_command(t,b,v,d||'{"version":4}'); RAISE EXCEPTION 'Duplicated dose';
 EXCEPTION WHEN SQLSTATE 'P4009' THEN NULL; END;
 BEGIN UPDATE care_tasks SET status='completed',actual_at=now(),recorded_at=now() WHERE id=med; RAISE EXCEPTION 'Bypassed medication checks';
 EXCEPTION WHEN SQLSTATE 'P4009' THEN NULL; END;
 d:=d||jsonb_build_object('version',4,'task',med,'action','administer','taskVersion',1,'route','Example route',
   'status','completed','actual',now(),'note','Fixture event');
 BEGIN PERFORM ward_v2_command(t,b,n,d||'{"dose":"2"}'); RAISE EXCEPTION 'Wrong quantity accepted';
 EXCEPTION WHEN SQLSTATE 'P4009' THEN NULL; END;
 BEGIN PERFORM ward_v2_command(t,b,n,d||'{"unit":"different"}'); RAISE EXCEPTION 'Wrong unit accepted';
 EXCEPTION WHEN SQLSTATE 'P4009' THEN NULL; END;
 BEGIN UPDATE animals SET alerts='[]' WHERE id=patient;
  PERFORM ward_v2_command(t,b,n,d); RAISE EXCEPTION 'Changed alerts accepted';
 EXCEPTION WHEN SQLSTATE 'P4009' THEN NULL; END;
 PERFORM ward_v2_command(t,b,n,d);
 ASSERT (SELECT status='completed' AND performed_by='Branch nurse' FROM care_tasks WHERE id=med);
 d:=jsonb_build_object('id',stay,'checked',true,'version',5,'action','plan','assigned',v,'medicines','Fixture reconciliation',
   'instructions','Example only','due',current_date+2,'followUp','Call owner');
 plan_id:=(ward_v2_command(t,b,v,d)->>'id')::uuid;
 d:=jsonb_build_object('id',stay,'version',6,'action','depart','planId',plan_id,'checked',true,'note','Verified discussion');
 BEGIN PERFORM ward_v2_command(t,b,n,d);RAISE EXCEPTION 'No owner discussion';
 EXCEPTION WHEN SQLSTATE 'P4009' THEN NULL; END;
 PERFORM ward_v2_command(t,b,n,d||'{"action":"informed"}');
 d:=d||'{"version":7}';
 BEGIN PERFORM ward_v2_command(t,b,n,d);RAISE EXCEPTION 'Unsigned note';
 EXCEPTION WHEN SQLSTATE 'P4009' THEN NULL; END;
 PERFORM ward_v2_command(t,b,v,c||'{"action":"sign"}');
 PERFORM ward_v2_command(t,b,v,c||'{"action":"addendum","encounterVersion":3,"note":"Clarification"}');
 PERFORM ward_v2_command(t,b,v,c||'{"action":"closeVisit","encounterVersion":4}');
 BEGIN PERFORM ward_v2_command(t,b,n,d);RAISE EXCEPTION 'Open medication order accepted';
 EXCEPTION WHEN SQLSTATE 'P4009' THEN NULL; END;
 PERFORM clinical_v2_command(t,b,v,jsonb_build_object('action','stop','id',prescription,'version',2,'note','Fixture order closed'));
 PERFORM ward_v2_command(t,b,n,d);
 ASSERT (SELECT stage='discharged' AND disposition='routine' FROM admissions WHERE id=stay);
 ASSERT (SELECT status='completed' FROM module_records WHERE id=visit);
 d:=d||'{"action":"followed","version":8,"note":"Continuing care reviewed"}';
 PERFORM ward_v2_command(t,b,v,d);
 ASSERT EXISTS(SELECT FROM ward_v2_rows(t,b,n,'{"action":"continuing"}') x WHERE x->>'outcome'='Continuing care reviewed');
 FOREACH k IN ARRAY ARRAY['visits','stays','continuing','tasks','orders','clinicians','nurses','chart'] LOOP
  PERFORM * FROM ward_v2_rows(t,b,v,jsonb_build_object('action',k,'id',stay));
 END LOOP;
 RAISE NOTICE 'Verified branch arrival, EMR, admission, dose checks, discharge and continuing care.';
END $ward$;
