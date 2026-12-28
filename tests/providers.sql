-- No external services or real owner contacts. The same lease can be
-- acknowledged more than once, but only with an identical result.
DO $provider$
DECLARE
 t uuid:='11111111-1111-4111-8111-111111111111'; london uuid; u uuid; v uuid; p uuid;
 sender uuid:=gen_random_uuid(); ac uuid; consent uuid; job_id uuid; msg uuid; req jsonb; res jsonb;
 take_sms jsonb:='{"action":"take","channel":"SMS"}'; trace uuid:=gen_random_uuid();
 today date:=(now() AT TIME ZONE 'Asia/Kolkata')::date;
BEGIN
 PERFORM set_config('app.tenant_id',t::text,true);
 PERFORM set_config('app.request_id',trace::text,true);
 SELECT id INTO STRICT u FROM app_users WHERE email='a';
 SELECT id INTO STRICT v FROM app_users WHERE email='v';
 SELECT id INTO STRICT london FROM clinic_entries WHERE kind='branch' AND label='London';
 SELECT id INTO STRICT p FROM animals WHERE name='Echo';
 PERFORM set_config('app.actor_id',u::text,true);
 ac:=operation_finance(t,t,u,jsonb_build_object('action','account','currency',clinic_currency(t,t),'reference','Fictional'));
 req:=jsonb_build_object('actor',u,'account',ac,'reference','Fixture feed',
   'lines',jsonb_build_array(jsonb_build_object('day',today,'amount','155.25','reference','P001')));
 BEGIN PERFORM office_statement(t,t,req||jsonb_build_object('actor',v),trace); RAISE EXCEPTION 'Vet imported feed';
 EXCEPTION WHEN SQLSTATE 'P4003' THEN NULL; END;
 BEGIN PERFORM office_statement(t,london,req,trace); RAISE EXCEPTION 'Cross-branch statement';
 EXCEPTION WHEN SQLSTATE 'P4000' THEN NULL; END;
 BEGIN PERFORM office_statement(t,t,req||'{"lines":{}}',trace); RAISE EXCEPTION 'Invalid statement shape';
 EXCEPTION WHEN SQLSTATE 'P4000' THEN NULL; END;
 res:=office_statement(t,t,req,trace);
 ASSERT res->>'state'='imported';
 ASSERT office_statement(t,t,req,gen_random_uuid())=res;
 ASSERT (SELECT count(*) FROM operation_events WHERE kind='feed' AND subject=ac AND id=(res->>'id')::uuid)=1;
 ASSERT (SELECT count(*) FROM audit_events WHERE request_id=trace AND action='statement.import')=1;
 ASSERT (SELECT count(*) FROM clinic_entries WHERE label='Fictional/P001' AND amount=155.25)=1;
 BEGIN PERFORM office_statement(t,t,jsonb_set(req,'{lines,0,amount}','"155.26"'),trace); RAISE EXCEPTION 'Reused statement identifier';
 EXCEPTION WHEN SQLSTATE 'P4009' THEN NULL; END;
 INSERT INTO app_users(id,tenant_id,name,email,role,password_hash) VALUES(sender,t,'Test reception','provider@example.invalid','reception','!');
 UPDATE owners SET phone='+12025550100' WHERE id=(SELECT owner_id FROM animals WHERE id=p);
 req:=jsonb_build_object('action','permission','patient',p,'enabled',true,'channel','SMS','reference','Fictional consent');
 consent:=(expansion_command(t,t,sender,'office',req)->>'id')::uuid;
 req:=jsonb_build_object('action','campaign','name','Fictional SMS','channel','SMS','start',now(),
  'body','Fictional reminder','recipients',jsonb_build_array(consent));
 job_id:=(expansion_command(t,t,sender,'office',req)->>'id')::uuid;
 SELECT id INTO STRICT msg FROM clinic_entries WHERE kind='message' AND detail->>'campaignId'=job_id::text;
 ASSERT office_dispatch(t,london,take_sms,trace)->>'state'='empty';
 UPDATE app_users SET active=false WHERE id=sender;
 ASSERT office_dispatch(t,t,take_sms,trace)->>'state'='empty';
 UPDATE app_users SET active=true WHERE id=sender;
 res:=office_dispatch(t,t,take_sms,trace);
 ASSERT res->>'state'='taken' AND res->>'channel'='SMS' AND res->>'id'=msg::text;
 ASSERT res->>'recipient'='+12025550100' AND res->>'body'='Fictional reminder';
 ASSERT office_dispatch(t,t,take_sms,trace)->>'state'='empty';
 req:=jsonb_build_object('action','delivered','lease',res->>'lease','id',msg,'reference','SMS-0001');
 BEGIN
  PERFORM desk_exchange(t,t,sender,jsonb_build_object('action','queue','id',msg,'version',1));
  RAISE EXCEPTION 'Concurrent dispatch through test bridge';
 EXCEPTION WHEN SQLSTATE 'P4009' THEN NULL; END;
 UPDATE app_users SET active=false WHERE id=sender;
 BEGIN PERFORM office_dispatch(t,t,req,trace); RAISE EXCEPTION 'Disabled author acknowledged';
 EXCEPTION WHEN SQLSTATE 'P4003' THEN NULL; END;
 UPDATE app_users SET active=true WHERE id=sender;
 BEGIN PERFORM office_dispatch(t,london,req,trace); RAISE EXCEPTION 'Wrong branch acknowledged';
 EXCEPTION WHEN SQLSTATE 'P4004' THEN NULL; END;
 BEGIN PERFORM office_dispatch(t,t,req||jsonb_build_object('lease',gen_random_uuid()),trace); RAISE EXCEPTION 'Wrong lease';
 EXCEPTION WHEN SQLSTATE 'P4004' THEN NULL; END;
 res:=office_dispatch(t,t,req,trace);
 ASSERT res->>'state'='delivered' AND (SELECT state FROM clinic_entries WHERE id=msg)='delivered';
 ASSERT office_dispatch(t,t,req,gen_random_uuid())=res;
 ASSERT (SELECT count(*) FROM operation_events WHERE kind='dispatchResult' AND link=msg)=1;
 BEGIN PERFORM office_dispatch(t,t,req||'{"action":"failed"}',trace); RAISE EXCEPTION 'Reversed delivery';
 EXCEPTION WHEN SQLSTATE 'P4009' THEN NULL; END;
 BEGIN PERFORM office_dispatch(t,t,req||'{"reference":"SMS-0002"}',trace); RAISE EXCEPTION 'Changed evidence';
 EXCEPTION WHEN SQLSTATE 'P4009' THEN NULL; END;
 -- Simulate an earlier subscription still linked to a different owner.
 job_id:=operation_log(t,t,sender,'reminder',p,(SELECT id FROM owners WHERE id<>(SELECT owner_id FROM animals WHERE id=p) LIMIT 1),
   '{"state":"subscribe","method":"SMS","authority":"Prior permission"}');
 INSERT INTO clinic_entries(tenant_id,branch,actor,kind,state,label,patient,starts,currency,detail)
  VALUES(t,t,sender,'message','queued','Past subscription',p,now(),clinic_currency(t,t),
   jsonb_build_object('autoRule',job_id,'authority','Prior permission','method','SMS','body','Fictional reminder'));
 ASSERT office_dispatch(t,t,take_sms,trace)->>'state'='empty';
 req:=jsonb_build_object('action','campaign','name','Failed delivery','channel','SMS','start',now(),
  'body','Test failure','recipients',jsonb_build_array(consent));
 PERFORM expansion_command(t,t,sender,'office',req);
 res:=office_dispatch(t,t,take_sms,trace);
 ASSERT res->>'body'='Test failure';
 req:=jsonb_build_object('action','failed','lease',res->>'lease','id',res->>'id','reference','SMS-0020');
 res:=office_dispatch(t,t,req,trace);
 ASSERT res->>'state'='failed' AND office_dispatch(t,t,req,trace)=res;
 ASSERT office_dispatch(t,t,take_sms,trace)->>'state'='empty';
 RAISE NOTICE 'Verified statement replay, actor and branch checks, dispatch lease and conflicting acknowledgements.';
END $provider$;
