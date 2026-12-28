DO $$
DECLARE t uuid:='11111111-1111-4111-8111-111111111111'; v uuid; p uuid; x uuid; st uuid;
 cfg jsonb; job jsonb; req jsonb; res jsonb; trace uuid:=gen_random_uuid();
BEGIN
 PERFORM set_config('app.tenant_id',t::text,true);
 SELECT id INTO STRICT v FROM app_users WHERE tenant_id=t AND role='vet';
 SELECT id INTO STRICT p FROM animals WHERE tenant_id=t AND name='Echo';
 cfg:=jsonb_build_object('actor',v);
 BEGIN
  PERFORM diagnostic_exchange(t,t,jsonb_build_object('actor',(SELECT id FROM app_users WHERE role='billing' LIMIT 1),'action','orders'),trace);
  RAISE EXCEPTION 'Billing role should be refused';
 EXCEPTION WHEN SQLSTATE 'P4003' THEN NULL; END;
 PERFORM set_config('app.actor_id',v::text,true);
 x:=operation_new(t,v,'lab',jsonb_build_object('patient',p,'provider',v,'branch',t,'name','LAB-DEVICE',
   'test',(SELECT id FROM master_entries WHERE kind='tests' LIMIT 1),'specimen',(SELECT id FROM master_entries WHERE kind='specimens' LIMIT 1)));
 PERFORM pg_temp.advance(x,'collected'); PERFORM pg_temp.advance(x,'processing');
 job:=desk_exchange(t,t,v,jsonb_build_object('action','queue','id',x,'version',3));
 SELECT z INTO STRICT req FROM jsonb_array_elements(diagnostic_exchange(t,t,cfg||'{"action":"orders"}',trace)->'items') z WHERE z->>'id'=job->>'id';
 ASSERT req#>>'{resource,id}'=x::text AND req#>>'{resource,subject,reference}'='Patient/'||p;
 req:=req||cfg||jsonb_build_object('action','report','priority','Urgent','resource',jsonb_build_object(
  'resourceType','DiagnosticReport','id','dev.01','status','final','subject',req#>'{resource,subject}','conclusion','Fictional',
  'basedOn',jsonb_build_array(jsonb_build_object('reference','ServiceRequest/'||x))));
 BEGIN
   PERFORM diagnostic_exchange(t,t,jsonb_set(req,'{resource,subject,reference}','"Patient/wrong"'),trace);
   RAISE EXCEPTION 'Mismatched report accepted';
 EXCEPTION WHEN SQLSTATE 'P4000' THEN NULL; END;
 res:=diagnostic_exchange(t,t,req,trace);
 ASSERT res->>'state'='review' AND diagnostic_exchange(t,t,req,trace)=res;
 ASSERT (SELECT count(*) FROM clinic_entries WHERE kind='result' AND ref=x AND state='review')=1;
 BEGIN
   PERFORM diagnostic_exchange(t,t,req||'{"priority":"Critical"}',trace);
   RAISE EXCEPTION 'Conflicting replay accepted';
 EXCEPTION WHEN SQLSTATE 'P4009' THEN NULL; END;
 st:=operation_new(t,v,'imaging',jsonb_build_object('branch',t,'patient',p,'provider',v,'method','CT','name','Study-Web'));
 PERFORM hospital_command(t,v,'imaging',jsonb_build_object('id',st,'version',1,'move','acquired'));
 SELECT z INTO STRICT req FROM jsonb_array_elements(diagnostic_exchange(t,t,cfg||'{"action":"studies"}',trace)->'items') z WHERE z->>'id'=st::text;
 req:=req||cfg||'{"action":"study","uid":"1.2.840.1111.3"}';
 BEGIN
   PERFORM diagnostic_exchange(t,t,req||'{"accession":"wrong"}',trace);
   RAISE EXCEPTION 'Mismatched study accepted';
 EXCEPTION WHEN SQLSTATE 'P4009' THEN NULL; END;
 res:=diagnostic_exchange(t,t,req,trace);
 ASSERT res->>'state'='review' AND diagnostic_exchange(t,t,req,trace)=res;
 ASSERT NOT EXISTS(SELECT FROM clinical_active_studies WHERE imaging=st);
 ASSERT EXISTS(SELECT FROM clinical_v2_rows(t,t,v,'{"action":"imaging"}') z WHERE z->>'id'=st::text AND z->>'suggestedUid'=req->>'uid');
 ASSERT NOT EXISTS(SELECT FROM jsonb_array_elements(diagnostic_exchange(t,t,cfg||'{"action":"studies"}',trace)->'items') z WHERE z->>'id'=st::text);
END $$;
