DO $online$
DECLARE t uuid:='11111111-1111-4111-8111-111111111111'; u uuid; v uuid;
 link text:=repeat('e',64); token text:=repeat('b',64); r jsonb; slot jsonb; req jsonb; reply jsonb; ack jsonb;
 trace uuid:=gen_random_uuid(); tm timestamptz:=(((now() AT TIME ZONE 'Asia/Kolkata')::date+49)+time '12:15') AT TIME ZONE 'Asia/Kolkata';
 d date:=(tm AT TIME ZONE 'Asia/Kolkata')::date; species_name text;
BEGIN
 PERFORM set_config('app.tenant_id',t::text,true);
 SELECT id INTO STRICT u FROM app_users WHERE email='a';
 SELECT id INTO STRICT v FROM app_users WHERE email='v';
 PERFORM set_config('app.actor_id',u::text,true);
 PERFORM set_config('app.request_id',trace::text,true);
 PERFORM set_config('app.site_digest',link,true);
 SELECT name INTO species_name FROM master_entries WHERE kind='species' AND active LIMIT 1;
 IF NOT FOUND THEN
   species_name:='Dog';
   INSERT INTO master_entries(tenant_id,kind,code,name) VALUES(t,'species','WEB',species_name);
 END IF;
 PERFORM operation_new(t,u,'shift',jsonb_build_object('branch',t,'provider',v,'start',tm,'end',tm+interval '2 hours','weeks',1,'minutes',30));
 PERFORM operation_command(t,t,u,'{"action":"publish","reference":"Web clinic","body":"Visit","online":true}');
 r:=operation_public(t,link,'{"action":"page"}',trace);
 ASSERT r->>'online'='true' AND r->'species'?species_name;
 r:=operation_public(t,link,jsonb_build_object('action','slots','day',d),trace);
 SELECT x INTO STRICT slot FROM jsonb_array_elements(r->'slots') x WHERE (x->>'starts')::timestamptz=tm;
 ASSERT NOT slot?'provider' AND NOT slot?'resource';
 req:=jsonb_build_object('action','reserve','day',d,'key',gen_random_uuid(),'animal','Test pet','species',species_name,
  'name','Fictional','reason','Consultation','contact','test-new@example.invalid','consent',true,'starts',tm,'shift',slot->'shift');
 r:=operation_public(t,link,req,trace);
 ASSERT r='{"state":"verification"}' AND r=operation_public(t,link,req,trace);
 BEGIN PERFORM operation_public(t,link,req||'{"animal":"Changed"}',trace); RAISE EXCEPTION 'Changed key accepted';
 EXCEPTION WHEN SQLSTATE 'P4009' THEN NULL; END;
 ASSERT NOT EXISTS(SELECT FROM owners WHERE email='test-new@example.invalid');
 -- Two independently verified clients selecting the same slot.
 PERFORM operation_public(t,link,req||jsonb_build_object('key',gen_random_uuid(),'contact','other@example.invalid'),trace);
 r:=booking_dispatch(t,t,jsonb_build_object('action','takeBooking','tokenHash',token),trace);
 ASSERT r->>'recipient'='test-new@example.invalid';
 ack:=jsonb_build_object('action','bookingSent','id',r->'id','lease',r->'lease','reference','offline-test');
 reply:=booking_dispatch(t,t,ack,trace);
 ASSERT booking_dispatch(t,t,ack,trace)=reply;
 r:=booking_dispatch(t,t,jsonb_build_object('action','takeBooking','tokenHash',repeat('d',64)),trace);
 ASSERT r->>'recipient'='other@example.invalid';
 ASSERT operation_public(t,token,'{"action":"page"}',trace)->>'type'='verification';
 r:=operation_public(t,token,'{"action":"confirmBooking","confirm":true}',trace);
 ASSERT r->>'state'='confirmed' AND operation_public(t,token,'{"action":"confirmBooking","confirm":true}',trace)=r;
 ASSERT EXISTS(SELECT FROM clinic_visits s JOIN animals a ON a.id::text=s.animal JOIN owners o ON o.id=a.owner_id
  WHERE o.email='test-new@example.invalid' AND s.begins=tm);
 BEGIN PERFORM operation_public(t,repeat('d',64),'{"action":"confirmBooking","confirm":true}',trace); RAISE EXCEPTION 'Lost slot booked';
 EXCEPTION WHEN SQLSTATE 'P4009' THEN NULL; END;
 ASSERT NOT EXISTS(SELECT FROM owners WHERE email='other@example.invalid');
 PERFORM operation_public(t,link,req||jsonb_build_object('key',gen_random_uuid(),'starts',tm+interval '30 min'),trace);
 PERFORM booking_dispatch(t,t,jsonb_build_object('action','takeBooking','tokenHash',repeat('a',64)),trace);
 ASSERT operation_public(t,repeat('a',64),'{"action":"confirmBooking","confirm":true}',trace)->>'state'='review';
 ASSERT (SELECT count(*) FROM owners WHERE email='test-new@example.invalid')=1;
 PERFORM operation_command(t,t,u,'{"action":"unpublish"}');
 BEGIN PERFORM operation_public(t,link,jsonb_build_object('action','slots','day',d),trace); RAISE EXCEPTION 'Unpublished slots visible';
 EXCEPTION WHEN SQLSTATE 'P4004' THEN NULL;END;
 RAISE NOTICE 'Verified booking availability, email proof, duplicate household review, collision and replay.';
END $online$;
