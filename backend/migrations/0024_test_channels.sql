-- Add isolated validation channels to the version-bound exchange queue.
-- Jobs carry opaque identifiers. They never change the delivery state of a message.
-- One branch and one role-visible section per request. Each result is bounded in PostgreSQL.
CREATE OR REPLACE FUNCTION desk_rows(t uuid,b uuid,who uuid,section text,lo date,hi date,search text,skip_rows bigint,take_rows bigint)
RETURNS SETOF jsonb LANGUAGE plpgsql STABLE AS $$
DECLARE r text:=desk_guard(t,b,who); zone text:=desk_zone(t,b);
 floor_at timestamptz:=lo::timestamp AT TIME ZONE zone; ceil_at timestamptz:=(hi+1)::timestamp AT TIME ZONE zone;
BEGIN
 PERFORM clinic_require(CASE
  WHEN section IN ('balances','rates','earnings','trial','closings') THEN r IN ('admin','billing')
  WHEN section='stock' THEN r IN ('admin','inventory')
  WHEN section='documents' THEN r IN ('admin','billing','vet')
  WHEN section IN ('sources','jobs') THEN true
  ELSE false END,'Unavailable section.','P4003','FORBIDDEN','section');
 IF section='balances' THEN
    RETURN QUERY SELECT jsonb_build_object('id',x.id,'label',x.label,'state',x.state,'version',x.version,'amount',x.due::text,
       'owner',x.owner_due::text,'insurer',CASE WHEN x.insurer_share IS NOT NULL THEN x.insurer_due::text END,
       'share',x.insurer_share::text,'at',x.created,'total',x.amount::text)
    FROM desk_balances x WHERE x.tenant_id=t AND x.branch=b AND x.due>0 AND strpos(lower(x.label),search)>0
    ORDER BY x.created,x.id LIMIT take_rows OFFSET skip_rows;
 ELSIF section='trial' THEN
   RETURN QUERY WITH parts AS (
     SELECT p.account,p.dr,p.cr FROM clinic_journal j CROSS JOIN LATERAL
       (VALUES(j.debit,j.amount,0::numeric),(j.credit,0::numeric,j.amount)) AS p(account,dr,cr)
     WHERE j.tenant_id=t AND j.branch=b AND j.created>=floor_at AND j.created<ceil_at)
   SELECT jsonb_build_object('id',account,'label',account,'debit',sum(dr)::text,'credit',sum(cr)::text,'amount',(sum(dr)-sum(cr))::text)
    FROM parts WHERE strpos(lower(account),search)>0 GROUP BY account ORDER BY account LIMIT take_rows OFFSET skip_rows;
 ELSIF section='stock' THEN
   RETURN QUERY SELECT jsonb_build_object('id',e.id,'label',e.label,'version',e.version,'product',p.name,'quantity',s.available,
     'state',CASE WHEN e.state='recalled' THEN 'recalled' WHEN (e.detail->>'through')::date<(now() AT TIME ZONE zone)::date THEN 'expired' ELSE e.state END,
     'expiry',e.detail->>'through','unit',desk_price(t,b,e.id)::text,'amount',(desk_price(t,b,e.id)*s.available)::text)
    FROM clinic_stock s JOIN clinic_entries e ON e.tenant_id=s.tenant_id AND e.id=s.lot
    JOIN master_entries p ON p.tenant_id=t AND p.id=(e.detail->>'product')::uuid
    WHERE s.tenant_id=t AND s.branch=b AND s.available>0 AND strpos(lower(e.label||' '||p.name),search)>0
    ORDER BY e.detail->>'through',e.id LIMIT take_rows OFFSET skip_rows;
 ELSIF section='closings' THEN
   RETURN QUERY SELECT jsonb_build_object('id',d.id,'label',d.business_day,'actor',u.name,'amount',d.amount::text,
    'expected',d.detail->>'expected','variance',d.detail->>'variance','note',d.detail->>'note')
   FROM desk_records d JOIN app_users u ON u.tenant_id=t AND u.id=d.actor
   WHERE d.tenant_id=t AND d.branch=b AND d.kind='close' AND d.business_day BETWEEN lo AND hi
     AND strpos(lower(d.detail->>'note'||' '||u.name),search)>0
   ORDER BY d.business_day DESC LIMIT take_rows OFFSET skip_rows;
 ELSIF section='jobs' THEN
   RETURN QUERY SELECT jsonb_build_object('id',j.id,'label',e.label,'kind',j.kind,'state',j.state,'version',j.version,'at',j.updated,
     'attempts',j.attempts,'reference',j.result->>'reference','url',j.result->>'url','reason',j.reason,'outcome',j.result#>>'{record,outcome}','providerStatus',j.result->>'status')
   FROM exchange_jobs j JOIN clinic_entries e ON e.tenant_id=t AND e.id=j.source_id
   WHERE j.tenant_id=t AND j.branch=b AND j.created>=floor_at AND j.created<ceil_at
    AND (clinic_form()->e.kind->'read')?r AND (r NOT IN ('billing','inventory') OR j.kind IN ('payment','claim'))
    AND strpos(lower(e.label||' '||j.kind||' '||j.state),search)>0
   ORDER BY j.created DESC,j.id LIMIT take_rows OFFSET skip_rows;
 ELSE
   RETURN QUERY SELECT jsonb_build_object('id',e.id,'label',e.label,'state',e.state,'version',e.version,'kind',e.kind,'at',e.created,
      'provider',u.name,'amount',CASE WHEN e.kind='invoice' AND section='sources' THEN (e.amount-(e.detail->>'paid')::numeric)::text ELSE e.amount::text END)
     || CASE section
       WHEN 'rates' THEN jsonb_build_object('category',e.detail->>'category','effective',e.detail->>'effective','through',e.detail->>'through','base',m.name,
         'payer',payer.name,'species',sp.name)
       WHEN 'earnings' THEN jsonb_build_object('invoice',i.label)
       WHEN 'documents' THEN jsonb_build_object('review',report.detail->>'reference','route',report.detail->>'route','reviewer',reviewer.name,
         'profile',coalesce(report.detail->'profile',desk_profile(t,b,(e.created AT TIME ZONE zone)::date)),'tax',e.detail->>'taxTotal',
         'validUntil',e.detail->>'through','administration',e.detail->>'route','frequency',e.detail->>'frequency','licence',report.detail->>'licence','lines',(SELECT jsonb_agg(line-ARRAY['commission','rule','basis']) FROM jsonb_array_elements(e.detail->'lines') line),
         'note',report.detail->>'note')
       ELSE jsonb_build_object('channel',e.detail->>'method','due',e.starts) END
   FROM clinic_entries e
   LEFT JOIN app_users u ON u.tenant_id=t AND u.id=e.provider
   LEFT JOIN master_entries m ON m.tenant_id=t AND m.id::text=e.detail->>'base'
   LEFT JOIN master_entries payer ON payer.tenant_id=t AND payer.id::text=e.detail->>'payer'
   LEFT JOIN master_entries sp ON sp.tenant_id=t AND sp.id::text=e.detail->>'species'
   LEFT JOIN clinic_entries i ON i.tenant_id=t AND i.id=e.ref
   LEFT JOIN desk_records report ON report.tenant_id=t AND report.source_id=e.id AND report.kind='review' AND report.detail->>'version'=e.version::text
   LEFT JOIN app_users reviewer ON reviewer.tenant_id=t AND reviewer.id=report.actor
   WHERE e.tenant_id=t AND e.branch=b AND strpos(lower(concat_ws(' ',e.label,u.name,m.name,i.label)),search)>0
   AND (section<>'sources' OR NOT EXISTS (SELECT FROM exchange_jobs j WHERE j.tenant_id=t AND j.source_id=e.id AND j.source_version=e.version AND j.state<>'cancelled'))
   AND (section='rates' OR (e.created>=floor_at AND e.created<ceil_at))
   AND CASE section
      WHEN 'earnings' THEN e.kind='earning'
      WHEN 'rates' THEN e.kind='rate' AND e.detail->>'effective'<=hi::text AND coalesce(e.detail->>'through','9999-12-31')>=lo::text
      WHEN 'documents' THEN CASE WHEN r='vet' THEN e.kind='prescription' AND e.provider=who AND e.state IN ('authorised','partial','filled')
        ELSE (e.kind='invoice' AND e.state NOT IN ('quoted','cancelled')) OR e.kind='refund' END
      WHEN 'sources' THEN (clinic_form()->e.kind->'read')?r AND (
       (r IN ('billing','admin') AND ((e.kind='invoice' AND e.state IN ('issued','partial')) OR (e.kind='claim' AND e.state='authorised')))
       OR (r IN ('vet','nurse','admin') AND e.kind='lab' AND e.state='processing')
       OR (r IN ('reception','vet','nurse','admin') AND e.kind='message' AND e.state='queued' AND e.detail->>'method' IN ('WhatsApp','Email','SMS')))
      ELSE false END
   ORDER BY e.created DESC,e.id LIMIT take_rows OFFSET skip_rows;
 END IF;
END $$;

-- Standard exchange uses opaque identifiers. No owner contacts or free-text histories leave the clinic.
CREATE OR REPLACE FUNCTION desk_exchange(t uuid,b uuid,who uuid,cmd jsonb) RETURNS jsonb LANGUAGE plpgsql AS $$
DECLARE r text:=desk_guard(t,b,who); action text:=cmd->>'action'; e clinic_entries; job exchange_jobs;
 kind_name text; packet jsonb:=cmd->'resource'; output jsonb; ref text; patient text; order_ref text;
BEGIN
 PERFORM clinic_lock(t);
 IF action='queue' THEN
   SELECT * INTO e FROM clinic_entries WHERE tenant_id=t AND branch=b AND id=(cmd->>'id')::uuid FOR UPDATE;
   PERFORM clinic_require(FOUND AND e.version=(cmd->>'version')::bigint,'Reload the source.','P4009','VERSION_CONFLICT','version');
   kind_name:=CASE
    WHEN e.kind='lab' AND e.state='processing' AND r IN ('admin','vet','nurse') THEN 'diagnostic'
    WHEN e.kind='claim' AND e.state='authorised' AND r IN ('admin','billing') THEN 'claim'
    WHEN e.kind='message' AND e.state='queued' AND e.detail->>'method' IN ('WhatsApp','Email','SMS') AND length(e.detail->>'authority')>0 AND r IN ('admin','vet','nurse','reception') THEN lower(e.detail->>'method')
    WHEN e.kind='invoice' AND e.state IN ('issued','partial') AND r IN ('admin','billing') THEN 'payment' END;
   PERFORM clinic_require(kind_name IS NOT NULL,'Check role and source status.','P4003','ACTION_FORBIDDEN','id');
   IF kind_name='payment' THEN
     PERFORM clinic_require(e.currency IN ('INR','AED','SAR','GBP') AND EXISTS(SELECT FROM desk_balances WHERE tenant_id=t AND id=e.id AND owner_due>0),
       'There is no supported outstanding owner balance.','P4009','NO_OWNER_BALANCE','id');
   END IF;
   PERFORM clinic_require(NOT EXISTS(SELECT FROM exchange_jobs WHERE tenant_id=t AND source_id=e.id AND source_version=e.version AND state<>'cancelled'),
     'This version is already queued.','P4009','EXCHANGE_EXISTS','id');
   INSERT INTO exchange_jobs(tenant_id,branch,source_id,source_version,kind,actor,state,available_at)
    VALUES(t,b,e.id,e.version,kind_name,who,CASE WHEN kind_name IN ('claim','diagnostic') THEN 'ready' ELSE 'queued' END,
    CASE WHEN kind_name IN ('whatsapp','email','sms') THEN greatest(now(),e.starts) ELSE now() END) RETURNING * INTO job;
 ELSE
   SELECT * INTO job FROM exchange_jobs WHERE tenant_id=t AND branch=b AND id=(cmd->>'id')::uuid FOR UPDATE;
   PERFORM clinic_require(FOUND AND job.version=(cmd->>'version')::bigint,'Reload the exchange.','P4009','VERSION_CONFLICT','version');
   PERFORM clinic_require(CASE WHEN job.kind='diagnostic' THEN r IN ('admin','vet','nurse')
      WHEN job.kind IN ('whatsapp','email','sms') THEN r IN ('admin','vet','nurse','reception') ELSE r IN ('admin','billing') END,'Access denied.','P4003','FORBIDDEN');
   SELECT * INTO STRICT e FROM clinic_entries WHERE tenant_id=t AND id=job.source_id FOR UPDATE;
   IF action='cancel' THEN
     PERFORM clinic_require(job.state IN ('queued','failed') OR (job.state='ready' AND job.kind IN ('diagnostic','claim')),
       'Only pending, unprocessed work can be cancelled.','P4009','ACTION_UNAVAILABLE','id');
     UPDATE exchange_jobs SET state='cancelled',version=version+1,updated=now() WHERE id=job.id RETURNING * INTO job;
   ELSIF action='retry' THEN
     PERFORM clinic_require(job.state='failed' AND e.version=job.source_version AND job.attempts<5,'Verify this exchange before retrying.','P4009','ACTION_UNAVAILABLE','id');
     UPDATE exchange_jobs SET state='queued',reason=NULL,version=version+1,updated=now(),available_at=now() WHERE id=job.id RETURNING * INTO job;
   ELSE
     PERFORM clinic_require(job.state='ready' AND job.kind IN ('diagnostic','claim') AND job.source_version=e.version,
       'Source changed or exchange already processed.','P4009','SOURCE_CHANGED','id');
     patient:='Patient/'||e.patient::text;
     IF action='export' THEN
       IF job.kind='diagnostic' THEN
          packet:=jsonb_build_object('resourceType','ServiceRequest','id',e.id,'status','active','intent','order',
            'identifier',jsonb_build_array(jsonb_build_object('system','urn:ietf:rfc:3986','value','urn:uuid:'||job.id::text)),
            'code',jsonb_build_object('text',(SELECT name FROM master_entries WHERE tenant_id=t AND id=(e.detail->>'test')::uuid)),
            'subject',jsonb_build_object('reference',patient),'authoredOn',e.created);
       ELSE
          packet:=jsonb_build_object('resourceType','Claim','id',e.id,'status','active','use','claim','created',e.created,
           'type',jsonb_build_object('coding',jsonb_build_array(jsonb_build_object('system','http://terminology.hl7.org/CodeSystem/claim-type','code','professional'))),
           'patient',jsonb_build_object('reference',patient),'provider',jsonb_build_object('reference','Organization/'||b::text),
           'priority',jsonb_build_object('coding',jsonb_build_array(jsonb_build_object('system','http://terminology.hl7.org/CodeSystem/processpriority','code','normal'))),
           'insurance',jsonb_build_array(jsonb_build_object('sequence',1,'focal',true,'coverage',jsonb_build_object('reference','Coverage/'||e.id::text))),
           'total',jsonb_build_object('currency',e.currency,'value',e.amount));
       END IF;
       RETURN jsonb_build_object('id',job.id,'state','exported','resource',packet);
     END IF;
     ref:=packet->>'id';
     PERFORM clinic_require(action='import' AND jsonb_typeof(packet)='object' AND ref ~ '^[A-Za-z0-9.-]{1,64}$'
       AND NOT EXISTS(SELECT FROM exchange_jobs WHERE tenant_id=t AND kind=job.kind AND result->>'reference'=ref),
       'Check the inbound resource ID and previous submissions.','P4000','RESOURCE_ID_INVALID','resource');
     IF job.kind='diagnostic' THEN
       order_ref:='ServiceRequest/'||e.id::text;
       PERFORM clinic_require(packet->>'resourceType'='DiagnosticReport' AND packet->>'status'='final' AND packet#>>'{subject,reference}'=patient
         AND jsonb_array_length(packet->'basedOn')=1 AND packet#>>'{basedOn,0,reference}'=order_ref AND jsonb_typeof(packet->'conclusion')='string'
         AND length(btrim(packet->>'conclusion')) BETWEEN 1 AND 8000,'Match the patient, order and final report.','P4000','REPORT_MISMATCH','resource');
       output:=hospital_command(t,who,'result',jsonb_build_object('fields',jsonb_build_object('ref',e.id,'name','Report '||ref,'externalId',ref,'body',packet->>'conclusion','flag',cmd->>'priority')));
     ELSE
       PERFORM clinic_require(packet->>'resourceType'='ClaimResponse' AND packet->>'status'='active' AND packet->>'outcome' IN ('complete','error')
         AND packet#>>'{patient,reference}'=patient AND packet#>>'{request,reference}'='Claim/'||e.id::text,
         'Match the patient and original claim.','P4000','CLAIM_MISMATCH','resource');
       output:=hospital_command(t,who,'claim',jsonb_build_object('id',e.id,'version',e.version,'move','submitted'));
       output:=output||jsonb_build_object('outcome',packet->>'outcome');
     END IF;
     UPDATE exchange_jobs SET state='completed',result=jsonb_build_object('reference',ref,'record',output),updated=now(),version=version+1 WHERE id=job.id RETURNING * INTO job;
   END IF;
 END IF;
 RETURN jsonb_build_object('id',job.id,'state',job.state,'kind',job.kind,'record',output);
END $$;

-- Only the private test bridge may claim work. A stale lease cannot post money.
CREATE OR REPLACE FUNCTION desk_broker(t uuid,cmd jsonb) RETURNS jsonb LANGUAGE plpgsql AS $$
DECLARE j exchange_jobs; e clinic_entries; paid numeric; op text:=cmd->>'action'; ref text:=cmd->>'reference'; response jsonb; next_state text;
BEGIN
 PERFORM clinic_lock(t);
 IF op='take' THEN
   SELECT * INTO j FROM exchange_jobs WHERE tenant_id=t AND kind=cmd->>'kind' AND available_at<=now()
     AND (state='queued' OR state='working' OR (state='ready' AND kind='payment'))
    ORDER BY available_at,id LIMIT 1 FOR UPDATE SKIP LOCKED;
   IF NOT FOUND THEN RETURN '{}'::jsonb; END IF;
 ELSE
   SELECT * INTO j FROM exchange_jobs WHERE tenant_id=t AND id=(cmd->>'id')::uuid AND state='working' AND lease=(cmd->>'lease')::uuid AND available_at>now() FOR UPDATE;
   PERFORM clinic_require(FOUND,'Lease expired.','P4009','LEASE_EXPIRED','lease');
 END IF;
 SELECT * INTO STRICT e FROM clinic_entries WHERE tenant_id=t AND id=j.source_id FOR UPDATE;
 IF e.version<>j.source_version OR NOT EXISTS(SELECT FROM app_users WHERE tenant_id=t AND id=j.actor AND active AND (desk_branch IS NULL OR desk_branch=j.branch)) THEN
    next_state:=CASE WHEN j.attempts>0 THEN 'uncertain' ELSE 'cancelled' END;
 ELSIF op='take' AND j.state='working' AND j.kind IN ('whatsapp','sms','email') THEN next_state:='uncertain';
 ELSIF op='take' THEN
    UPDATE exchange_jobs SET state='working',lease=gen_random_uuid(),attempts=attempts+1,updated=now(),version=version+1,available_at=now()+interval '90 seconds'
      WHERE id=j.id RETURNING * INTO j;
    SELECT owner_due INTO paid FROM desk_balances WHERE tenant_id=t AND id=e.id;
    RETURN jsonb_build_object('id',j.id,'lease',j.lease,'kind',j.kind,'amountMinor',(paid*100)::bigint,'currency',e.currency,
       'reference',j.result->>'reference','testOnly',true);
 ELSIF op IN ('failed','uncertain') THEN
    next_state:=op;
 ELSIF op='accepted' AND j.kind IN ('email','sms') THEN
    PERFORM clinic_require(CASE WHEN j.kind='sms' THEN ref ~ '^SM[0-9a-fA-F]{32}$'
       ELSE ref='sandbox.'||j.id::text END,'Invalid test acknowledgement.','P4000','INVALID_PROVIDER_RECEIPT','reference');
    next_state:='completed';
    j.result:=jsonb_build_object('reference',ref,'status','sandbox_validated');
 ELSIF op='accepted' AND j.kind='whatsapp' THEN
    PERFORM clinic_require(ref ~ '^wamid[.][A-Za-z0-9_+=/-]{1,240}$','Invalid provider acknowledgement.','P4000','INVALID_PROVIDER_RECEIPT','reference');
    next_state:='completed';j.result:=jsonb_build_object('reference',ref,'status','sandbox_accepted');
 ELSIF j.kind='payment' AND op IN ('ready','paid','expired') THEN
    SELECT owner_due INTO paid FROM desk_balances WHERE tenant_id=t AND id=e.id;
    PERFORM clinic_require(ref ~ '^cs_test_[a-zA-Z0-9_]+$' AND (j.result->>'reference' IS NULL OR j.result->>'reference'=ref)
      AND cmd->'live'='false'::jsonb AND cmd->>'client'=j.id::text AND cmd->>'currency'=e.currency AND (cmd->>'amountMinor')::bigint=paid*100,
      'Test checkout does not match the original balance.','P4009','CHECKOUT_MISMATCH','reference');
    IF op='ready' THEN
       PERFORM clinic_require(cmd->>'url' LIKE 'https://checkout.stripe.com/%','Invalid test checkout URL.','P4000','INVALID_CHECKOUT','url');
       j.result:=jsonb_build_object('reference',ref,'url',cmd->>'url');next_state:='ready';
    ELSIF op='expired' THEN
       next_state:='cancelled';j.result:=jsonb_build_object('reference',ref);
    ELSE
       -- Sandbox money never posts to the actual clinic journal.
       j.result:=jsonb_build_object('reference',ref,'status','test_payment_confirmed','amountMinor',cmd->'amountMinor','currency',e.currency);
       next_state:='completed';
    END IF;
 ELSE PERFORM clinic_require(false,'Unexpected provider action.','P4000','INVALID_ACTION','action');
 END IF;
 UPDATE exchange_jobs SET state=next_state,result=j.result,lease=NULL,updated=now(),version=version+1,available_at=now()+interval '30 seconds',
  reason=CASE next_state WHEN 'uncertain' THEN 'Review provider state before retrying' WHEN 'failed' THEN 'Provider rejected request' WHEN 'cancelled' THEN 'Source changed or checkout expired' END
  WHERE tenant_id=t AND id=j.id;
 INSERT INTO audit_events(tenant_id,actor,action,entity_type,entity_id,summary,request_id)
 VALUES(t,'Sandbox bridge','exchange.'||next_state,'exchange',j.id::text,'Sandbox exchange status recorded',nullif(current_setting('app.request_id',true),'')::uuid);
 PERFORM pg_notify('vet_changes',t::text);
 RETURN jsonb_build_object('state',next_state);
END $$;
