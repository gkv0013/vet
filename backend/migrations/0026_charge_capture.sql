-- Branch operations use the original stock, tariff, payroll and posting commands.
-- An append-only event records approved settings, decisions and source links.
CREATE TABLE operation_events (
 id uuid PRIMARY KEY DEFAULT gen_random_uuid(), tenant_id uuid NOT NULL,
 branch uuid NOT NULL, actor uuid NOT NULL, kind text NOT NULL, subject uuid,
 link uuid, token text, data jsonb NOT NULL CHECK(jsonb_typeof(data)='object'),
 created timestamptz NOT NULL DEFAULT clock_timestamp(),
 FOREIGN KEY(tenant_id,actor) REFERENCES app_users(tenant_id,id),
 UNIQUE(tenant_id,id), UNIQUE(tenant_id,branch,kind,token)
);
CREATE INDEX operation_find ON operation_events(tenant_id,branch,kind,subject,created DESC);
CREATE INDEX operation_link ON operation_events(tenant_id,branch,link,kind);
ALTER TABLE operation_events ENABLE ROW LEVEL SECURITY;
ALTER TABLE operation_events FORCE ROW LEVEL SECURITY;
CREATE POLICY clinic_scope ON operation_events
 USING(tenant_id=nullif(current_setting('app.tenant_id',true),'')::uuid)
 WITH CHECK(tenant_id=nullif(current_setting('app.tenant_id',true),'')::uuid);
CREATE TRIGGER preserve_operations BEFORE UPDATE OR DELETE OR TRUNCATE ON operation_events
 FOR EACH STATEMENT EXECUTE FUNCTION reject_audit_mutation();

CREATE FUNCTION operation_log(t uuid,b uuid,u uuid,k text,s uuid,l uuid,d jsonb,once_key text DEFAULT NULL)
RETURNS uuid LANGUAGE plpgsql AS $$
DECLARE event uuid;
BEGIN
 INSERT INTO operation_events(tenant_id,branch,actor,kind,subject,link,data,token)
 VALUES(t,b,u,k,s,l,d,once_key) RETURNING id INTO event;
 RETURN event;
END $$;

CREATE FUNCTION operation_new(t uuid,u uuid,k text,d jsonb) RETURNS uuid LANGUAGE sql AS $$
 SELECT (hospital_command(t,u,k,jsonb_build_object('fields',jsonb_strip_nulls(d)))->>'id')::uuid
$$;

CREATE FUNCTION operation_require(ok boolean,msg text) RETURNS void LANGUAGE sql AS $$
 SELECT clinic_require(ok,msg,'P4000','INVALID_OPERATION')
$$;

CREATE FUNCTION operation_patient(t uuid,b uuid,u uuid,p uuid) RETURNS boolean LANGUAGE sql STABLE AS $$
 SELECT EXISTS(SELECT FROM animals a JOIN app_users x ON x.tenant_id=a.tenant_id AND x.id=u AND x.active
 WHERE a.tenant_id=t AND a.id=p AND (x.desk_branch IS NULL OR (x.desk_branch=b AND (
 EXISTS(SELECT FROM clinic_entries e WHERE e.tenant_id=t AND e.branch=b AND e.patient=p)
 OR EXISTS(SELECT FROM module_records v WHERE v.tenant_id=t AND v.module_id='appointments'
 AND v.data->>'branch_id'=b::text AND v.data->>'patient_id'=p::text)))))
$$;

-- Admissions without an appointment belong to the home clinic. Local calendar
-- days, including admission day, are distinct even across daylight saving changes.
CREATE VIEW operation_stays WITH(security_invoker=true) AS
 SELECT a.tenant_id,coalesce(nullif(v.data->>'branch_id','')::uuid,a.tenant_id) branch,
 a.id,a.animal_id patient,a.admitted_at,a.discharged_at,a.ward,a.bed,a.visit_id
 FROM admissions a LEFT JOIN module_records v ON v.tenant_id=a.tenant_id AND v.id=a.visit_id;

CREATE FUNCTION operation_charges(t uuid,b uuid,p uuid)
RETURNS TABLE(source text,origin uuid,category text,description text,units int,tariff uuid,provider uuid,visit uuid)
LANGUAGE sql STABLE AS $$
 WITH items AS (
 SELECT e.id::text src,e.id orig,e.kind cat,e.label descr,
 CASE WHEN e.kind='dispense' THEN e.quantity::int-coalesce((SELECT sum(r.quantity)::int FROM clinic_entries r
   WHERE r.tenant_id=t AND r.kind='return' AND r.ref=e.id),0) ELSE 1 END qty,
 CASE e.kind WHEN 'dispense' THEN e.detail->>'product' WHEN 'lab' THEN e.detail->>'test' END selector,
 CASE WHEN e.kind='treatment' THEN (e.detail->>'base')::uuid END direct,e.provider clinician,e.visit_id vid
 FROM clinic_entries e WHERE e.tenant_id=t AND e.branch=b AND e.patient=p AND (
  (e.kind='treatment' AND e.state='performed') OR (e.kind='encounter' AND e.state='signed')
  OR (e.kind='lab' AND e.state IN ('processing','review','reported'))
  OR (e.kind='imaging' AND e.state IN ('acquired','review','reported'))
  OR (e.kind='surgery' AND e.state='completed') OR e.kind='prevention'
  OR (e.kind='dispense' AND e.state='posted'))
 UNION ALL
 SELECT 'stay/'||s.id||'/'||d::date,s.id,'bed',concat_ws(' · ',s.ward,s.bed,d::date),1,NULL,NULL,NULL,s.visit_id
 FROM operation_stays s CROSS JOIN LATERAL generate_series((s.admitted_at AT TIME ZONE desk_zone(t,b))::date::timestamp,
 (coalesce(s.discharged_at,now()) AT TIME ZONE desk_zone(t,b))::date::timestamp,'1 day') d
 WHERE s.tenant_id=t AND s.branch=b AND s.patient=p
 UNION ALL
 SELECT o.id::text,o.id,'supply',e.label,e.quantity::int,e.detail->>'product',NULL,NULL,NULL
 FROM operation_events o JOIN clinic_entries e ON e.tenant_id=t AND e.id=o.link
 WHERE o.tenant_id=t AND o.branch=b AND o.kind='consume' AND o.subject=p
 )
 SELECT i.src,i.orig,i.cat,i.descr,i.qty,coalesce(i.direct,m.link),i.clinician,i.vid FROM items i
 LEFT JOIN LATERAL (SELECT x.link FROM operation_events x WHERE x.tenant_id=t AND x.branch=b AND x.kind='map'
  AND x.data->>'category'=i.cat AND (x.subject IS NULL OR x.subject::text=i.selector)
  ORDER BY (x.subject IS NOT NULL) DESC,x.created DESC,x.id LIMIT 1) m ON true
 WHERE i.qty>0 AND NOT EXISTS(SELECT FROM operation_events o WHERE o.tenant_id=t AND o.branch=b
  AND o.kind='allocated' AND o.token=i.src)
$$;

CREATE FUNCTION operation_resolve(t uuid,b uuid,u uuid,c jsonb) RETURNS uuid LANGUAGE plpgsql AS $$
DECLARE p uuid:=(c->>'patient')::uuid; line record; benefit uuid; resolved uuid; e clinic_entries;
 reason text:=btrim(c->>'reference'); k text:=c->>'action';
BEGIN
 PERFORM operation_require(operation_patient(t,b,u,p) AND length(reason) BETWEEN 2 AND 120,'Choose a patient and document the reason.');
 SELECT * INTO line FROM operation_charges(t,b,p) WHERE source=c->>'source';
 PERFORM clinic_require(FOUND,'Charge already resolved or unavailable.','P4009','CHARGES_CHANGED');
 IF k='cover' THEN
  PERFORM operation_require(line.category='encounter' AND EXISTS(SELECT FROM clinic_entries WHERE tenant_id=t AND branch=b
   AND patient=p AND kind='plan' AND state='active' AND id=(c->>'plan')::uuid),'Apply a patient membership to one signed visit.');
  benefit:=operation_new(t,u,'redeem',jsonb_build_object('ref',c->>'plan','name',reason));
 END IF;
 IF line.category='treatment' THEN
  SELECT * INTO STRICT e FROM clinic_entries WHERE tenant_id=t AND id=line.origin;
  PERFORM hospital_command(t,u,'treatment',jsonb_build_object('id',e.id,'version',e.version,'move','excluded'));
 END IF;
 resolved:=operation_log(t,b,u,'allocated',line.origin,benefit,to_jsonb(line)||jsonb_build_object('reason',reason,'resolution',k),line.source);
 RETURN resolved;
END $$;

CREATE FUNCTION operation_checkout(t uuid,b uuid,u uuid,cmd jsonb) RETURNS jsonb LANGUAGE plpgsql AS $$
DECLARE
 p uuid:=(cmd->>'patient')::uuid; doc uuid:=(cmd->>'provider')::uuid; picks jsonb:=coalesce(cmd->'sources','[]');
 cart jsonb:=coalesce(cmd->'cart','[]'); item jsonb; rows_json jsonb:='[]'; refs jsonb:='[]'; stock jsonb:='[]';
 line record; lot clinic_entries; rate uuid; bill clinic_entries; paid uuid; movement uuid;
 tender text:=cmd->>'method'; receipt text:=btrim(cmd->>'reference'); qty int; fields jsonb; preview jsonb;
BEGIN
 PERFORM operation_require(operation_patient(t,b,u,p) AND EXISTS(SELECT FROM app_users WHERE tenant_id=t AND id=doc
  AND active AND role='vet' AND (desk_branch IS NULL OR desk_branch=b)),'Select a patient and veterinarian at this branch.');
 PERFORM operation_require(jsonb_array_length(picks)+jsonb_array_length(cart) BETWEEN 1 AND 50,'Select 1 to 50 items.');
 FOR line IN SELECT * FROM operation_charges(t,b,p) WHERE source IN (SELECT jsonb_array_elements_text(picks)) ORDER BY source LOOP
  PERFORM operation_require(line.tariff IS NOT NULL AND (line.provider IS NULL OR line.provider=doc),
   'Set a tariff and group charges by veterinarian.');
  rows_json:=rows_json||jsonb_build_object('tariff',line.tariff,'qty',line.units);
  refs:=refs||to_jsonb(line);
 END LOOP;
 PERFORM clinic_require(jsonb_array_length(refs)=jsonb_array_length(picks),'Charges changed or already billed. Refresh.','P4009','CHARGES_CHANGED');
 IF jsonb_array_length(cart)>0 THEN
  PERFORM clinic_require(desk_guard(t,b,u)='admin','Stock sales require inventory and billing access.','P4003','SALE_FORBIDDEN');
 END IF;
 FOR item IN SELECT value FROM jsonb_array_elements(cart) LOOP
  PERFORM operation_require(item->>'qty' ~ '^[1-9][0-9]{0,3}$','Enter whole sale units.');
  qty:=(item->>'qty')::int;
  SELECT e.* INTO lot FROM clinic_entries e JOIN clinic_stock s ON s.tenant_id=t AND s.lot=e.id AND s.branch=b
   WHERE e.tenant_id=t AND e.id=(item->>'lot')::uuid AND e.kind='lot' AND e.state='available'
   AND (e.detail->>'through')::date>=(now() AT TIME ZONE desk_zone(t,b))::date AND s.available>=qty;
  PERFORM operation_require(FOUND AND NOT stock @> jsonb_build_array(jsonb_build_object('lot',lot.id)),'Check stock, batch and expiry. Combine repeated batches.');
  SELECT link INTO rate FROM operation_events WHERE tenant_id=t AND branch=b AND kind='map'
   AND data->>'category'='retail' AND subject=(lot.detail->>'product')::uuid ORDER BY created DESC,id LIMIT 1;
  PERFORM operation_require(rate IS NOT NULL,'Set a retail tariff for the product.');
  rows_json:=rows_json||jsonb_build_object('tariff',rate,'qty',qty);
  stock:=stock||jsonb_build_object('lot',lot.id,'qty',qty,'name',lot.label);
 END LOOP;
 fields:=jsonb_strip_nulls(jsonb_build_object('branch',b,'patient',p,'provider',doc,'lines',rows_json,
  'tax',cmd->>'tax','discount',cmd->>'discount','payer',cmd->>'payer','notes','Consolidated checkout'));
 bill.tenant_id:=t; bill.branch:=b; bill.patient:=p; bill.provider:=doc; bill.currency:=clinic_currency(t,b); bill.detail:=fields;
 bill:=clinic_quote(bill,(now() AT TIME ZONE (SELECT time_zone FROM tenants WHERE id=t))::date);
 preview:=jsonb_build_object('total',bill.amount::text,'currency',bill.currency,'lines',bill.detail->'lines','sources',refs,'cart',stock,
   'patient',p,'provider',doc,'owner',bill.detail->>'owner');
 IF cmd->>'action'='preview' THEN RETURN preview; END IF;
 PERFORM clinic_require(cmd->>'signature'=md5(preview::text),'Review current prices before issuing.','P4009','PRICE_CHANGED');
 bill.id:=operation_new(t,u,'invoice',fields);
 PERFORM hospital_command(t,u,'invoice',jsonb_build_object('id',bill.id,'version',1,'move','issued'));
 SELECT * INTO STRICT bill FROM clinic_entries e WHERE e.tenant_id=t AND e.id=bill.id;
 PERFORM clinic_require(bill.detail->'lines'=preview->'lines' AND bill.amount=(preview->>'total')::numeric,
  'The charge calculation changed.','P4009','PRICE_CHANGED');
 FOR item IN SELECT value FROM jsonb_array_elements(refs) LOOP
  PERFORM operation_log(t,b,u,'allocated',(item->>'origin')::uuid,bill.id,item,item->>'source');
  IF item->>'category'='treatment' THEN
   UPDATE clinic_entries SET state='quoted',detail=detail||jsonb_build_object('invoice',bill.id)
    WHERE tenant_id=t AND id=(item->>'origin')::uuid AND kind='treatment' AND state='performed';
  END IF;
 END LOOP;
 FOR item IN SELECT value FROM jsonb_array_elements(stock) LOOP
  movement:=operation_new(t,u,'movement',jsonb_build_object('branch',b,'ref',item->>'lot','quantity',item->'qty','method','Issue','name',bill.label||' sale'));
  PERFORM operation_log(t,b,u,'sale',movement,bill.id,item);
 END LOOP;
 PERFORM operation_require(tender IN ('Invoice','Cash','Card','Transfer','UPI'),'Select how the invoice was settled.');
 IF tender<>'Invoice' THEN
  paid:=operation_new(t,u,'payment',jsonb_build_object('ref',bill.id,'amount',bill.amount,'method',tender,'name',receipt));
 END IF;
 RETURN preview||jsonb_build_object('id',bill.id,'label',bill.label,'payment',paid,'method',tender,'reference',receipt);
END $$;
