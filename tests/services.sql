DO $test$
DECLARE t uuid:='11111111-1111-4111-8111-111111111111'; a uuid; v uuid; d date; test text; u app_users; x jsonb; res uuid; args jsonb;
BEGIN
 PERFORM set_config('app.tenant_id',t::text,true);
 SELECT id INTO STRICT a FROM app_users WHERE tenant_id=t AND role='admin';
 SELECT * INTO STRICT u FROM app_users WHERE tenant_id=t AND role='vet'; v:=u.id;
 d:=(now() AT TIME ZONE desk_zone(t,t))::date;
 UPDATE app_users SET desk_branch=t WHERE id=v;
 x:=work_index(t,a,'purchase','{"q":"po1","status":"","site":""}',0);
 ASSERT jsonb_array_length(x->'rows')=1 AND NOT (x->'rows'->0?'share_hash');
 ASSERT jsonb_array_length(work_index(t,a,'purchase','{"q":"po1","status":"","site":""}',50)->'rows')=0;
 SELECT id INTO STRICT res FROM animals WHERE tenant_id=t AND name='Dust';
 args:=jsonb_build_object('action','family','consent','All pets demo','branch',t);
 PERFORM household_access(t,a,res,args,'example');
 x:=household_read(t,'example');
 ASSERT jsonb_array_length(x->'pets')>0 AND NOT (x->'pets'->0?'id') AND NOT (x->'pets'->0?'alerts');
 ASSERT household_read(t,'no') IS NULL;
 PERFORM household_access(t,a,res,args||'{"action":"revokeFamily"}','');
 ASSERT household_read(t,'example') IS NULL;
 FOREACH test IN ARRAY ARRAY['team','visits','contacts','rounds','timebook','materials','stockLog','remittance','settlements'] LOOP
   PERFORM * FROM service_rows(t,t,a,test,d-30,d+30,'',0,2);
 END LOOP;
 ASSERT (SELECT count(*)=1 FROM service_rows(t,t,v,'team',d,d,'',0,10));
 BEGIN PERFORM * FROM service_rows(t,t,v,'remittance',d,d,'',0,10);RAISE EXCEPTION 'Finance exposed';EXCEPTION WHEN SQLSTATE 'P4003' THEN NULL;END;
 args:=jsonb_build_object('id',v,'version',u.account_version,'note','Unit test');
 PERFORM service_save(t,t,v,args||'{"action":"clockIn"}');
 BEGIN PERFORM service_save(t,t,v,args||'{"action":"clockIn"}');RAISE EXCEPTION 'Duplicate shift';EXCEPTION WHEN SQLSTATE 'P4009' THEN NULL;END;
 PERFORM service_save(t,t,v,args||'{"action":"clockOut"}');
 x:=service_save(t,t,v,args||jsonb_build_object('action','leave','day',d+2));
 args:=jsonb_build_object('id',x->>'id','action','approveLeave','version',1,'note','Cover arranged');
 BEGIN PERFORM service_save(t,t,v,args);RAISE EXCEPTION 'Own leave approved';EXCEPTION WHEN SQLSTATE 'P4003' THEN NULL;END;
 PERFORM service_save(t,t,a,args);
 BEGIN PERFORM service_save(t,t,a,args);RAISE EXCEPTION 'Double approval';EXCEPTION WHEN SQLSTATE 'P4009' THEN NULL;END;
 SELECT item INTO STRICT x FROM service_rows(t,t,a,'remittance',d,d,'po1',0,1) item;
 args:=jsonb_build_object('action','supplierBill','version',x->'version','id',x->>'id','reference','Vendor1','amount','0.01','note','Reviewed');
 BEGIN PERFORM service_save(t,t,a,args);RAISE EXCEPTION 'Mismatch';EXCEPTION WHEN SQLSTATE 'P4009' THEN NULL;END;
 PERFORM service_save(t,t,a,args||jsonb_build_object('amount',x->>'amount'));
 SELECT item INTO STRICT x FROM service_rows(t,t,a,'materials',d,d,'',0,1) item;
 args:=jsonb_build_object('action','holdLot','version',x->'version','id',x->>'id','note','Check temperature');
 PERFORM service_save(t,t,a,args);
 BEGIN
  INSERT INTO clinic_entries(tenant_id,branch,kind,ref,actor,label,state,currency) VALUES(t,t,'movement',(x->>'id')::uuid,a,'Test','posted','INR');
  RAISE EXCEPTION 'Held stock issued';
 EXCEPTION WHEN SQLSTATE 'P4009' THEN ASSERT SQLERRM='This batch is on hold.'; END;
 PERFORM service_save(t,t,a,args||'{"action":"releaseLot"}');
 PERFORM set_config('app.tenant_id','22222222-2222-4222-8222-222222222222',true);
 ASSERT NOT EXISTS(SELECT FROM branch_actions);
 RAISE NOTICE 'Verified branch desk isolation, attendance, leave, supplier matching and batch holds.';
END $test$;
