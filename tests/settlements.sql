DO $test$
DECLARE t uuid:='11111111-1111-4111-8111-111111111111'; u uuid; v uuid; p uuid; b uuid; ac uuid; receiver uuid;
 receipt_a uuid; receipt_b uuid; inv uuid; claim_id uuid; tariff uuid; credit uuid; pay uuid; slip uuid;
 cmd jsonb; base jsonb; record_in jsonb; result jsonb; job jsonb; ack jsonb; view_name text;
 today date:=(now() AT TIME ZONE 'Asia/Kolkata')::date; trace uuid:=gen_random_uuid(); amt numeric; stamp timestamptz;
BEGIN
 PERFORM set_config('app.tenant_id',t::text,true);
 PERFORM set_config('app.request_id',trace::text,true);
 SELECT id INTO STRICT u FROM app_users WHERE email='a';
 SELECT id INTO STRICT v FROM app_users WHERE email='v';
 SELECT id INTO STRICT p FROM animals WHERE name='Echo';
 SELECT id INTO STRICT tariff FROM master_entries WHERE kind='tariffs' AND code='V';
 PERFORM set_config('app.actor_id',u::text,true);
 b:=operation_new(t,u,'branch','{"name":"Demo USD","country":"US","currency":"USD","language":"English"}');
 ac:=operation_finance(t,t,u,'{"action":"account","reference":"Local payments","currency":"INR"}');
 receiver:=operation_finance(t,b,u,'{"action":"account","reference":"Foreign payments","currency":"USD"}');
 cmd:=jsonb_build_object('action','fxTransfer','account',ac,'destination',b,'destinationAccount',receiver,
  'amount',1000,'received',10,'rate',0.01,'reference','Fixture FX','confirmed',true);
 BEGIN PERFORM settlements_v2_command(t,t,v,cmd); RAISE EXCEPTION 'Unauthorized settlement';
 EXCEPTION WHEN SQLSTATE 'P4003' THEN NULL; END;
 BEGIN PERFORM settlements_v2_command(t,t,u,cmd||'{"received":11}'); RAISE EXCEPTION 'Wrong conversion';
 EXCEPTION WHEN SQLSTATE 'P4000' THEN NULL; END;
 result:=settlements_v2_command(t,t,u,cmd);
 ASSERT EXISTS(SELECT FROM finance_bank_book WHERE account_id=ac AND movement=-1000);
 ASSERT EXISTS(SELECT FROM finance_bank_book WHERE account_id=receiver AND movement=10);
 PERFORM operation_finance(t,t,u,jsonb_build_object('action','fx','currency','USD','period',today,'rate',90,'reference','Closing USD'));
 ASSERT EXISTS(SELECT FROM operation_report(t,t,u,jsonb_build_object('action','consolidate','from',today,'to',today)) row_out
   WHERE row_out->>'account'='Interbranch translation difference' AND (row_out->>'closing')::numeric=100);
 PERFORM finance_v2_command(t,t,u,jsonb_build_object('action','correctPayment','id',result->>'id','version',1,
  'reference','Cancel FX','confirmed',true));
 ASSERT NOT EXISTS(SELECT FROM clinic_entries WHERE label='Fixture FX' AND state='posted');
 base:=jsonb_build_object('branch',t,'patient',p,'provider',v,'lines',jsonb_build_array(jsonb_build_object('tariff',tariff,'qty',3)));
 inv:=pg_temp.add_item('invoice',base);
 PERFORM pg_temp.advance(inv,'issued');
 SELECT amount INTO amt FROM clinic_entries WHERE id=inv;
 receipt_a:=operation_new(t,u,'payment',jsonb_build_object('ref',inv,'amount',10,'method','Card','name','Test card split'));
 receipt_b:=operation_new(t,u,'payment',jsonb_build_object('ref',inv,'amount',amt-10,'method','Cash','name','Test cash split'));
 credit:=operation_log(t,t,u,'creditDue',gen_random_uuid(),NULL,jsonb_build_object('invoice',inv,'name','Example',
  'doctor',v,'amount',12,'commission',0.5,'tax',1,'quantity',1));
 SELECT x INTO STRICT record_in FROM settlements_v2_rows(t,t,u,'{"action":"credits"}') x WHERE x->>'id'=credit::text;
 cmd:=jsonb_build_object('action','splitRefund','reference','Refund split','confirmed',true,'id',credit,
  'version',record_in->'version','reason','Quarantine','legs',jsonb_build_array(
  jsonb_build_object('payment',receipt_a,'amount',8),jsonb_build_object('payment',receipt_b,'amount',4)));
 BEGIN PERFORM settlements_v2_command(t,t,u,jsonb_set(cmd,'{legs,1,amount}','3')); RAISE EXCEPTION 'Underallocated credit';
 EXCEPTION WHEN SQLSTATE 'P4000' THEN NULL; END;
 ASSERT NOT EXISTS(SELECT FROM clinic_entries WHERE ref IN (receipt_a,receipt_b) AND kind='refund');
 PERFORM settlements_v2_command(t,t,u,cmd);
 ASSERT (SELECT sum(amount) FROM clinic_entries WHERE ref IN (receipt_a,receipt_b) AND kind='refund')=12;
 ASSERT (SELECT sum(j.amount) FROM clinic_journal j JOIN clinic_entries e ON e.id=j.source_id
  WHERE e.ref IN (receipt_a,receipt_b) AND j.debit='Tax payable')=1;
 ASSERT NOT EXISTS(SELECT FROM checkout_v2_rows(t,t,u,'{"action":"credits"}') x WHERE x->>'invoice'=record_in->>'invoice');
 BEGIN PERFORM settlements_v2_command(t,t,u,cmd); RAISE EXCEPTION 'Repeat credit';
 EXCEPTION WHEN SQLSTATE 'P4009' THEN NULL; END;
 inv:=pg_temp.add_item('invoice',base);
 PERFORM pg_temp.advance(inv,'issued');
 claim_id:=pg_temp.add_item('claim',jsonb_build_object('ref',inv,'name','Insurer fixture','amount',20));
 PERFORM pg_temp.advance(claim_id,'authorised');
 cmd:=jsonb_build_object('action','queueClaim','id',claim_id,'version',2,'reference','Claim request','confirmed',true);
 result:=settlements_v2_command(t,t,u,cmd);
 BEGIN PERFORM settlements_v2_command(t,t,u,cmd||'{"reference":"Second attempt"}'); RAISE EXCEPTION 'Duplicate claim';
 EXCEPTION WHEN SQLSTATE 'P4009' THEN NULL; END;
 PERFORM settlements_v2_command(t,t,u,jsonb_build_object('action','cancelRequest','id',result->>'id',
  'reference','Cancelled','confirmed',true));
 ASSERT settlement_exchange(t,t,'{"action":"take","kind":"claim"}',trace)->>'state'='empty';
 result:=settlements_v2_command(t,t,u,cmd||'{"reference":"Claim retry"}');
 BEGIN PERFORM pg_temp.advance(claim_id,'submitted'); RAISE EXCEPTION 'Submitted while queued';
 EXCEPTION WHEN SQLSTATE 'P4009' THEN NULL; END;
 job:=settlement_exchange(t,t,'{"action":"take","kind":"claim"}',trace);
 ASSERT job->>'state'='taken' AND job->>'id'=result->>'id';
 ASSERT settlement_exchange(t,t,'{"action":"take","kind":"claim"}',trace)->>'state'='empty';
 ack:=jsonb_build_object('action','approved','id',job->>'id','lease',job->>'lease','amount',15,'currency','INR','reference','Payer A');
 BEGIN PERFORM settlement_exchange(t,b,ack,trace); RAISE EXCEPTION 'Wrong branch';
 EXCEPTION WHEN SQLSTATE 'P4004' THEN NULL; END;
 BEGIN PERFORM settlement_exchange(t,t,ack||'{"amount":21}',trace); RAISE EXCEPTION 'Oversized approval';
 EXCEPTION WHEN SQLSTATE 'P4000' THEN NULL; END;
 result:=settlement_exchange(t,t,ack,trace);
 ASSERT settlement_exchange(t,t,ack,trace)=result;
 ASSERT (SELECT state='approved' FROM clinic_entries WHERE id=claim_id);
 SELECT x INTO STRICT record_in FROM settlements_v2_rows(t,t,u,'{"action":"receivables"}') x WHERE x->>'id'=claim_id::text;
 cmd:=jsonb_build_object('action','collectClaim','id',claim_id,'version',record_in->'version','reference','Insurer 1',
  'confirmed',true,'remaining',record_in->'remaining','amount',10);
 PERFORM settlements_v2_command(t,t,u,cmd);
 BEGIN PERFORM settlements_v2_command(t,t,u,cmd); RAISE EXCEPTION 'Stale remittance';
 EXCEPTION WHEN SQLSTATE 'P4009' THEN NULL; END;
 PERFORM settlements_v2_command(t,t,u,cmd||'{"amount":5,"remaining":5,"reference":"Insurer 2"}');
 ASSERT (SELECT remaining=0 FROM settlement_receivables WHERE id=claim_id);
 stamp:=(today-10+time '09:00') AT TIME ZONE 'Asia/Kolkata';
 PERFORM operation_finance(t,t,u,jsonb_build_object('action','contract','staff',v,'period',today-10,'through',today-10,
   'price',50,'hours',4,'factor',1,'withhold',0,'reference','Transfer rule'));
 pay:=operation_new(t,u,'timecard',jsonb_build_object('branch',t,'provider',v,'start',stamp,'end',stamp+interval '2 hours'));
 PERFORM pg_temp.advance(pay,'approved');
 pay:=operation_finance(t,t,u,jsonb_build_object('action','payslip','staff',v,'period',today-10,'through',today-10));
 PERFORM pg_temp.advance(pay,'posted');
 SELECT id INTO STRICT slip FROM operation_events WHERE kind='payslip' AND link=pay;
 cmd:=jsonb_build_object('action','queuePayout','id',slip,'reference','Queue payroll','purpose','payNet',
    'account',ac,'confirmed',true,'amount',100);
 PERFORM settlements_v2_command(t,t,u,cmd);
 BEGIN PERFORM finance_v2_command(t,t,u,cmd||'{"action":"payNet"}'); RAISE EXCEPTION 'Manual payment while queued';
 EXCEPTION WHEN SQLSTATE 'P4009' THEN NULL; END;
 job:=settlement_exchange(t,t,'{"action":"take","kind":"payroll"}',trace);
 PERFORM settlement_exchange(t,t,jsonb_build_object('action','failed','id',job->>'id','lease',job->>'lease',
  'amount',0,'currency','INR','reference','Salary declined'),trace);
 ASSERT NOT EXISTS(SELECT FROM clinic_entries WHERE ref=pay AND kind='financePayment');
 PERFORM settlements_v2_command(t,t,u,cmd||'{"reference":"Payroll retry"}');
 job:=settlement_exchange(t,t,'{"action":"take","kind":"payroll"}',trace);
 ack:=jsonb_build_object('action','paid','id',job->>'id','lease',job->>'lease','amount',100,'currency','INR','reference','Salary A');
 result:=settlement_exchange(t,t,ack,trace);
 ASSERT settlement_exchange(t,t,ack,trace)=result;
 BEGIN PERFORM settlement_exchange(t,t,ack||'{"reference":"Different"}',trace); RAISE EXCEPTION 'Changed payout replay';
 EXCEPTION WHEN SQLSTATE 'P4009' THEN NULL; END;
 ASSERT (SELECT count(*)=1 FROM clinic_entries WHERE ref=pay AND kind='financePayment');
 BEGIN
  PERFORM finance_v2_command(t,t,u,jsonb_build_object('action','correctPayment',
   'id',(SELECT id FROM clinic_entries WHERE ref=pay AND kind='financePayment'),'version',1,
   'confirmed',true,'reference','Unallowed'));
  RAISE EXCEPTION 'Corrected a confirmed payout';
 EXCEPTION WHEN SQLSTATE 'P4009' THEN NULL; END;
 FOREACH view_name IN ARRAY ARRAY['credits','refunds','claims','receivables','queue','payouts','transfers'] LOOP
  PERFORM * FROM settlements_v2_rows(t,t,u,jsonb_build_object('action',view_name));
  BEGIN PERFORM * FROM settlements_v2_rows(t,t,v,jsonb_build_object('action',view_name)); RAISE EXCEPTION 'Vet accessed bank records';
  EXCEPTION WHEN SQLSTATE 'P4003' THEN NULL; END;
 END LOOP;
 RAISE NOTICE 'Verified transfer translation, split tax credits, partial claim receipts and protected provider payroll acknowledgements.';
END $test$;
