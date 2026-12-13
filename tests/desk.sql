DO $test$
DECLARE t uuid:='11111111-1111-4111-8111-111111111111'; a uuid;vet uuid;pet uuid; b uuid;x uuid;
 bill uuid; d date; cmd jsonb; v jsonb; job jsonb; job_id uuid; q text; e clinic_entries; s numeric;
BEGIN
 PERFORM set_config('app.tenant_id',t::text,true);
 SELECT id INTO STRICT a FROM app_users WHERE tenant_id=t AND role='admin';
 SELECT id INTO STRICT vet FROM app_users WHERE tenant_id=t AND role='vet';
 SELECT id INTO STRICT pet FROM animals WHERE tenant_id=t AND name='Dust';
 d:=(now() AT TIME ZONE desk_zone(t,t))::date;
 PERFORM set_config('app.actor_id',a::text,true);
 SELECT id INTO b FROM clinic_entries WHERE kind='branch' AND currency='KWD';
 SELECT id INTO x FROM clinic_entries WHERE kind='lot' LIMIT 1;
 ASSERT desk_price(t,b,x) IS NULL;
 SELECT version INTO s FROM clinic_entries WHERE id=x;
 PERFORM desk_finance(t,b,a,jsonb_build_object('id',x,'version',s,'action','cost','amount','1.230','note','Local valuation'));
 ASSERT desk_price(t,b,x)=1.23;
 ASSERT EXISTS(SELECT FROM clinic_journal WHERE branch=b AND debit='Inventory' AND amount=4.92);
 bill:=pg_temp.add_item('invoice',jsonb_build_object('patient',pet,'provider',vet,'branch',t,'lines',
   jsonb_build_array(jsonb_build_object('tariff',(SELECT id FROM master_entries WHERE kind='tariffs' LIMIT 1),'qty',1))));
 PERFORM pg_temp.advance(bill,'issued');
 cmd:=jsonb_build_object('id',bill,'version',2,'action','allocate','amount','30','note','Covered share');
 PERFORM desk_finance(t,t,a,cmd);
 ASSERT (SELECT owner_due=90 AND insurer_due=30 FROM desk_balances WHERE id=bill);
 BEGIN
   PERFORM pg_temp.add_item('payment',jsonb_build_object('ref',bill,'name','Too much','amount',91,'method','Cash'));
   RAISE EXCEPTION 'Payer split exceeded';
 EXCEPTION WHEN SQLSTATE 'P4009' THEN NULL; END;
 PERFORM desk_finance(t,t,a,cmd||'{"action":"collect","method":"Insurance","note":"INS-1","version":3}');
 ASSERT (SELECT owner_due=90 AND insurer_due=0 FROM desk_balances WHERE id=bill);
 FOR q IN SELECT unnest(ARRAY['balances','stock','earnings','rates','trial','documents','sources','jobs','closings']) LOOP
    PERFORM * FROM desk_rows(t,t,a,q,d-1,d,'',0,20);
 END LOOP;
 BEGIN PERFORM * FROM desk_rows(t,t,vet,'trial',d-1,d,'',0,20); RAISE EXCEPTION 'Vet accessed ledger'; EXCEPTION WHEN SQLSTATE 'P4003' THEN NULL; END;
 ASSERT (SELECT sum((m->>'amount')::numeric)=0 FROM desk_rows(t,t,a,'trial',d-1,d,'',0,200) m);
 cmd:=jsonb_build_object('action','close','opening','0','amount','5','day',d-1,'note','Counted variance');
 PERFORM desk_finance(t,t,a,cmd);
 BEGIN PERFORM desk_finance(t,t,a,cmd); RAISE EXCEPTION 'Day closed twice'; EXCEPTION WHEN SQLSTATE 'P4009' THEN NULL; END;
 PERFORM desk_documents(t,t,a,jsonb_build_object('action','profile','taxId','32AAAAA1234A1Z5','day',d,'locale','en','legalName','Example','address','Demo only'));
 PERFORM desk_documents(t,t,a,jsonb_build_object('action','review','id',bill,'version',4,'route','GST review','reference','demo','note','Fictional'));
 job:=desk_exchange(t,t,a,jsonb_build_object('action','queue','id',bill,'version',4));
 v:=desk_broker(t,'{"action":"take","kind":"payment"}');
 ASSERT (v->>'amountMinor')::bigint=9000;
 cmd:=v||jsonb_build_object('action','paid','reference','cs_test_demo','client',v->>'id','live',false);
 BEGIN PERFORM desk_broker(t,cmd||'{"live":true}'); RAISE EXCEPTION 'Live checkout accepted'; EXCEPTION WHEN SQLSTATE 'P4009' THEN NULL; END;
 PERFORM desk_broker(t,cmd);
 ASSERT (SELECT due=90 FROM desk_balances WHERE id=bill);
 BEGIN PERFORM desk_broker(t,cmd); RAISE EXCEPTION 'Lease reused'; EXCEPTION WHEN SQLSTATE 'P4009' THEN NULL; END;
 x:=pg_temp.add_item('lab',jsonb_build_object('patient',pet,'provider',vet,'branch',t,'name','LAB-EX',
     'test',(SELECT id FROM master_entries WHERE kind='tests' LIMIT 1),'specimen',(SELECT id FROM master_entries WHERE kind='specimens' LIMIT 1)));
 PERFORM pg_temp.advance(x,'collected');PERFORM pg_temp.advance(x,'processing');
 job:=desk_exchange(t,t,vet,jsonb_build_object('action','queue','id',x,'version',3));
 cmd:=jsonb_build_object('action','export','id',job->>'id','version',1);
 v:=desk_exchange(t,t,vet,cmd)->'resource';
 ASSERT v->>'resourceType'='ServiceRequest' AND v->>'id'=x::text;
 cmd:=cmd||jsonb_build_object('action','import','priority','Urgent','resource',jsonb_build_object(
  'resourceType','DiagnosticReport','id','example-01','status','final','subject',v->'subject','conclusion','Fictional',
  'basedOn',jsonb_build_array(jsonb_build_object('reference','ServiceRequest/'||x::text))));
 BEGIN PERFORM desk_exchange(t,t,vet,jsonb_set(cmd,'{resource,subject,reference}','"Patient/wrong"'));RAISE EXCEPTION 'Wrong patient';EXCEPTION WHEN SQLSTATE 'P4000' THEN NULL;END;
 PERFORM desk_exchange(t,t,vet,cmd);
 ASSERT EXISTS(SELECT FROM clinic_entries WHERE kind='result' AND state='review' AND ref=x);
 PERFORM set_config('app.tenant_id','22222222-2222-4222-8222-222222222222',true);
 ASSERT NOT EXISTS(SELECT FROM desk_records) AND NOT EXISTS(SELECT FROM exchange_jobs);
 RAISE NOTICE 'Verified desk postings, currency boundaries, review, checkout, diagnostic exchange and isolation.';
END $test$;
