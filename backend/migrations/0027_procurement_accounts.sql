-- Stock locations are subdivisions of the authoritative branch ledger.
CREATE VIEW operation_bins WITH(security_invoker=true) AS
 SELECT tenant_id,branch,subject lot,data->>'bin' bin,sum((data->>'delta')::int) qty
 FROM operation_events WHERE kind='bin' GROUP BY 1,2,3,4 HAVING sum((data->>'delta')::int)>0;

CREATE FUNCTION operation_pick_guard() RETURNS trigger LANGUAGE plpgsql AS $$
DECLARE batch uuid:=coalesce((NEW.detail->>'lot')::uuid,NEW.ref);
 reserved numeric;
BEGIN
 SELECT sum(qty) INTO reserved FROM operation_bins WHERE tenant_id=NEW.tenant_id AND branch=NEW.branch AND lot=batch;
 IF reserved IS NULL THEN RETURN NEW; END IF;
 PERFORM clinic_require((SELECT available FROM clinic_stock WHERE tenant_id=NEW.tenant_id AND branch=NEW.branch AND lot=batch)
   >=NEW.quantity+reserved,
   'Pick the required units from their storage bin before issuing.','P4009','PICK_REQUIRED');
 RETURN NEW;
END $$;
CREATE TRIGGER pick_before_issue BEFORE INSERT ON clinic_entries FOR EACH ROW
 WHEN (NEW.kind IN ('movement','dispense')) EXECUTE FUNCTION operation_pick_guard();

CREATE FUNCTION operation_reorder(t uuid,b uuid)
RETURNS TABLE(policy uuid,product uuid,supplier uuid,on_hand numeric,pending numeric,required int,price numeric)
LANGUAGE sql STABLE AS $$
 WITH rules AS (SELECT DISTINCT ON(subject) * FROM operation_events
  WHERE tenant_id=t AND branch=b AND kind='reorder' ORDER BY subject,created DESC,id),
 amounts AS (
 SELECT r.*,coalesce((SELECT sum(s.available) FROM clinic_stock s JOIN clinic_entries e ON e.tenant_id=t AND e.id=s.lot
  WHERE s.tenant_id=t AND s.branch=b AND e.state='available' AND e.detail->>'product'=r.subject::text
  AND (e.detail->>'through')::date>=(now() AT TIME ZONE desk_zone(t,b))::date AND
   (SELECT x.action FROM branch_actions x WHERE x.tenant_id=t AND x.branch=b AND x.subject=e.id
     AND x.action IN ('holdLot','releaseLot') ORDER BY x.created DESC,x.id LIMIT 1) IS DISTINCT FROM 'holdLot'),0) qty,
 coalesce((SELECT sum(e.quantity-coalesce((e.detail->>'received')::numeric,0)) FROM clinic_entries e
  WHERE e.tenant_id=t AND e.branch=b AND e.kind='purchase' AND e.state IN ('draft','approved','partial')
  AND e.detail->>'product'=r.subject::text),0) inbound
 FROM rules r)
 SELECT a.id,a.subject,a.link,a.qty,a.inbound,
  CASE WHEN a.qty+a.inbound<(a.data->>'minimum')::int THEN
   (ceil(((a.data->>'target')::int-a.qty-a.inbound)/(a.data->>'pack')::numeric)*(a.data->>'pack')::int)::int ELSE 0 END,
  (a.data->>'price')::numeric FROM amounts a
$$;

CREATE FUNCTION operation_supply(t uuid,b uuid,u uuid,c jsonb) RETURNS uuid LANGUAGE plpgsql AS $$
DECLARE k text:=c->>'action'; prod uuid:=(c->>'product')::uuid; vendor uuid:=(c->>'supplier')::uuid;
 batch uuid:=(c->>'lot')::uuid; pet uuid:=(c->>'patient')::uuid; n int:=(c->>'quantity')::int;
 ref text:=btrim(c->>'reference'); loc text:=upper(btrim(c->>'bin')); price numeric;
 qty numeric; selected operation_events; item record; target uuid; proposal uuid:=(c->>'proposal')::uuid;
BEGIN
 IF k IN ('putAway','pick','consume') THEN
  SELECT s.available INTO qty FROM clinic_stock s WHERE s.tenant_id=t AND s.branch=b AND s.lot=batch;
  PERFORM operation_require(FOUND AND n BETWEEN 1 AND 9999,'Check batch and quantity.');
  IF k='consume' THEN
   PERFORM operation_require(operation_patient(t,b,u,pet),'Choose a patient at this site.');
   target:=operation_new(t,u,'movement',jsonb_build_object('branch',b,'ref',batch,'method','Issue','name',ref,'quantity',n));
   RETURN operation_log(t,b,u,k,pet,target,jsonb_build_object('lot',batch,'quantity',n,'reference',ref),lower(ref));
  END IF;
  PERFORM operation_require(length(loc) BETWEEN 1 AND 50 AND CASE WHEN k='pick' THEN
   (SELECT x.qty FROM operation_bins x WHERE x.tenant_id=t AND x.branch=b AND x.lot=batch AND x.bin=loc)>=n
   ELSE qty-coalesce((SELECT sum(x.qty) FROM operation_bins x WHERE x.tenant_id=t AND x.branch=b AND x.lot=batch),0)>=n END,
   'Check bin and available units.');
  RETURN operation_log(t,b,u,'bin',batch,NULL,jsonb_build_object('bin',loc,'delta',CASE WHEN k='pick' THEN -n ELSE n END));
 ELSIF k='replenish' THEN
  SELECT * INTO item FROM operation_reorder(t,b) WHERE policy=(c->>'policy')::uuid;
  PERFORM clinic_require(FOUND AND item.required>0 AND item.required=n,'Demand changed. Refresh reorder quantities.','P4009','REORDER_CHANGED');
  prod:=item.product; vendor:=item.supplier; price:=item.price;
 ELSIF k='award' THEN
  SELECT * INTO selected FROM operation_events WHERE tenant_id=t AND branch=b AND id=proposal AND kind='offerPrice';
  PERFORM operation_require(FOUND AND (selected.data->>'through')::date>=(now() AT TIME ZONE desk_zone(t,b))::date,'Choose a current supplier quote.');
  prod:=selected.subject; vendor:=selected.link; price:=(selected.data->>'price')::numeric; n:=(selected.data->>'quantity')::int;
 ELSE
  PERFORM operation_require(EXISTS(SELECT FROM master_entries WHERE tenant_id=t AND id=prod AND kind='products' AND active)
   AND EXISTS(SELECT FROM master_entries WHERE tenant_id=t AND id=vendor AND kind='suppliers' AND active),'Choose a product and supplier.');
  price:=accounting_amount(c->>'price',clinic_currency(t,b));
  IF k='reorder' THEN
   PERFORM operation_require((c->>'minimum')::int BETWEEN 1 AND 9999 AND (c->>'pack')::int BETWEEN 1 AND 9999
     AND (c->>'target')::int BETWEEN (c->>'minimum')::int AND 9999,'Check reorder levels and pack size.');
   RETURN operation_log(t,b,u,k,prod,vendor,jsonb_build_object('minimum',(c->>'minimum')::int,'pack',(c->>'pack')::int,'target',(c->>'target')::int,'price',price));
  END IF;
  PERFORM operation_require(k='offerPrice' AND length(ref) BETWEEN 1 AND 60 AND n BETWEEN 1 AND 9999
    AND (c->>'through')::date>=(now() AT TIME ZONE desk_zone(t,b))::date AND NOT EXISTS(SELECT FROM operation_events
     WHERE tenant_id=t AND branch=b AND kind='offerPrice' AND lower(data->>'reference')=lower(ref)
     AND (subject<>prod OR (data->>'quantity')::int<>n)),'Keep the same product and quantity for competing offers.');
  RETURN operation_log(t,b,u,k,prod,vendor,jsonb_build_object('reference',ref,'quantity',n,'price',price,'through',(c->>'through')::date),lower(ref)||'/'||vendor);
 END IF;
 target:=operation_new(t,u,'purchase',jsonb_build_object('branch',b,'product',prod,'supplier',vendor,'quantity',n,'price',price,'name',ref));
 PERFORM operation_log(t,b,u,k,coalesce(proposal,(c->>'policy')::uuid),target,jsonb_build_object('quantity',n,'price',price),lower(selected.data->>'reference'));
 RETURN target;
END $$;

-- Use the branch statement rules and matching engine. Each imported batch
-- carries its account and each converted row keeps the original amount.
CREATE FUNCTION operation_finance(t uuid,b uuid,u uuid,c jsonb) RETURNS uuid LANGUAGE plpgsql AS $$
DECLARE k text:=c->>'action'; ref text:=btrim(c->>'reference'); code text:=upper(c->>'currency');
 base text:=clinic_currency(t,b); ac operation_events; rate numeric; item jsonb; rows_json jsonb:='[]';
 converted numeric; batch uuid; employee uuid:=(c->>'staff')::uuid; lo date:=(c->>'period')::date; hi date:=(c->>'through')::date;
 hrs numeric; bonus numeric; deduction numeric; net numeric; pay uuid;
BEGIN
 IF k='account' THEN
  PERFORM operation_require(code ~ '^[A-Z]{3}$' AND length(ref) BETWEEN 1 AND 48,'Use a currency code and unique account alias.');
  RETURN operation_log(t,b,u,k,NULL,NULL,jsonb_build_object('name',ref,'currency',code),lower(ref));
 ELSIF k='fx' THEN
  rate:=(c->>'rate')::numeric;
  PERFORM operation_require(code ~ '^[A-Z]{3}$' AND rate BETWEEN 0.00000001 AND 1000000 AND isfinite(lo)
   AND length(ref) BETWEEN 1 AND 100,'Specify an effective rate, date and source.');
  RETURN operation_log(t,b,u,k,NULL,NULL,jsonb_build_object('currency',code,'rate',rate,'period',lo,'source',ref));
 ELSIF k='feed' THEN
  SELECT * INTO ac FROM operation_events WHERE tenant_id=t AND branch=b AND kind='account' AND id=(c->>'account')::uuid;
  PERFORM operation_require(FOUND AND jsonb_array_length(c->'lines') BETWEEN 1 AND 200,'Choose an account and up to 200 rows.');
  code:=ac.data->>'currency';
  FOR item IN SELECT value FROM jsonb_array_elements(c->'lines') LOOP
   rate:=1;
   IF code<>base THEN
    SELECT (data->>'rate')::numeric INTO rate FROM operation_events WHERE tenant_id=t AND branch=b AND kind='fx'
     AND data->>'currency'=code AND (data->>'period')::date<=(item->>'day')::date
     ORDER BY data->>'period' DESC,created DESC,id LIMIT 1;
   END IF;
   PERFORM operation_require(rate IS NOT NULL AND item->>'amount' ~ '^-?[0-9]{1,12}([.][0-9]{1,4})?$'
     AND length(btrim(item->>'reference')) BETWEEN 1 AND 48,'Check the amount, reference and effective exchange rate.');
   converted:=round((item->>'amount')::numeric*rate,clinic_digits(base));
   rows_json:=rows_json||jsonb_build_object('day',item->>'day','amount',converted::text,'reference',(ac.data->>'name')||'/'||btrim(item->>'reference'),
    'rate',rate,'original',item->>'amount');
  END LOOP;
  batch:=(accounting_save(t,b,u,jsonb_build_object('action','importBank','currency',base,'note',ref,'lines',rows_json))->>'id')::uuid;
  RETURN operation_log(t,b,u,k,ac.id,batch,jsonb_build_object('lines',rows_json,'source',ref,'currency',code));
 END IF;
 PERFORM operation_require(EXISTS(SELECT FROM app_users WHERE tenant_id=t AND id=employee AND active AND (desk_branch IS NULL OR desk_branch=b))
  AND isfinite(lo) AND isfinite(hi) AND lo<=hi,'Check employee and dates.');
 IF k='contract' THEN
  rate:=accounting_amount(c->>'price',base);
  PERFORM operation_require(length(ref) BETWEEN 1 AND 80 AND (c->>'hours')::numeric BETWEEN 1 AND 744
   AND (c->>'factor')::numeric BETWEEN 1 AND 10 AND (c->>'withhold')::numeric BETWEEN 0 AND 100 AND NOT EXISTS(
    SELECT FROM operation_events WHERE tenant_id=t AND branch=b AND kind='contract' AND subject=employee
     AND (data->>'through')::date>=lo AND (data->>'period')::date<=hi),'Check contract overlap, normal hours, overtime and withholding.');
  RETURN operation_log(t,b,u,k,employee,NULL,jsonb_build_object('period',lo,'through',hi,'price',rate,'hours',(c->>'hours')::numeric,
   'factor',(c->>'factor')::numeric,'withhold',(c->>'withhold')::numeric,'reference',ref,'currency',base),lower(ref));
 END IF;
 SELECT * INTO ac FROM operation_events WHERE tenant_id=t AND branch=b AND kind='contract' AND subject=employee
  AND (data->>'period')::date<=lo AND (data->>'through')::date>=hi;
 PERFORM operation_require(k='payslip' AND FOUND AND hi<=(now() AT TIME ZONE desk_zone(t,b))::date,'Select one covered period ending by today.');
 SELECT sum(extract(epoch FROM ends-starts))/3600 INTO hrs FROM clinic_entries WHERE tenant_id=t AND branch=b
  AND provider=employee AND kind='timecard' AND state='approved'
  AND (starts AT TIME ZONE (SELECT time_zone FROM tenants WHERE id=t))::date BETWEEN lo AND hi;
 PERFORM operation_require(hrs>0,'Approve time for this employee before preparing payroll.');
 rate:=(ac.data->>'price')::numeric;
 bonus:=round(greatest(hrs-(ac.data->>'hours')::numeric,0)*rate*((ac.data->>'factor')::numeric-1),clinic_digits(base));
 deduction:=round((hrs*rate+bonus)*(ac.data->>'withhold')::numeric/100,clinic_digits(base));
 pay:=operation_new(t,u,'payroll',jsonb_build_object('branch',b,'provider',employee,'period',lo,'through',hi,'price',rate,
    'bonus',nullif(bonus,0),'deduction',nullif(deduction,0)));
 SELECT amount INTO net FROM clinic_entries WHERE tenant_id=t AND id=pay;
 PERFORM operation_log(t,b,u,k,employee,pay,jsonb_build_object('period',lo,'through',hi,'contract',ac.id,
  'hours',round(hrs,3),'rate',rate,'premium',bonus,'withheld',deduction,'net',net,'currency',base));
 RETURN pay;
END $$;
