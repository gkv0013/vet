-- For a disposable database containing the two fictional tenants from the test runner.
CREATE FUNCTION pg_temp.add_item(k text,d jsonb) RETURNS uuid LANGUAGE sql AS $$
 SELECT (clinic_save(current_setting('app.tenant_id')::uuid,current_setting('app.actor_id')::uuid,k,jsonb_build_object('fields',d))->>'id')::uuid
$$;
CREATE FUNCTION pg_temp.advance(r uuid,dest text) RETURNS void LANGUAGE plpgsql AS $$
DECLARE q clinic_entries;
BEGIN
 SELECT * INTO STRICT q FROM clinic_entries WHERE id=r;
 PERFORM clinic_save(q.tenant_id,current_setting('app.actor_id')::uuid,q.kind,jsonb_build_object('id',r,'version',q.version,'move',dest));
END $$;
DO $test$
DECLARE
 reason_detail text;
 t uuid:='11111111-1111-4111-8111-111111111111'; t2 uuid:='22222222-2222-4222-8222-222222222222';
 adm uuid:=gen_random_uuid(); vet uuid:=gen_random_uuid(); nurse uuid:=gen_random_uuid(); owner1 uuid:=gen_random_uuid(); owner2 uuid:=gen_random_uuid();
 animal uuid:=gen_random_uuid(); second uuid:=gen_random_uuid(); service uuid; tariff uuid:=gen_random_uuid(); tax uuid:=gen_random_uuid();
 product uuid:=gen_random_uuid(); supplier uuid:=gen_random_uuid(); test uuid:=gen_random_uuid(); specimen uuid:=gen_random_uuid();
 b uuid; invoice uuid; pay uuid; ord uuid; lot uuid; rx uuid; txn uuid; target uuid; next_kind text; r uuid; x uuid; d jsonb; lines jsonb; context_fields jsonb; w jsonb;
 lo timestamptz:=date_trunc('day',now())+interval '5 days 4 hours'; period date:=(now() AT TIME ZONE 'Asia/Kolkata')::date;
BEGIN
 PERFORM set_config('app.tenant_id',t::text,true);
 PERFORM set_config('app.actor_id',adm::text,true);
 INSERT INTO app_users(id,tenant_id,name,email,role,password_hash) VALUES(adm,t,'Administrator','a','admin','!'),(vet,t,'Vet','v','vet','!'),(nurse,t,'Nurse','n','nurse','!');
 INSERT INTO owners(id,tenant_id,name) VALUES(owner1,t,'First'),(owner2,t,'Second');
 INSERT INTO animals(id,tenant_id,owner_id,name,species) VALUES(animal,t,owner1,'Echo','Horse'),(second,t,owner2,'Dust','Horse');
 SELECT id INTO STRICT service FROM master_entries WHERE kind='services';
 INSERT INTO master_entries(id,tenant_id,kind,code,name,parent_id,amount) VALUES
 (tariff,t,'tariffs','V','Consultation',service,100),(tax,t,'taxes','T','Demo',NULL,5),
 (product,t,'products','P','Test item',NULL,NULL),(supplier,t,'suppliers','S','Supplier',NULL,NULL),
 (test,t,'tests','LAB','Test',NULL,NULL),(specimen,t,'specimens','S','Specimen',NULL,NULL);
 context_fields:=jsonb_build_object('branch',t,'patient',animal,'provider',vet);
 BEGIN
  PERFORM pg_temp.add_item('branch','{}');
  RAISE EXCEPTION 'Empty branch accepted';
 EXCEPTION WHEN SQLSTATE 'P4000' THEN
  GET STACKED DIAGNOSTICS reason_detail = PG_EXCEPTION_DETAIL;
  ASSERT reason_detail::jsonb->>'rule'='REQUIRED' AND reason_detail::jsonb->>'field' LIKE 'fields.%';
 END;
 b:=pg_temp.add_item('branch','{"name":"Site two","country":"KW","currency":"KWD","language":"Bilingual"}');
 PERFORM pg_temp.add_item('policy',jsonb_build_object('branch',t,'name','Demo','effective',period,'prefix','TEST','taxMode','Exclusive'));
 PERFORM pg_temp.add_item('shift',jsonb_build_object('branch',t,'provider',vet,'start',lo,'end',lo+interval '2 hours','weeks',2,'minutes',30,'resource','A'));
 ASSERT (SELECT count(*) FROM clinic_entries WHERE kind='shift')=2;
 ASSERT jsonb_array_length(clinic_openings(t,(lo AT TIME ZONE 'Asia/Kolkata')::date))=4;
 d:=jsonb_build_object('branch',t,'provider',vet,'start',lo+interval '1 hour','end',lo+interval '2 hours','name','Leave');
 r:=pg_temp.add_item('block',d);
 ASSERT jsonb_array_length(clinic_openings(t,(lo AT TIME ZONE 'Asia/Kolkata')::date))=2;
 PERFORM pg_temp.advance(r,'released');
 r:=pg_temp.add_item('offer',context_fields||jsonb_build_object('start',lo,'expires',lo-interval '1 hour','minutes',30,'name','Appointment'));
 PERFORM pg_temp.advance(r,'booked');
 BEGIN
  INSERT INTO module_records SELECT gen_random_uuid(),t,'appointments','Conflict','confirmed',data FROM module_records WHERE module_id='appointments';
  RAISE EXCEPTION 'Overlap accepted';
 EXCEPTION WHEN SQLSTATE 'P4009' THEN
  GET STACKED DIAGNOSTICS reason_detail = PG_EXCEPTION_DETAIL;
  ASSERT reason_detail::jsonb = jsonb_build_object('rule','APPT_SLOT_UNAVAILABLE','field','data.starts_at');
 END;
 UPDATE module_records SET status='arrived' WHERE module_id='appointments';
 SELECT id INTO STRICT r FROM clinic_entries WHERE kind='queue';
 SELECT id INTO STRICT target FROM module_records WHERE module_id='appointments';
 BEGIN
  PERFORM clinic_save(t,vet,'encounter',jsonb_build_object('visitId',target,'fields',context_fields||jsonb_build_object('patient',second,'name','Mismatch','body','Demo')));
  RAISE EXCEPTION 'Cross-patient visit accepted';
 EXCEPTION WHEN SQLSTATE 'P4009' THEN
  GET STACKED DIAGNOSTICS reason_detail = PG_EXCEPTION_DETAIL;
  ASSERT reason_detail::jsonb = jsonb_build_object('rule','VISIT_PATIENT_MISMATCH','field','visitId');
 END;
 BEGIN
  PERFORM clinic_save(t,vet,'encounter',jsonb_build_object('visitId',target,'fields',context_fields||jsonb_build_object('branch',b,'name','Mismatch','body','Demo')));
  RAISE EXCEPTION 'Cross-branch visit accepted';
 EXCEPTION WHEN SQLSTATE 'P4009' THEN NULL; END;
 d:=jsonb_build_object('visitId',target,'fields',context_fields||jsonb_build_object('name','Arrival','body','Example'));
 x:=(clinic_save(t,vet,'encounter',d)->>'id')::uuid;
 ASSERT (SELECT visit_id=target FROM clinic_entries WHERE id=x);
 BEGIN
  PERFORM clinic_save(t,vet,'encounter',d); RAISE EXCEPTION 'Duplicate visit encounter';
 EXCEPTION WHEN SQLSTATE 'P4009' THEN
  GET STACKED DIAGNOSTICS reason_detail = PG_EXCEPTION_DETAIL;
  ASSERT reason_detail::jsonb = jsonb_build_object('rule','ENCOUNTER_ALREADY_EXISTS','field','visitId');
 END;
 BEGIN
  PERFORM clinic_save(t,adm,'encounter',jsonb_build_object('id',x,'version',1,'move','signed'));
  RAISE EXCEPTION 'Admin signed a note';
 EXCEPTION WHEN SQLSTATE 'P4003' THEN
  GET STACKED DIAGNOSTICS reason_detail = PG_EXCEPTION_DETAIL;
  ASSERT reason_detail::jsonb = jsonb_build_object('rule','ACTION_FORBIDDEN','field','move');
 END;
 PERFORM clinic_save(t,vet,'encounter',jsonb_build_object('id',x,'version',1,'move','signed'));
 PERFORM set_config('app.actor_id',adm::text,true);
 PERFORM pg_temp.advance(r,'called'); PERFORM pg_temp.advance(r,'consulting'); PERFORM pg_temp.advance(r,'completed');
 ASSERT (SELECT status='completed' FROM module_records WHERE id=target);
 ASSERT (SELECT count(*)=1 FROM clinic_entries WHERE kind='queue');
 ASSERT EXISTS(SELECT FROM jsonb_array_elements(clinic_workspace(t,vet,period)->'rows') e
              WHERE e->>'visit_id'=target::text AND e->>'kind'='encounter');
 BEGIN
  UPDATE module_records SET status='cancelled' WHERE id=target;
  RAISE EXCEPTION 'Completed appointment reopened';
 EXCEPTION WHEN SQLSTATE 'P4009' THEN
  GET STACKED DIAGNOSTICS reason_detail = PG_EXCEPTION_DETAIL;
  ASSERT reason_detail::jsonb = jsonb_build_object('rule','VISIT_COMPLETED','field','status');
 END;
 PERFORM pg_temp.add_item('rate',jsonb_build_object('branch',b,'base',tariff,'name','Local price','price','12.345','category','Regional','effective',period));
 PERFORM pg_temp.add_item('rule',jsonb_build_object('branch',t,'provider',vet,'name','Demo','method','Percent','value',10,'basis','Collections','calculation','Net','effective',period));
 BEGIN
  PERFORM pg_temp.add_item('invoice',context_fields||jsonb_build_object('lines',jsonb_build_array(jsonb_build_object('tariff',tariff,'qty',1,'extra',false))));
  RAISE EXCEPTION 'Unknown line field accepted';
 EXCEPTION WHEN SQLSTATE 'P4000' THEN
  GET STACKED DIAGNOSTICS reason_detail = PG_EXCEPTION_DETAIL;
  ASSERT reason_detail::jsonb->>'rule'='UNKNOWN_FIELD';
 END;
 lines:=jsonb_build_object('lines',jsonb_build_array(jsonb_build_object('tariff',tariff,'qty',2)));
 r:=pg_temp.add_item('invoice',context_fields||lines||jsonb_build_object('branch',b));
 ASSERT (SELECT amount FROM clinic_entries WHERE id=r)=24.690;
 invoice:=pg_temp.add_item('invoice',context_fields||lines||jsonb_build_object('tax',tax));
 ASSERT (SELECT amount FROM clinic_entries WHERE id=invoice)=210;
 UPDATE master_entries SET amount=120 WHERE id=tariff;
 PERFORM pg_temp.advance(invoice,'issued');
 ASSERT (SELECT amount=210 AND label LIKE 'TEST-%' FROM clinic_entries WHERE id=invoice);
 PERFORM pg_temp.add_item('equine',jsonb_build_object('ref',invoice,'owner',owner2,'value',40));
 r:=pg_temp.add_item('claim',jsonb_build_object('ref',invoice,'name','C1','amount',20));
 PERFORM pg_temp.advance(r,'authorised'); PERFORM pg_temp.advance(r,'submitted'); PERFORM pg_temp.advance(r,'approved');
 r:=pg_temp.add_item('deposit',jsonb_build_object('branch',t,'patient',animal,'name','D1','amount',105));
 pay:=pg_temp.add_item('payment',jsonb_build_object('ref',invoice,'name','P1','amount',105,'method','Deposit','deposit',r));
 BEGIN PERFORM pg_temp.add_item('payment',jsonb_build_object('ref',invoice,'name','P1','amount',10,'method','Cash')); RAISE EXCEPTION 'Repeat receipt accepted'; EXCEPTION WHEN unique_violation THEN NULL; END;
 BEGIN PERFORM pg_temp.add_item('payment',jsonb_build_object('ref',invoice,'name','P2','amount',106,'method','Cash')); RAISE EXCEPTION 'Overpayment accepted'; EXCEPTION WHEN SQLSTATE 'P4009' THEN NULL; END;
 PERFORM pg_temp.add_item('payment',jsonb_build_object('ref',invoice,'name','P2','amount',105,'method','Cash'));
 PERFORM pg_temp.add_item('refund',jsonb_build_object('ref',pay,'name','R1','amount',52.50,'reason','Partial credit'));
 ASSERT (SELECT sum(amount) FROM clinic_entries WHERE kind='earning')=15;
 FOR r IN SELECT id FROM clinic_entries WHERE kind='earning' LOOP PERFORM pg_temp.advance(r,'approved'); PERFORM pg_temp.advance(r,'settled'); END LOOP;
 r:=pg_temp.add_item('expense',jsonb_build_object('branch',t,'name','EXP','amount',100,'reason','Office'));
 PERFORM pg_temp.advance(r,'posted');
 r:=pg_temp.add_item('timecard',jsonb_build_object('branch',t,'provider',vet,'start',now()-interval '5 hours','end',now()-interval '1 hour'));
 PERFORM pg_temp.advance(r,'approved');
 d:=jsonb_build_object('branch',t,'provider',vet,'period',period-1,'through',period,'price',100,'deduction',10);
 r:=pg_temp.add_item('payroll',d); ASSERT (SELECT amount FROM clinic_entries WHERE id=r)=390; PERFORM pg_temp.advance(r,'posted');
 BEGIN PERFORM pg_temp.add_item('payroll',d); RAISE EXCEPTION 'Reused work hours'; EXCEPTION WHEN SQLSTATE 'P4000' THEN NULL; END;
 ord:=pg_temp.add_item('purchase',jsonb_build_object('branch',t,'product',product,'supplier',supplier,'quantity',10,'price',10,'name','PO1'));
 PERFORM pg_temp.advance(ord,'approved');
 lot:=pg_temp.add_item('lot',jsonb_build_object('ref',ord,'name','LOT','quantity',10,'through',period+30));
 PERFORM pg_temp.add_item('movement',jsonb_build_object('ref',lot,'branch',t,'name','T1','quantity',4,'method','Transfer','destination',b));
 rx:=pg_temp.add_item('prescription',context_fields||jsonb_build_object('product',product,'quantity',8,'body','Demo'));
 BEGIN
  PERFORM pg_temp.advance(rx,'authorised'); RAISE EXCEPTION 'Nonclinical actor authorised an order';
 EXCEPTION WHEN SQLSTATE 'P4003' THEN NULL; END;
 PERFORM set_config('app.actor_id',vet::text,true);
 PERFORM pg_temp.advance(rx,'authorised');
 PERFORM set_config('app.actor_id',adm::text,true);
 BEGIN PERFORM pg_temp.add_item('dispense',jsonb_build_object('ref',rx,'lot',lot,'quantity',7,'name','A1')); RAISE EXCEPTION 'Oversold'; EXCEPTION WHEN SQLSTATE 'P4009' THEN NULL; END;
 txn:=pg_temp.add_item('dispense',jsonb_build_object('ref',rx,'lot',lot,'quantity',6,'name','A1'));
 r:=pg_temp.add_item('return',jsonb_build_object('ref',txn,'quantity',1,'name','Return'));
 ASSERT (SELECT available FROM clinic_stock WHERE branch=t )=0;
 ASSERT (SELECT available FROM clinic_stock WHERE branch=b )=4;
 r:=pg_temp.add_item('template','{"name":"Consult","body":"Demo"}');
 PERFORM set_config('app.actor_id',vet::text,true);
 r:=pg_temp.add_item('encounter',context_fields||jsonb_build_object('template',r,'name','Visit','body','Example'));
 PERFORM pg_temp.advance(r,'signed');
 BEGIN PERFORM clinic_save(t,adm,'encounter',jsonb_build_object('id',r,'version',1,'move','cancelled')); RAISE EXCEPTION 'Stale visit changed'; EXCEPTION WHEN SQLSTATE 'P4009' THEN NULL; END;
 PERFORM set_config('app.actor_id',adm::text,true);
 r:=pg_temp.add_item('treatment',context_fields||jsonb_build_object('base',tariff,'name','Charge1'));
 PERFORM pg_temp.advance(r,'quoted');
 ASSERT (SELECT count(*) FROM clinic_entries WHERE kind='invoice')=3;
 PERFORM set_config('app.actor_id',vet::text,true);
 r:=pg_temp.add_item('surgery',context_fields||jsonb_build_object('name','Procedure','start',lo+interval '2 days','end',lo+interval '2 days 1 hour','resource','Theatre 1'));
 PERFORM pg_temp.advance(r,'active');
 PERFORM pg_temp.add_item('anaesthesia',jsonb_build_object('ref',r,'start',lo+interval '2 days','body','Demo','name','Anaesthesia'));
 PERFORM pg_temp.advance(r,'recovery'); PERFORM pg_temp.advance(r,'completed');
 SELECT id INTO STRICT target FROM module_records WHERE module_id='appointments';
 r:=(clinic_save(t,vet,'lab',jsonb_build_object('visitId',target,'fields',context_fields||jsonb_build_object('test',test,'specimen',specimen,'name','LAB1')))->>'id')::uuid;
 PERFORM pg_temp.advance(r,'collected'); PERFORM pg_temp.advance(r,'processing');
 x:=pg_temp.add_item('result',jsonb_build_object('ref',r,'name','Test','body','Example'));
 ASSERT (SELECT visit_id=target FROM clinic_entries WHERE id=x);
 BEGIN
  PERFORM clinic_save(t,adm,'result',jsonb_build_object('id',x,'version',1,'move','signed'));
  RAISE EXCEPTION 'Admin signed a result';
 EXCEPTION WHEN SQLSTATE 'P4003' THEN NULL; END;
 PERFORM pg_temp.advance(x,'signed');
 ASSERT (SELECT state='reported' FROM clinic_entries WHERE id=r);
 r:=pg_temp.add_item('imaging',context_fields||'{"method":"CT","name":"IMG1"}'::jsonb); PERFORM pg_temp.advance(r,'acquired');
 x:=pg_temp.add_item('result',jsonb_build_object('ref',r,'name','Test','body','Example')); PERFORM pg_temp.advance(x,'rejected');
 ASSERT (SELECT state='acquired' FROM clinic_entries WHERE id=r);
 PERFORM set_config('app.actor_id',adm::text,true);
 d:=context_fields-'provider';
 r:=pg_temp.add_item('plan',d||jsonb_build_object('through',period+10,'quantity',1,'name','One'));
 PERFORM pg_temp.add_item('redeem',jsonb_build_object('ref',r,'name','R'));
 PERFORM pg_temp.add_item('prevention',d||jsonb_build_object('method','Vaccination','period',period,'through',period+60,'batch','Demo','name','Prevention'));
 PERFORM pg_temp.add_item('chip',jsonb_build_object('patient',animal,'name','DEMOCHIP'));
 r:=pg_temp.add_item('blood',d||jsonb_build_object('through',period+30,'group','Demo','name','U1'));
 PERFORM pg_temp.advance(r,'available');
 x:=pg_temp.add_item('transfusion',jsonb_build_object('patient',second,'ref',r,'name','Demo'));
 PERFORM pg_temp.advance(x,'used');
 PERFORM pg_temp.add_item('planCare',context_fields||jsonb_build_object('through',period+10,'name','Demo','method','Nutrition','body','Example'));
 r:=pg_temp.add_item('stay',d||jsonb_build_object('name','Grooming','start',lo+interval '3 days','end',lo+interval '3 days 1 hour','resource','K1'));
 BEGIN PERFORM pg_temp.add_item('stay',d||jsonb_build_object('name','Grooming','patient',second,'start',lo+interval '3 days','end',lo+interval '3 days 1 hour','resource','k1')); RAISE EXCEPTION 'Space booked twice'; EXCEPTION WHEN SQLSTATE 'P4009' THEN NULL; END;
 PERFORM pg_temp.add_item('field',context_fields||jsonb_build_object('name','Trip','method','Farm visit','start',lo+interval '4 days','end',lo+interval '4 days 1 hour','resource','V1'));
 r:=pg_temp.add_item('herd',jsonb_build_object('branch',t,'through',period+10,'name','Farm','body','Example','quantity',5));
 PERFORM pg_temp.add_item('campaign',jsonb_build_object('ref',r,'quantity',5,'name','Round'));
 FOREACH next_kind IN ARRAY ARRAY['breeding','adoption','travel','aftercare'] LOOP
  PERFORM pg_temp.add_item(next_kind,d||jsonb_build_object('name','Case','period',period,'body','Demo'));
 END LOOP;
 PERFORM pg_temp.add_item('message',d||jsonb_build_object('start',lo,'method','SMS','authority','Permission','name','Demo','body','Example'));
 PERFORM pg_temp.add_item('share',d||jsonb_build_object('end',lo,'name','Demo','body','Example'));
 PERFORM pg_temp.add_item('video',context_fields||jsonb_build_object('name','Visit','link','https://example.org','start',lo+interval '6 days','end',lo+interval '6 days 1 hour'));
 PERFORM pg_temp.add_item('exchange','{"name":"E1","system":"Local","method":"Inbound","body":"Example"}');
 PERFORM pg_temp.add_item('duplicate',jsonb_build_object('patient',animal,'other',second,'name','Review'));
 r:=pg_temp.add_item('ownership',jsonb_build_object('patient',animal,'owner',owner2,'name','Authority'));
 PERFORM pg_temp.advance(r,'transferred');
 ASSERT NOT EXISTS(SELECT FROM clinic_entries WHERE patient=animal AND kind='share' AND state='published');
 ASSERT NOT EXISTS(SELECT FROM clinic_entries WHERE patient=animal AND kind='message' AND state='queued');
 ASSERT (SELECT owner_id=owner2 AND microchip='DEMOCHIP' FROM animals WHERE id=animal);
 -- Country-specific currencies and quote rules use exact decimal arithmetic.
 x:=pg_temp.add_item('branch','{"name":"London","country":"GB","currency":"GBP","language":"English"}');
 BEGIN PERFORM pg_temp.add_item('invoice',context_fields||lines||jsonb_build_object('branch',x)); RAISE EXCEPTION 'Currency silently relabelled'; EXCEPTION WHEN SQLSTATE 'P4000' THEN NULL; END;
 PERFORM pg_temp.add_item('rate',jsonb_build_object('branch',x,'base',tariff,'name','Local tariff','price','19.99','category','Consultation','effective',period));
 PERFORM pg_temp.add_item('policy',jsonb_build_object('branch',x,'name','Example','effective',period,'prefix','GB','taxMode','Inclusive'));
 PERFORM pg_temp.add_item('rule',jsonb_build_object('branch',x,'provider',vet,'name','Demo fixed','method','Fixed','value',1.25,'basis','Invoices','calculation','Net','effective',period));
 r:=pg_temp.add_item('invoice',context_fields||lines||jsonb_build_object('branch',x,'tax',tax));
 PERFORM pg_temp.advance(r,'issued');
 ASSERT (SELECT currency='GBP' AND amount=39.98 AND (detail->>'taxTotal')::numeric=1.90 FROM clinic_entries WHERE id=r);
 ASSERT (SELECT amount=2.50 FROM clinic_entries WHERE ref=r AND kind='earning');
 x:=pg_temp.add_item('branch','{"name":"Riyadh","country":"SA","currency":"SAR","language":"Arabic"}');
 BEGIN PERFORM pg_temp.add_item('rate',jsonb_build_object('branch',x,'base',tariff,'name','Invalid','price','19.999','category','Consultation','effective',period)); RAISE EXCEPTION 'Extra fraction accepted'; EXCEPTION WHEN SQLSTATE 'P4000' THEN NULL; END;
 PERFORM pg_temp.add_item('rate',jsonb_build_object('branch',x,'base',tariff,'name','Base','price','80.55','category','Consultation','effective',period));
 PERFORM pg_temp.add_item('rate',jsonb_build_object('branch',x,'base',tariff,'provider',vet,'name','Provider price','price','60.35','category','Consultation','effective',period));
 r:=pg_temp.add_item('invoice',context_fields||lines||jsonb_build_object('branch',x));
 ASSERT (SELECT amount=120.70 AND currency='SAR' FROM clinic_entries WHERE id=r);
 PERFORM set_config('app.share_hash','fixture-digest',true);
 r:=pg_temp.add_item('share',d||jsonb_build_object('end',lo,'name','Approved summary','body','Example'));
 ASSERT (SELECT share_hash='fixture-digest' AND ends>now() FROM clinic_entries WHERE id=r);
 ASSERT position('fixture-digest' IN clinic_workspace(t,adm,period)::text)=0;
 PERFORM pg_temp.advance(r,'revoked');
 ASSERT NOT EXISTS(SELECT FROM clinic_entries WHERE id=r AND state='published');
 w:=clinic_workspace(t,adm,period+5);
 ASSERT jsonb_array_length(w->'history')>jsonb_array_length(w->'rows');
 ASSERT jsonb_array_length(w->'journal')>=10;
 ASSERT (SELECT count(DISTINCT kind) FROM clinic_entries)=53;
 w:=clinic_workspace_page(t,adm,period,'journal',0,5);
 ASSERT jsonb_array_length(w->'journal')=5 AND jsonb_array_length(w->'rows')=5;
 ASSERT NOT EXISTS (SELECT FROM jsonb_array_elements(w->'rows') AS first_page(row_data),
    jsonb_array_elements(clinic_workspace_page(t,adm,period,'journal',5,5)->'rows') AS second_page(row_data)
    WHERE first_page.row_data->>'id'=second_page.row_data->>'id');
 w:=clinic_workspace_page(t,adm,period,'balance',0,200);
 ASSERT w->'journal'='[]' AND jsonb_array_length(w->'stock')>0;
 w:=clinic_workspace_page(t,nurse,period,'invoice',0,200);
 ASSERT NOT EXISTS(SELECT FROM jsonb_array_elements(w->'rows') y WHERE y->>'kind'='invoice' AND y->'detail'->'lines'->0?'commission');
 BEGIN PERFORM clinic_workspace_page(t,nurse,period,'payroll',0,50); RAISE EXCEPTION 'Private form';
 EXCEPTION WHEN SQLSTATE 'P4003' THEN NULL; END;
 w:=clinic_workspace(t,nurse,period);
 ASSERT NOT (w->'forms'?'payroll') AND NOT (w->'forms'?'earning') AND w->'journal'='[]';
 ASSERT NOT EXISTS(SELECT FROM jsonb_array_elements(w->'rows') y WHERE y->>'kind'='invoice' AND y->'detail'->'lines'->0?'commission');
 BEGIN PERFORM clinic_save(t,nurse,'branch','{"fields":{}}'); RAISE EXCEPTION 'Nurse created branch'; EXCEPTION WHEN SQLSTATE 'P4003' THEN NULL; END;
 BEGIN UPDATE clinic_journal SET amount=1; RAISE EXCEPTION 'Journal changed'; EXCEPTION WHEN SQLSTATE 'P4009' THEN NULL; END;
 PERFORM set_config('app.tenant_id',t2::text,true);
 ASSERT NOT EXISTS(SELECT FROM clinic_entries) AND NOT EXISTS(SELECT FROM clinic_journal) AND NOT EXISTS(SELECT FROM clinic_history);
 BEGIN PERFORM clinic_workspace(t,adm,period); RAISE EXCEPTION 'Tenant crossed'; EXCEPTION WHEN SQLSTATE 'P4003' THEN NULL; END;
 RAISE NOTICE 'Verified 53 workflow types, linked visits, permissions, stock, journal, appointment conflicts and tenant isolation.';
END $test$;
