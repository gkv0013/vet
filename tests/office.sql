DO $office$
DECLARE t uuid:='11111111-1111-4111-8111-111111111111'; u uuid; v uuid; p uuid; first_id uuid:=gen_random_uuid();
 second_id uuid:=gen_random_uuid(); exp uuid; ticket uuid; addr uuid; lead uuid; c jsonb; out_doc jsonb;
 today date:=(now() AT TIME ZONE 'Asia/Kolkata')::date; view_name text;
BEGIN
 PERFORM set_config('app.tenant_id',t::text,true);
 PERFORM set_config('app.request_id',gen_random_uuid()::text,true);
 SELECT id INTO STRICT u FROM app_users WHERE email='a';
 SELECT id INTO STRICT v FROM app_users WHERE email='v';
 SELECT id INTO STRICT p FROM animals WHERE name='Echo';
 INSERT INTO app_users(id,tenant_id,name,email,role,password_hash) VALUES
  (first_id,t,'A','finance@example.invalid','billing','!'),(second_id,t,'B','operations@example.invalid','admin','!');
 c:=jsonb_build_object('action','rule','workflow','expense','threshold',50,'enabled',true,'reviewers',jsonb_build_array(first_id,second_id));
 PERFORM expansion_command(t,t,u,'office',c);
 exp:=operation_new(t,u,'expense',jsonb_build_object('branch',t,'amount',90,'reason','Test expense','name','OFFICE01'));
 SELECT id INTO STRICT ticket FROM office_reviews WHERE subject=exp AND status='pending';
 BEGIN PERFORM pg_temp.advance(exp,'posted'); RAISE EXCEPTION 'Skipped approvals';
 EXCEPTION WHEN SQLSTATE 'P4009' THEN NULL;END;
 c:=jsonb_build_object('action','vote','ticket',ticket,'step',0,'decision','approve','reason','Checked invoice');
 BEGIN PERFORM expansion_command(t,t,second_id,'office',c);RAISE EXCEPTION 'Approved out of turn';
 EXCEPTION WHEN SQLSTATE 'P4003' THEN NULL;END;
 PERFORM expansion_command(t,t,first_id,'office',c);
 BEGIN PERFORM expansion_command(t,t,first_id,'office',c);RAISE EXCEPTION 'Duplicate review';
 EXCEPTION WHEN SQLSTATE 'P4009' THEN NULL;END;
 PERFORM expansion_command(t,t,second_id,'office',c||'{"step":1}');
 PERFORM pg_temp.advance(exp,'posted');
 ASSERT (SELECT state FROM clinic_entries WHERE id=exp)='posted';
 c:=jsonb_build_object('action','saveReport','name','Expenses','from',today-1,'to',today,'dimension','day','metric','amount','kind','expense');
 out_doc:=expansion_command(t,t,u,'office',c);
 ASSERT EXISTS(SELECT FROM expansion_rows(t,t,u,'office',c||'{"action":"run"}'));
 out_doc:=jsonb_build_object('action','overview','reports',jsonb_build_array(out_doc->'id'));
 ASSERT EXISTS(SELECT FROM expansion_rows(t,t,u,'office',out_doc) card WHERE (card->>'records')::int>=1);
 ASSERT NOT EXISTS(SELECT FROM expansion_rows(t,t,second_id,'office',out_doc));
 ASSERT NOT EXISTS(SELECT FROM expansion_rows(t,t,v,'office','{"action":"reports"}'));
 BEGIN PERFORM expansion_rows(t,t,v,'office',c||'{"action":"run"}');RAISE EXCEPTION 'Leaked amount';
 EXCEPTION WHEN SQLSTATE 'P4003' THEN NULL;END;
 PERFORM set_config('app.site_digest',repeat('f',64),true);
 PERFORM operation_command(t,t,u,'{"action":"publish","reference":"Test","body":"General"}');
 PERFORM operation_public(t,repeat('f',64),jsonb_build_object('action','request','name','Test','contact','12345','animal','Pet',
   'reason','Dental','day',today,'consent',true,'key',gen_random_uuid()),gen_random_uuid());
 SELECT id INTO STRICT lead FROM operation_events WHERE kind='lead';
 c:=jsonb_build_object('action','advance','lead',lead,'stage','qualified','assigned',v,'note','Callback','due',today+1);
 PERFORM expansion_command(t,t,v,'office',c);
 BEGIN PERFORM expansion_command(t,t,v,'office',c);RAISE EXCEPTION 'Overwrote lead';
 EXCEPTION WHEN SQLSTATE 'P4009' THEN NULL;END;
 c:=jsonb_build_object('action','permission','patient',p,'enabled',true,'channel','SMS','reference','Fixture');
 addr:=(expansion_command(t,t,u,'office',c)->>'id')::uuid;
 PERFORM expansion_command(t,t,u,'office',jsonb_build_object('action','campaign','name','Reminder demo','channel','SMS',
  'start',now()+interval '1 day','body','Fictional','recipients',jsonb_build_array(addr)));
 ASSERT EXISTS(SELECT FROM clinic_entries WHERE detail?'campaignId' AND state='queued');
 PERFORM expansion_command(t,t,u,'office',c||'{"enabled":false}');
 ASSERT NOT EXISTS(SELECT FROM clinic_entries WHERE detail?'campaignId' AND state='queued');
 PERFORM set_config('app.portal_digest',repeat('c',64),true);
 PERFORM expansion_command(t,t,v,'office',jsonb_build_object('action','portal','patient',p,'evidence','Owner confirmed'));
 out_doc:=operation_public(t,repeat('c',64),'{"action":"page"}',gen_random_uuid());
 ASSERT out_doc->>'type'='portal' AND out_doc->>'name'='Echo' AND NOT out_doc?'token';
 PERFORM expansion_command(t,t,v,'office',jsonb_build_object('action','revokePortal','patient',p));
 BEGIN PERFORM operation_public(t,repeat('c',64),'{"action":"page"}',gen_random_uuid()); RAISE EXCEPTION 'Portal still active';
 EXCEPTION WHEN SQLSTATE 'P4004' THEN NULL;END;
 FOREACH view_name IN ARRAY string_to_array('reports staff rules reviews leads visits audience campaigns',' ') LOOP
  PERFORM * FROM expansion_rows(t,t,u,'office',jsonb_build_object('action',view_name,'patient',p,'channel','SMS'));
 END LOOP;
 RAISE NOTICE 'Verified sign-off gates, CRM, restricted reports, campaign revocation and patient portal.';
END $office$;
