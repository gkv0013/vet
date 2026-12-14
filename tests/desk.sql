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
 v:=desk_documents(t,t,a,jsonb_build_object('action','invoiceXml','id',bill,'version',4));
 ASSERT xml_is_well_formed_document(v->>'xml') AND v->>'xml' LIKE '%<cbc:PayableAmount currencyID="INR">90%';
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
 PERFORM set_config('app.actor_id',a::text,true);
 x:=pg_temp.add_item('claim',jsonb_build_object('ref',bill,'name','Example Claim','amount',12));
 PERFORM pg_temp.advance(x,'authorised');
 job:=desk_exchange(t,t,a,jsonb_build_object('action','queue','id',x,'version',2));
 cmd:=jsonb_build_object('action','export','id',job->>'id','version',1);
 v:=desk_exchange(t,t,a,cmd)->'resource';
 ASSERT v->>'resourceType'='Claim' AND v#>>'{patient,reference}'='Patient/'||pet::text;
 cmd:=cmd||jsonb_build_object('action','import','resource',jsonb_build_object(
  'resourceType','ClaimResponse','id','example-02','status','active','use','claim','outcome','complete','patient',v->'patient',
  'type',v->'type','created',now(),'insurer',jsonb_build_object('reference','Organization/example'),
  'request',jsonb_build_object('reference','Claim/'||x::text)));
 PERFORM desk_exchange(t,t,a,cmd);
 ASSERT EXISTS(SELECT FROM clinic_entries WHERE id=x AND state='submitted');
 x:=pg_temp.add_item('message',jsonb_build_object('branch',t,'patient',pet,'start',now()+interval '1 hour','method','WhatsApp',
   'authority','Permission','name','Demo test','body','Example'));
 PERFORM desk_exchange(t,t,a,jsonb_build_object('action','queue','id',x,'version',1));
 ASSERT desk_broker(t,'{"action":"take","kind":"whatsapp"}')='{}'::jsonb;
 UPDATE exchange_jobs SET available_at=now() WHERE source_id=x;
 v:=desk_broker(t,'{"action":"take","kind":"whatsapp"}');
 ASSERT v->>'kind'='whatsapp' AND NOT v?'patient' AND NOT v?'body';
 PERFORM desk_broker(t,v||'{"action":"accepted","reference":"wamid.example"}');
 ASSERT EXISTS(SELECT FROM clinic_entries WHERE id=x AND state='queued');
 FOREACH q IN ARRAY ARRAY['SMS','Email'] LOOP
   x:=pg_temp.add_item('message',jsonb_build_object('branch',t,'patient',pet,'start',now()+interval '1 hour','method',q,
      'authority','Demo only','name','Test channel','body','Confidential'));
   ASSERT EXISTS (SELECT FROM desk_rows(t,t,a,'sources',d-2,d+2,'test channel',0,10) rec WHERE rec->>'id'=x::text);
   PERFORM desk_exchange(t,t,a,jsonb_build_object('action','queue','id',x,'version',1));
   ASSERT desk_broker(t,jsonb_build_object('action','take','kind',lower(q)))='{}'::jsonb;
   UPDATE exchange_jobs SET available_at=now() WHERE source_id=x;
   v:=desk_broker(t,jsonb_build_object('action','take','kind',lower(q)));
   ASSERT v->>'kind'=lower(q) AND NOT v?'patient' AND NOT v?'body';
   BEGIN
     PERFORM desk_broker(t,v||'{"action":"accepted","reference":"invalid"}');
     RAISE EXCEPTION 'Unexpected acknowledgement accepted';
   EXCEPTION WHEN SQLSTATE 'P4000' THEN NULL; END;
   PERFORM desk_broker(t,v||jsonb_build_object('action','accepted','reference',CASE WHEN q='SMS'
      THEN 'SM'||repeat('1',32) ELSE 'sandbox.'||(v->>'id') END));
   ASSERT EXISTS(SELECT FROM exchange_jobs WHERE source_id=x AND state='completed' AND result->>'status'='sandbox_validated');
   ASSERT EXISTS(SELECT FROM clinic_entries WHERE id=x AND state='queued');
 END LOOP;
 x:=pg_temp.add_item('branch','{"name":"Dubai test","country":"AE","currency":"AED","language":"Bilingual"}');
 FOR e IN SELECT * FROM clinic_entries WHERE kind='branch' AND currency IN ('GBP','AED','SAR') LOOP
    q:=CASE e.currency WHEN 'SAR' THEN '300000000000003' WHEN 'AED' THEN '100000000000003' ELSE 'GB123456789' END;
    cmd:=jsonb_build_object('action','profile','taxId',q,'day',d,'locale',CASE WHEN e.currency='GBP' THEN 'en' ELSE 'ar' END,'legalName','Demo','address','Example only');
    BEGIN PERFORM desk_documents(t,e.id,a,cmd||'{"taxId":"x"}');RAISE EXCEPTION 'Invalid registration';EXCEPTION WHEN SQLSTATE 'P4000' THEN NULL; END;
    PERFORM desk_documents(t,e.id,a,cmd);
    ASSERT desk_profile(t,e.id,d)->>'taxId'=q AND desk_profile(t,e.id,d-1) IS NULL;
 END LOOP;
 ASSERT (SELECT count(DISTINCT detail->>'market') FROM desk_records WHERE kind='profile')=4;
 PERFORM set_config('app.tenant_id','22222222-2222-4222-8222-222222222222',true);
 ASSERT NOT EXISTS(SELECT FROM desk_records) AND NOT EXISTS(SELECT FROM exchange_jobs);
 RAISE NOTICE 'Verified desk postings, currency boundaries, review, checkout, diagnostic exchange and isolation.';
END $test$;
