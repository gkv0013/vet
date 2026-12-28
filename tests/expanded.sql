DO $test$
DECLARE tid_dummy int;
 t uuid:='11111111-1111-4111-8111-111111111111'; u uuid; v uuid; p uuid; prod uuid; vendor uuid; tariff uuid;
 batch uuid; tx uuid; tid uuid; offer uuid; rule uuid; ac uuid; c jsonb; res jsonb; d date:=(now() AT TIME ZONE 'Asia/Kolkata')::date;
BEGIN
 PERFORM set_config('app.tenant_id',t::text,true);
 SELECT id INTO STRICT u FROM app_users WHERE email='a';
 SELECT id INTO STRICT v FROM app_users WHERE email='v';
 SELECT id INTO STRICT p FROM animals WHERE name='Echo';
 SELECT id INTO STRICT prod FROM master_entries WHERE kind='products' AND code='P';
 SELECT id INTO STRICT vendor FROM master_entries WHERE kind='suppliers' AND code='S';
 SELECT id INTO STRICT tariff FROM master_entries WHERE kind='tariffs' AND code='V';
 PERFORM set_config('app.actor_id',u::text,true);
 PERFORM set_config('app.request_id',gen_random_uuid()::text,true);
 c:=jsonb_build_object('product',prod,'supplier',vendor,'price',30,'reference','R99','quantity',6,'through',d+30);
 offer:=operation_supply(t,t,u,c||'{"action":"offerPrice"}');
 tx:=operation_supply(t,t,u,jsonb_build_object('action','award','proposal',offer,'reference','Winner'));
 BEGIN
  PERFORM operation_supply(t,t,u,jsonb_build_object('action','award','proposal',offer,'reference','Winner two'));
  RAISE EXCEPTION 'Duplicate award';
 EXCEPTION WHEN unique_violation THEN NULL; END;
 PERFORM pg_temp.advance(tx,'approved');
 batch:=pg_temp.add_item('lot',jsonb_build_object('ref',tx,'name','R99','quantity',6,'through',d+30));
 rule:=operation_supply(t,t,u,c||'{"action":"reorder","minimum":80,"target":100,"pack":5}');
 SELECT required INTO STRICT tid_dummy FROM operation_reorder(t,t) WHERE policy=rule;
 ASSERT tid_dummy>0 AND tid_dummy%5=0;
 PERFORM operation_supply(t,t,u,jsonb_build_object('action','replenish','policy',rule,'reference','Restock','quantity',tid_dummy));
 ASSERT (SELECT required FROM operation_reorder(t,t) WHERE policy=rule)=0;
 c:=jsonb_build_object('lot',batch,'quantity',6,'bin','A1');
 PERFORM operation_supply(t,t,u,c||'{"action":"putAway"}');
 BEGIN
  PERFORM operation_supply(t,t,u,c||jsonb_build_object('action','consume','patient',p,'reference','IV'));
  RAISE EXCEPTION 'Took stock without picking';
 EXCEPTION WHEN SQLSTATE 'P4009' THEN NULL; END;
 PERFORM operation_supply(t,t,u,c||'{"action":"pick"}');
 PERFORM operation_log(t,t,u,'map',prod,tariff,'{"category":"retail"}');
 tid:=pg_temp.add_item('treatment',jsonb_build_object('branch',t,'patient',p,'provider',v,'base',tariff,'name','Care 99'));
 c:=jsonb_build_object('patient',p,'provider',v,'action','preview','sources',jsonb_build_array(tid),
  'cart',jsonb_build_array(jsonb_build_object('lot',batch,'qty',2)));
 res:=operation_checkout(t,t,u,c);
 ASSERT jsonb_array_length(res->'lines')=2;
 c:=c||jsonb_build_object('action','checkout','signature',md5(res::text),'method','Cash','reference','P2');
 BEGIN
  PERFORM operation_checkout(t,t,u,c);
  RAISE EXCEPTION 'Duplicate tender succeeded';
 EXCEPTION WHEN unique_violation THEN NULL; END;
 ASSERT (SELECT available FROM clinic_stock WHERE lot=batch AND branch=t)=6;
 ASSERT EXISTS(SELECT FROM operation_charges(t,t,p) WHERE origin=tid);
 res:=operation_checkout(t,t,u,c||'{"reference":"Payment 99"}');
 ASSERT (SELECT available FROM clinic_stock WHERE lot=batch AND branch=t)=4;
 ASSERT (SELECT state FROM clinic_entries WHERE id=(res->>'id')::uuid)='paid';
 ASSERT NOT EXISTS(SELECT FROM operation_charges(t,t,p) WHERE origin=tid);
 BEGIN PERFORM operation_checkout(t,t,u,c); RAISE EXCEPTION 'Charge twice';
 EXCEPTION WHEN SQLSTATE 'P4009' THEN NULL; END;
 PERFORM operation_command(t,t,u,jsonb_build_object('action','map','category','supply','product',prod,'tariff',tariff));
 PERFORM operation_command(t,t,u,jsonb_build_object('action','map','category','bed','tariff',tariff));
 tid:=gen_random_uuid();
 INSERT INTO animals(id,tenant_id,owner_id,name,species)
 SELECT tid,t,owner_id,'Inpatient fixture','Dog' FROM animals WHERE id=p;
 tx:=gen_random_uuid();
 INSERT INTO admissions(id,tenant_id,animal_id,ward,bed,reason,admitted_at)
 VALUES(tx,t,tid,'Test ward','Z9','Observation',now()-interval '1 day');
 ASSERT (SELECT count(*) FROM operation_charges(t,t,tid) x WHERE x.origin=tx)=2;
 PERFORM operation_command(t,t,u,jsonb_build_object('action','consume','lot',batch,'patient',tid,'quantity',2,'reference','Used supplies'));
 c:=jsonb_build_object('action','preview','patient',tid,'provider',v,'sources',
    (SELECT jsonb_agg(source) FROM operation_charges(t,t,tid)));
 res:=operation_command(t,t,u,c);
 ASSERT jsonb_array_length(res->'lines')=3;
 BEGIN
  PERFORM operation_command(t,t,u,c||'{"action":"checkout","method":"Invoice","signature":"stale"}');
  RAISE EXCEPTION 'Stale preview accepted';
 EXCEPTION WHEN SQLSTATE 'P4009' THEN NULL; END;
 c:=c||jsonb_build_object('action','checkout','signature',res->>'signature','method','Invoice');
 res:=operation_command(t,t,u,c);
 ASSERT (SELECT state FROM clinic_entries WHERE id=(res->>'id')::uuid)='issued';
 ASSERT NOT EXISTS(SELECT FROM operation_charges(t,t,tid));
 ASSERT (SELECT available FROM clinic_stock WHERE lot=batch AND branch=t)=2;
 ac:=operation_finance(t,t,u,'{"action":"account","currency":"USD","reference":"Checking"}');
 PERFORM operation_finance(t,t,u,jsonb_build_object('action','fx','currency','USD','period',d-1,'rate',80,'reference','Fixture'));
 PERFORM operation_finance(t,t,u,jsonb_build_object('action','feed','account',ac,'reference','test',
  'lines',jsonb_build_array(jsonb_build_object('day',d,'reference','wire','amount','1.23'))));
 ASSERT (SELECT amount FROM clinic_entries WHERE label='Checking/wire')=98.40;
 tx:=pg_temp.add_item('timecard',jsonb_build_object('branch',t,'provider',v,'start',now()-interval '170 hours','end',now()-interval '166 hours'));
 PERFORM pg_temp.advance(tx,'approved');
 c:=jsonb_build_object('staff',v,'period',d-8,'through',d-5,'hours',3,'factor',1.5,'price',100,'withhold',10,'reference','CT99');
 PERFORM operation_finance(t,t,u,c||'{"action":"contract"}');
 tx:=operation_finance(t,t,u,c||'{"action":"payslip"}');
 ASSERT (SELECT amount FROM clinic_entries WHERE id=tx)=405;
 PERFORM pg_temp.advance(tx,'posted');
 RAISE NOTICE 'Verified purchase competition, reorder, bin integrity, source billing, failed checkout rollback, FX statements and contract payroll.';
END $test$;
