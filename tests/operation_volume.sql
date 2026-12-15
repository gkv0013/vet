-- Measure SQL directory reads using the same function and forced-RLS role as
-- the HTTP query. No clinic data escapes the surrounding rollback.
DO $test$
DECLARE t uuid:='11111111-1111-4111-8111-111111111111'; u uuid; client uuid; started timestamptz;
 request jsonb:='{"action":"patient"}'; n int; i int; timings float8[]:='{}'; tail float8;
BEGIN
 PERFORM set_config('app.tenant_id',t::text,true);
 SELECT id INTO STRICT u FROM app_users WHERE email='a';
 SELECT owner_id INTO STRICT client FROM animals WHERE name='Echo';
 INSERT INTO animals(id,tenant_id,owner_id,name,species)
 SELECT gen_random_uuid(),t,client,'Sample-'||lpad(seq::text,5,'0'),'Dog' FROM generate_series(1,10000) seq;
 FOR i IN 1..25 LOOP
  started:=clock_timestamp();
  SELECT count(*) INTO n FROM operation_page(t,t,u,request,'',i*50);
  ASSERT n=51;
  timings:=array_append(timings,extract(epoch FROM clock_timestamp()-started)*1000);
 END LOOP;
 SELECT percentile_cont(.95) WITHIN GROUP (ORDER BY value) INTO tail FROM unnest(timings) value;
 ASSERT (SELECT count(*) FROM operation_page(t,t,u,request,'Sample-10000',0))=1;
 ASSERT (SELECT count(*) FROM operation_page(t,t,u,'{"action":"branches"}','',0))>0;
 RAISE NOTICE 'Directory SQL, 10000 additional fictional patients, 25 sequential page reads, p95 % ms',round(tail::numeric,2);
END $test$;
