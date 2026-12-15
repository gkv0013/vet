CREATE FUNCTION operation_allowed(r text,k text) RETURNS boolean LANGUAGE sql IMMUTABLE AS $$
 SELECT CASE
  WHEN k IN ('map','retail','account','fx','contract','payslip','form','intake','alias','publish','unpublish','award','consolidate','payHistory') THEN r='admin'
  WHEN k IN ('preview','checkout','charges','feed','bank','receipt','finance','accountList','chargeHistory','cover','plans','exclude') THEN r IN ('admin','billing')
  WHEN k IN ('consume','putAway','pick','offerPrice','replenish','reorder','bins','procurement','quotes','stock','suppliers') THEN r IN ('admin','inventory')
  WHEN k IN ('note','result','comment','chart','occupancy','forms') THEN r IN ('admin','vet','nurse')
  WHEN k IN ('sign','consentLink','cancelConsent','decisions') THEN r='vet'
  WHEN k IN ('book','closeLead','follow','leads','subscribe','unsubscribe','contacts') THEN r IN ('admin','reception','vet','nurse')
  WHEN k IN ('patient','provider') THEN r IN ('admin','reception','vet','nurse','billing','inventory')
  WHEN k IN ('staff','tariffs','products','tests','mapping') THEN r='admin'
  WHEN k IN ('taxes','discounts','payers') THEN r IN ('admin','billing')
  WHEN k IN ('branches','report') THEN r IS NOT NULL
  ELSE false END
$$;

CREATE FUNCTION operation_command(t uuid,b uuid,u uuid,c jsonb) RETURNS jsonb LANGUAGE plpgsql AS $$
DECLARE k text:=c->>'action'; r text; target uuid; preview jsonb; item uuid; price uuid; category text;
BEGIN
 PERFORM clinic_lock(t);
 r:=desk_guard(t,b,u);
 PERFORM clinic_require(operation_allowed(r,k),'Access denied.','P4003','OPERATION_FORBIDDEN');
 PERFORM set_config('app.actor_id',u::text,true);
 IF k IN ('preview','checkout') THEN
  preview:=operation_checkout(t,b,u,c);
  IF k='preview' THEN RETURN preview||jsonb_build_object('signature',md5(preview::text)); END IF;
  RETURN preview;
 ELSIF k IN ('cover','exclude') THEN
  target:=operation_resolve(t,b,u,c);
 ELSIF k='map' THEN
  category:=c->>'category'; price:=(c->>'tariff')::uuid;
  item:=CASE WHEN category='lab' THEN (c->>'test')::uuid WHEN category IN ('supply','retail','dispense') THEN (c->>'product')::uuid END;
  PERFORM operation_require(category IN ('encounter','lab','imaging','surgery','prevention','bed','supply','retail','dispense')
   AND EXISTS(SELECT FROM master_entries WHERE tenant_id=t AND active AND kind='tariffs' AND id=price)
   AND (category NOT IN ('supply','retail','dispense','lab') OR EXISTS(SELECT FROM master_entries WHERE tenant_id=t AND active
    AND kind=CASE WHEN category='lab' THEN 'tests' ELSE 'products' END AND id=item)),
   'Choose a tariff and the matching test or product if required.');
  target:=operation_log(t,b,u,k,item,price,jsonb_build_object('category',category));
 ELSIF k IN ('reorder','replenish','offerPrice','award','consume','putAway','pick') THEN target:=operation_supply(t,b,u,c);
 ELSIF k IN ('account','fx','feed','contract','payslip') THEN target:=operation_finance(t,b,u,c);
 ELSIF k IN ('form','note','result','sign','comment') THEN target:=operation_care(t,b,u,c);
 ELSIF k IN ('publish','unpublish','book','closeLead','follow','subscribe','unsubscribe') THEN target:=operation_crm(t,b,u,c);
 ELSIF k='intake' THEN target:=operation_intake(t,b,u,c);
 ELSIF k IN ('consentLink','cancelConsent') THEN target:=operation_invite(t,b,u,c);
 ELSIF k='alias' THEN target:=operation_link_patient(t,b,u,c);
 ELSE PERFORM operation_require(false,'Unknown operation.'); END IF;
 RETURN jsonb_build_object('id',target,'action',k);
EXCEPTION WHEN invalid_text_representation OR invalid_datetime_format OR datetime_field_overflow OR numeric_value_out_of_range OR invalid_parameter_value THEN
 PERFORM operation_require(false,'Check dates, amounts and record identifiers.');
END $$;

-- A restricted set of grouping dimensions keeps report definitions declarative.
-- Consolidation never treats a missing rate as one.
CREATE FUNCTION operation_report(t uuid,b uuid,u uuid,c jsonb) RETURNS SETOF jsonb LANGUAGE plpgsql STABLE AS $$
DECLARE r text:=desk_guard(t,b,u); lo date:=(c->>'from')::date; hi date:=(c->>'to')::date;
 k text:=c->>'action'; dimension text:=c->>'group'; base text:=(SELECT currency FROM tenants WHERE id=t);
BEGIN
 PERFORM operation_require(isfinite(lo) AND isfinite(hi) AND hi-lo BETWEEN 0 AND 366,'Select up to one year.');
 IF k='consolidate' THEN
  PERFORM clinic_require(r='admin' AND EXISTS(SELECT FROM app_users WHERE tenant_id=t AND id=u AND desk_branch IS NULL),
   'Only an unrestricted administrator can consolidate.','P4003','BRANCH_FORBIDDEN');
  RETURN QUERY WITH sites AS (
   SELECT DISTINCT j.branch,j.currency FROM clinic_journal j WHERE j.tenant_id=t AND (j.created AT TIME ZONE desk_zone(t,j.branch))::date<=hi
  ), balances AS (
   SELECT s.*,a.*,CASE WHEN s.currency=base THEN 1 ELSE (SELECT (x.data->>'rate')::numeric FROM operation_events x
     WHERE x.tenant_id=t AND x.branch=t AND x.kind='fx' AND x.data->>'currency'=s.currency
      AND (x.data->>'period')::date<=hi ORDER BY x.data->>'period' DESC,x.created DESC,x.id LIMIT 1) END rate
   FROM sites s CROSS JOIN LATERAL account_totals(t,s.branch,lo,hi) a
  ) SELECT jsonb_build_object('account',account,'currency',base,
    'missing',coalesce(string_agg(DISTINCT currency,', ') FILTER(WHERE rate IS NULL),''),
    'debit',CASE WHEN bool_and(rate IS NOT NULL) THEN round(sum(dr*rate),clinic_digits(base)) END,
    'credit',CASE WHEN bool_and(rate IS NOT NULL) THEN round(sum(cr*rate),clinic_digits(base)) END,
    'closing',CASE WHEN bool_and(rate IS NOT NULL) THEN round(sum(closing*rate),clinic_digits(base)) END)
   FROM balances GROUP BY account ORDER BY account;
 ELSIF k='finance' THEN
  RETURN QUERY SELECT to_jsonb(a) FROM account_totals(t,b,lo,hi) a ORDER BY account;
 ELSE
  PERFORM operation_require(dimension IN ('kind','day','state','provider'),'Choose a report grouping.');
  RETURN QUERY WITH items AS (
   SELECT e.*,CASE dimension WHEN 'day' THEN (e.created AT TIME ZONE desk_zone(t,b))::date::text
    WHEN 'provider' THEN coalesce(x.name,'—') WHEN 'state' THEN e.state ELSE e.kind END bucket
   FROM clinic_entries e LEFT JOIN app_users x ON x.tenant_id=t AND x.id=e.provider
   WHERE e.tenant_id=t AND e.branch=b AND e.created>=lo::timestamp AT TIME ZONE desk_zone(t,b)
    AND e.created<(hi+1)::timestamp AT TIME ZONE desk_zone(t,b)
    AND (coalesce(c->>'kind','')='' OR e.kind=c->>'kind')
    AND (r='admin' OR (r='billing' AND e.kind IN ('invoice','payment','refund','deposit','claim'))
     OR (r IN ('vet','nurse') AND e.kind IN ('encounter','lab','result','imaging','treatment','surgery'))
     OR (r='inventory' AND e.kind IN ('lot','movement','purchase','dispense'))
     OR (r='reception' AND e.kind IN ('queue','message','offer')))
  ) SELECT jsonb_build_object('group',bucket,'type',kind,'status',state,'count',count(*),
   'currency',currency,'amount',sum(amount)) FROM items GROUP BY bucket,kind,state,currency ORDER BY bucket,kind,state;
 END IF;
END $$;

CREATE FUNCTION operation_rows(t uuid,b uuid,u uuid,c jsonb) RETURNS SETOF jsonb LANGUAGE plpgsql STABLE AS $$
DECLARE k text:=c->>'action'; r text:=desk_guard(t,b,u); p uuid:=(c->>'patient')::uuid;
BEGIN
 PERFORM clinic_require(operation_allowed(r,k),'Access denied.','P4003','OPERATION_FORBIDDEN');
 IF k='branches' THEN
  RETURN QUERY SELECT jsonb_build_object('id',x.id,'name',x.name,'currency',clinic_currency(t,x.id),'zone',desk_zone(t,x.id))
   FROM (SELECT id,name FROM tenants WHERE id=t UNION ALL SELECT id,label FROM clinic_entries WHERE tenant_id=t AND kind='branch') x
   JOIN app_users a ON a.tenant_id=t AND a.id=u AND (a.desk_branch IS NULL OR a.desk_branch=x.id) ORDER BY x.name;
 ELSIF k='patient' THEN
  RETURN QUERY SELECT * FROM operation_patients(t,b,u,'',0);
 ELSIF k IN ('provider','staff') THEN
  RETURN QUERY SELECT jsonb_build_object('id',id,'name',name) FROM app_users WHERE tenant_id=t AND active
   AND (desk_branch IS NULL OR desk_branch=b) AND (k='staff' OR role='vet') ORDER BY name,id;
 ELSIF k IN ('tariffs','products','tests','suppliers','discounts','taxes','payers') THEN
  RETURN QUERY SELECT jsonb_build_object('id',id,'name',code||' · '||name) FROM master_entries WHERE tenant_id=t AND active AND kind=k ORDER BY name,id;
 ELSIF k='plans' THEN
  PERFORM operation_require(operation_patient(t,b,u,p),'Choose a patient.');
  RETURN QUERY SELECT jsonb_build_object('id',e.id,'name',concat_ws(' · ',e.label,
   e.quantity-coalesce((e.detail->>'used')::numeric,0),e.detail->>'through'))
   FROM clinic_entries e WHERE e.tenant_id=t AND e.branch=b AND e.patient=p AND e.kind='plan' AND e.state='active'
   AND (e.detail->>'through')::date>=(now() AT TIME ZONE desk_zone(t,b))::date ORDER BY e.detail->>'through',e.id;
 ELSIF k IN ('charges','chart') THEN
  PERFORM operation_require(operation_patient(t,b,u,p),'Choose a patient.');
  IF k='charges' THEN
   RETURN QUERY SELECT to_jsonb(a)||jsonb_build_object('service',m.name,'doctor',x.name)
    FROM operation_charges(t,b,p) a LEFT JOIN master_entries m ON m.tenant_id=t AND m.id=a.tariff AND m.active
    LEFT JOIN app_users x ON x.tenant_id=t AND x.id=a.provider ORDER BY a.category,a.description,a.source;
  ELSE
   RETURN QUERY SELECT jsonb_build_object('id',e.id,'name',e.label,'type',e.kind,'status',e.state,'version',e.version,
    'date',e.created,'body',e.detail->>'body','notes',e.detail->>'notes','linked',e.patient<>p,
    'comments',(SELECT string_agg(x.name||' · '||(z.data->>'body'),E'\n' ORDER BY z.created) FROM operation_events z
     JOIN app_users x ON x.tenant_id=t AND x.id=z.actor WHERE z.tenant_id=t AND z.branch=b AND z.kind='comment' AND z.link=e.id))
    FROM clinic_entries e WHERE e.tenant_id=t AND e.branch=b AND e.kind IN ('lab','imaging','result','encounter','surgery','treatment','prescription','prevention')
     AND (e.patient=p OR e.patient IN (SELECT subject FROM operation_events WHERE tenant_id=t AND kind='alias' AND link=p))
     ORDER BY e.created DESC,e.id;
  END IF;
 ELSIF k='mapping' THEN
  RETURN QUERY SELECT DISTINCT ON (x.data->>'category',x.subject)
   jsonb_build_object('category',x.data->>'category','item',a.name,'tariff',z.name,'active',z.active)
   FROM operation_events x JOIN master_entries z ON z.tenant_id=t AND z.id=x.link
   LEFT JOIN master_entries a ON a.tenant_id=t AND a.id=x.subject WHERE x.tenant_id=t AND x.branch=b AND x.kind='map'
   ORDER BY x.data->>'category',x.subject,x.created DESC,x.id;
 ELSIF k='receipt' THEN
  RETURN QUERY SELECT jsonb_build_object('id',i.id,'name',i.label,'patient',a.name,'owner',o.name,'date',i.created,'status',i.state,
    'currency',i.currency,'total',i.amount::text,'paid',i.detail->>'paid','refunded',i.detail->>'refunded','lines',i.detail->'lines',
    'payments',(SELECT string_agg(z.label||' · '||(z.detail->>'method')||' · '||z.amount::text,', ') FROM clinic_entries z
      WHERE z.tenant_id=t AND z.ref=i.id AND z.kind='payment'))
    FROM clinic_entries i JOIN animals a ON a.id=i.patient AND a.tenant_id=t JOIN owners o ON o.id=(i.detail->>'owner')::uuid AND o.tenant_id=t
    WHERE i.tenant_id=t AND i.branch=b AND i.kind='invoice' AND i.state NOT IN ('quoted','cancelled') ORDER BY i.created DESC,i.id;
 ELSIF k='chargeHistory' THEN
  RETURN QUERY SELECT jsonb_build_object('invoice',i.label,'resolution',coalesce(x.data->>'resolution','billed'),
    'reason',x.data->>'reason','source',coalesce(x.data->>'description',x.data->>'name'),
    'category',coalesce(x.data->>'category',x.kind),'units',coalesce(x.data->>'units',x.data->>'qty'),'date',x.created)
    FROM operation_events x LEFT JOIN clinic_entries i ON i.tenant_id=t AND i.id=x.link WHERE x.tenant_id=t AND x.branch=b
    AND x.kind IN ('allocated','sale') ORDER BY x.created DESC,x.id;
 ELSIF k='stock' THEN
  RETURN QUERY SELECT jsonb_build_object('id',e.id,'name',concat_ws(' · ',m.code,m.name,e.label,e.detail->>'through',s.available),
   'lot',e.label,'product',m.code,'units',s.available,'expiry',e.detail->>'through') FROM clinic_stock s
   JOIN clinic_entries e ON e.tenant_id=t AND e.id=s.lot JOIN master_entries m ON m.tenant_id=t AND m.id=(e.detail->>'product')::uuid
   WHERE s.tenant_id=t AND s.branch=b AND s.available>0 AND e.state='available' ORDER BY e.detail->>'through',e.id;
 ELSIF k='bins' THEN
  RETURN QUERY SELECT jsonb_build_object('lot',e.label,'bin',s.bin,'units',s.qty) FROM operation_bins s
   JOIN clinic_entries e ON e.tenant_id=t AND e.id=s.lot WHERE s.tenant_id=t AND s.branch=b ORDER BY s.bin,e.label;
 ELSIF k='procurement' THEN
  RETURN QUERY SELECT jsonb_build_object('id',a.policy,'name',m.name,'supplier',s.name,'onHand',a.on_hand,'ordered',a.pending,
    'required',a.required,'price',a.price) FROM operation_reorder(t,b) a JOIN master_entries m ON m.tenant_id=t AND m.id=a.product
    JOIN master_entries s ON s.tenant_id=t AND s.id=a.supplier ORDER BY a.required DESC,m.name;
 ELSIF k='quotes' THEN
  RETURN QUERY SELECT jsonb_build_object('id',x.id,'name',concat_ws(' · ',x.data->>'reference',m.name,s.name),
     'units',x.data->>'quantity','price',x.data->>'price','through',x.data->>'through','winner',a.subject=x.id,'closed',a.id IS NOT NULL)
    FROM operation_events x JOIN master_entries m ON m.tenant_id=t AND m.id=x.subject JOIN master_entries s ON s.tenant_id=t AND s.id=x.link
    LEFT JOIN operation_events a ON a.tenant_id=t AND a.branch=b AND a.kind='award' AND a.token=lower(x.data->>'reference')
    WHERE x.tenant_id=t AND x.branch=b AND x.kind='offerPrice' ORDER BY x.data->>'reference',(x.data->>'price')::numeric,x.id;
 ELSIF k='bank' THEN
  RETURN QUERY SELECT jsonb_build_object('account',a.data->>'name','currency',x.data->>'currency','reference',j.label,
    'original',line->>'original','rate',line->>'rate','local',j.amount,'status',j.state,'day',line->>'day')
    FROM operation_events x JOIN operation_events a ON a.tenant_id=t AND a.id=x.subject
    CROSS JOIN LATERAL jsonb_array_elements(x.data->'lines') line
    JOIN clinic_entries j ON j.tenant_id=t AND j.branch=b AND j.kind='statement' AND j.detail->>'batch'=x.link::text AND j.label=line->>'reference'
    WHERE x.tenant_id=t AND x.branch=b AND x.kind='feed' ORDER BY j.starts DESC,j.id;
 ELSIF k IN ('forms','accountList') THEN
  RETURN QUERY SELECT x.data||jsonb_build_object('id',x.id,'date',x.created) FROM operation_events x
    WHERE x.tenant_id=t AND x.branch=b AND x.kind=CASE WHEN k='forms' THEN 'form' ELSE 'account' END ORDER BY x.created DESC,x.id;
 ELSIF k='payHistory' THEN
  RETURN QUERY SELECT x.data||jsonb_build_object('staff',s.name,'type',x.kind,'status',z.state,'date',x.created)
   FROM operation_events x JOIN app_users s ON s.tenant_id=t AND s.id=x.subject LEFT JOIN clinic_entries z ON z.tenant_id=t AND z.id=x.link
   WHERE x.tenant_id=t AND x.branch=b AND x.kind IN ('contract','payslip') ORDER BY x.created DESC,x.id;
 ELSIF k='occupancy' THEN
  RETURN QUERY SELECT jsonb_build_object('ward',s.ward,'bed',s.bed,'patient',a.name,'since',s.admitted_at)
   FROM operation_stays s JOIN animals a ON a.tenant_id=t AND a.id=s.patient
   WHERE s.tenant_id=t AND s.branch=b AND s.discharged_at IS NULL ORDER BY s.ward,s.bed,s.id;
 ELSIF k='leads' THEN
  RETURN QUERY SELECT x.data||jsonb_build_object('id',x.id,'status',coalesce(z.data->>'outcome','open'),
   'next',y.data->>'due','note',y.data->>'note')
   FROM operation_events x LEFT JOIN operation_events z ON z.tenant_id=t AND z.branch=b AND z.kind='resolved' AND z.subject=x.id
   LEFT JOIN LATERAL (SELECT data FROM operation_events w WHERE w.tenant_id=t AND w.branch=b AND w.kind='follow' AND w.subject=x.id
      ORDER BY w.created DESC,w.id LIMIT 1) y ON true WHERE x.tenant_id=t AND x.branch=b AND x.kind='lead'
   ORDER BY (z.id IS NULL) DESC,x.created DESC,x.id;
 ELSIF k='decisions' THEN
  RETURN QUERY SELECT jsonb_build_object('patient',a.name,'scope',x.data->>'scope','date',x.created,'expires',x.data->>'expires',
     'status',coalesce(z.data->>'status',CASE WHEN (x.data->>'expires')::timestamptz<=now() THEN 'expired'
      WHEN a.owner_id<>x.link OR EXISTS(SELECT FROM operation_events y WHERE y.tenant_id=t AND y.branch=b AND y.kind='consentLink'
       AND y.subject=x.subject AND (y.created,y.id)>(x.created,x.id)) THEN 'superseded' ELSE 'pending' END),'register',z.link)
   FROM operation_events x JOIN animals a ON a.tenant_id=t AND a.id=x.subject
   LEFT JOIN operation_events z ON z.tenant_id=t AND z.branch=b AND z.kind='consentAnswer' AND z.subject=x.id
   WHERE x.tenant_id=t AND x.branch=b AND x.kind='consentLink' ORDER BY x.created DESC,x.id DESC;
 ELSIF k='contacts' THEN
  RETURN QUERY SELECT DISTINCT ON (x.subject) jsonb_build_object('patient',a.name,'status',x.data->>'state','channel',x.data->>'method',
    'days',x.data->>'days','consent',x.data->>'authority') FROM operation_events x JOIN animals a ON a.tenant_id=t AND a.id=x.subject
    WHERE x.tenant_id=t AND x.branch=b AND x.kind='reminder' ORDER BY x.subject,x.created DESC,x.id DESC;
 ELSIF k IN ('report','finance','consolidate') THEN RETURN QUERY SELECT * FROM operation_report(t,b,u,c);
 ELSE PERFORM operation_require(false,'Unknown view.'); END IF;
END $$;

CREATE INDEX operation_patient_name ON animals(tenant_id,name,id);
CREATE INDEX operation_branch_patient ON clinic_entries(tenant_id,branch,patient) WHERE patient IS NOT NULL;
CREATE INDEX operation_visit_patient ON module_records(tenant_id,(data->>'branch_id'),(data->>'patient_id')) WHERE module_id='appointments';

-- Apply limits before materialising the clinic directory. Keep linked aliases
-- searchable so their open financial items remain reachable.
CREATE FUNCTION operation_patients(t uuid,b uuid,u uuid,q text,skip_rows bigint) RETURNS SETOF jsonb LANGUAGE sql STABLE AS $$
 SELECT jsonb_build_object('id',a.id,'name',concat_ws(' · ',a.name,a.species,o.name,left(a.id::text,8),
   CASE WHEN l.id IS NOT NULL THEN 'Linked' END))
 FROM animals a JOIN owners o ON o.tenant_id=t AND o.id=a.owner_id
 JOIN app_users x ON x.tenant_id=t AND x.id=u AND x.active
 LEFT JOIN operation_events l ON l.tenant_id=t AND l.branch=t AND l.kind='alias' AND l.token=a.id::text
 WHERE a.tenant_id=t AND (x.desk_branch IS NULL OR (x.desk_branch=b AND (
   EXISTS(SELECT FROM clinic_entries e WHERE e.tenant_id=t AND e.branch=b AND e.patient=a.id)
   OR EXISTS(SELECT FROM module_records v WHERE v.tenant_id=t AND v.module_id='appointments'
    AND v.data->>'branch_id'=b::text AND v.data->>'patient_id'=a.id::text))))
 AND (q='' OR strpos(lower(concat_ws(' ',a.name,a.species,o.name,a.id)),lower(q))>0)
 ORDER BY a.name,a.id LIMIT 51 OFFSET skip_rows
$$;

CREATE FUNCTION operation_page(t uuid,b uuid,u uuid,c jsonb,q text,skip_rows bigint)
RETURNS SETOF jsonb LANGUAGE plpgsql STABLE AS $$
BEGIN
 IF c->>'action'='patient' THEN
  PERFORM clinic_require(operation_allowed(desk_guard(t,b,u),'patient'),'Access denied.','P4003','OPERATION_FORBIDDEN');
  RETURN QUERY SELECT * FROM operation_patients(t,b,u,q,skip_rows);
 ELSE
  RETURN QUERY SELECT item FROM operation_rows(t,b,u,c) item
    WHERE q='' OR strpos(lower(item::text),lower(q))>0 LIMIT 51 OFFSET skip_rows;
 END IF;
END $$;
