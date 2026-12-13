-- Store a fully priced estimate. Invoice issue never recalculates historical prices.
CREATE FUNCTION clinic_quote(e clinic_entries,day_of date) RETURNS clinic_entries LANGUAGE plpgsql AS $$
DECLARE
 item jsonb; m master_entries; policy clinic_entries; rule clinic_entries; rate clinic_entries; d jsonb:=e.detail;
 digits int:=clinic_digits(e.currency); species_id uuid; rows_json jsonb:='[]'; units int;
 price numeric; gross numeric; net numeric; tax numeric; reduction numeric; pct numeric; due numeric; fee numeric;
 total numeric:=0; taxes numeric:=0; owner uuid; tax_id uuid; discount_id uuid;
BEGIN
 PERFORM clinic_check(jsonb_typeof(d->'lines')='array' AND jsonb_array_length(d->'lines') BETWEEN 1 AND 50,'Add 1 to 50 service lines.');
 SELECT a.owner_id,s.id INTO owner,species_id FROM animals a LEFT JOIN master_entries s ON s.tenant_id=a.tenant_id AND s.kind='species' AND lower(s.name)=lower(a.species)
 WHERE a.tenant_id=e.tenant_id AND a.id=e.patient;
 SELECT * INTO policy FROM clinic_entries WHERE tenant_id=e.tenant_id AND kind='policy' AND branch=e.branch AND detail->>'effective'<=day_of::text
 ORDER BY detail->>'effective' DESC LIMIT 1;
 FOR item IN SELECT value FROM jsonb_array_elements(d->'lines') LOOP
  PERFORM clinic_check(item->>'qty' ~ '^[1-9][0-9]{0,3}$','Select a quantity between 1 and 9999.');
  units:=(item->>'qty')::int;
  SELECT a.* INTO m FROM master_entries a JOIN master_entries b ON b.tenant_id=a.tenant_id AND b.id=a.parent_id AND b.active
   WHERE a.tenant_id=e.tenant_id AND a.kind='tariffs' AND a.active AND a.id=(item->>'tariff')::uuid;
  PERFORM clinic_check(FOUND,'Select an active service tariff.');
  BEGIN
   SELECT r.* INTO STRICT rate FROM clinic_entries r WHERE r.tenant_id=e.tenant_id AND r.kind='rate' AND r.branch=e.branch AND r.state='active'
    AND r.detail->>'base'=m.id::text AND r.detail->>'effective'<=day_of::text AND coalesce(r.detail->>'through','9999-12-31')>=day_of::text
    AND (r.provider IS NULL OR r.provider=e.provider) AND (NOT r.detail?'species' OR r.detail->>'species'=species_id::text)
    AND (NOT r.detail?'payer' OR r.detail->>'payer'=d->>'payer')
    ORDER BY ((r.provider IS NOT NULL)::int+(r.detail?'species')::int+(r.detail?'payer')::int) DESC,r.detail->>'effective' DESC FETCH FIRST ROW WITH TIES;
  EXCEPTION WHEN no_data_found THEN rate:=NULL;
   WHEN too_many_rows THEN PERFORM clinic_check(false,'Two prices have equal priority. Deactivate the conflicting rate.','P4009');
  END;
  PERFORM clinic_check(rate.id IS NOT NULL OR e.currency=clinic_currency(e.tenant_id,e.tenant_id),'Configure a local rate for this service and currency first.');
  price:=coalesce(rate.amount,m.amount);
  tax_id:=coalesce(d->>'tax',rate.detail->>'tax')::uuid; discount_id:=coalesce(d->>'discount',rate.detail->>'discount')::uuid;
  SELECT amount INTO pct FROM master_entries WHERE tenant_id=e.tenant_id AND kind='taxes' AND active AND id=tax_id;
  PERFORM clinic_check(pct IS NOT NULL OR tax_id IS NULL,'Recheck the tax configured on this rate.');
  SELECT amount INTO reduction FROM master_entries WHERE tenant_id=e.tenant_id AND kind='discounts' AND active AND id=discount_id;
  PERFORM clinic_check(reduction IS NOT NULL OR discount_id IS NULL,'Recheck the discount configured on this rate.');
  gross:=price*units; reduction:=round(gross*coalesce(reduction,0)/100,digits); net:=gross-reduction;
  IF policy.detail->>'taxMode'='Inclusive' THEN
    tax:=round(net*coalesce(pct,0)/(100+coalesce(pct,0)),digits); net:=net-tax;
  ELSE tax:=round(net*coalesce(pct,0)/100,digits); END IF;
  due:=net+tax; total:=total+due; taxes:=taxes+tax;
  SELECT * INTO rule FROM clinic_entries WHERE tenant_id=e.tenant_id AND branch=e.branch AND kind='rule' AND state='active' AND provider=e.provider
   AND detail->>'effective'<=day_of::text AND (NOT detail?'service' OR detail->>'service'=m.parent_id::text)
   ORDER BY (detail?'service') DESC, detail->>'effective' DESC LIMIT 1;
  fee:=round((rule.detail->>'value')::numeric * CASE WHEN rule.detail->>'method'='Fixed' THEN units
     WHEN rule.detail->>'calculation'='Net' THEN net/100 ELSE gross/100 END,digits);
  rows_json:=rows_json||jsonb_build_object('tariff',m.id,'name',m.name,'qty',units,'price',price,'rate',rate.id,'discount',reduction,
    'tax',tax,'net',net,'total',due,'rule',rule.id,'basis',rule.detail->>'basis','commission',coalesce(fee,0));
 END LOOP;
 PERFORM clinic_check(total>0,'The invoice must have a positive total.');
 e.amount:=total;
 e.detail:=d||jsonb_build_object('lines',rows_json,'taxTotal',taxes,'prefix',coalesce(policy.detail->>'prefix','INV'),'footer',policy.detail->>'footer','owner',owner,'paid',0,'refunded',0);
 RETURN e;
END $$;
CREATE FUNCTION clinic_post(e clinic_entries,dr text,cr text,v numeric) RETURNS void LANGUAGE plpgsql AS $$
BEGIN
 IF v IS NULL OR v=0 THEN RETURN; END IF;
 INSERT INTO clinic_journal(tenant_id,branch,source_id,debit,credit,amount,currency)
 VALUES(e.tenant_id,e.branch,e.id,CASE WHEN v>0 THEN dr ELSE cr END,CASE WHEN v>0 THEN cr ELSE dr END,abs(v),e.currency);
END $$;
CREATE FUNCTION clinic_bill(e clinic_entries) RETURNS void LANGUAGE plpgsql AS $$
DECLARE bill clinic_entries; receipt clinic_entries; dep clinic_entries; t uuid:=e.tenant_id;
 inv numeric; collected numeric; earn numeric:=0; n int:=clinic_digits(e.currency); paid numeric; refunded numeric; credit numeric; tax numeric;
BEGIN
 IF e.kind='invoice' THEN bill:=e;
 ELSIF e.kind='payment' THEN SELECT * INTO STRICT bill FROM clinic_entries WHERE tenant_id=t AND id=e.ref FOR UPDATE;
 ELSE
  SELECT * INTO STRICT receipt FROM clinic_entries WHERE tenant_id=t AND id=e.ref FOR UPDATE;
  SELECT * INTO STRICT bill FROM clinic_entries WHERE tenant_id=t AND id=receipt.ref FOR UPDATE;
 END IF;
 SELECT coalesce(sum((l->>'commission')::numeric) FILTER(WHERE l->>'basis'='Invoices'),0),
        coalesce(sum((l->>'commission')::numeric) FILTER(WHERE l->>'basis'='Collections'),0)
 INTO inv,collected FROM jsonb_array_elements(bill.detail->'lines') l;
 tax:=(bill.detail->>'taxTotal')::numeric;
 paid:=(bill.detail->>'paid')::numeric; refunded:=(bill.detail->>'refunded')::numeric;
 IF e.kind='invoice' THEN
  PERFORM clinic_post(e,'Receivables','Service revenue',e.amount-tax);
  PERFORM clinic_post(e,'Receivables','Tax payable',tax);
  earn:=inv;
 ELSIF e.kind='payment' THEN
  PERFORM clinic_check(paid+e.amount<=bill.amount,'Payment exceeds the outstanding amount.','P4009');
  PERFORM clinic_check((e.detail->>'method'='Deposit')=(e.detail?'deposit'),'Select a deposit only for a deposit allocation.');
  IF e.detail?'deposit' THEN
   SELECT * INTO STRICT dep FROM clinic_entries WHERE tenant_id=t AND id=(e.detail->>'deposit')::uuid FOR UPDATE;
   credit:=coalesce((dep.detail->>'applied')::numeric,0)+e.amount;
   PERFORM clinic_check(dep.patient=e.patient AND dep.branch=e.branch AND credit<=dep.amount AND dep.detail->>'owner'=bill.detail->>'owner','Check deposit balance, owner, patient and branch.');
   UPDATE clinic_entries SET detail=detail||jsonb_build_object('applied',credit),state=CASE WHEN credit=amount THEN 'applied' ELSE 'available' END WHERE id=dep.id AND tenant_id=t;
  END IF;
  PERFORM clinic_post(e,CASE WHEN e.detail?'deposit' THEN 'Owner deposits' WHEN e.detail->>'method'='Cash' THEN 'Cash' ELSE 'Bank' END,'Receivables',e.amount);
  earn:=round(collected*(paid+e.amount-refunded)/bill.amount,n)-round(collected*(paid-refunded)/bill.amount,n);
  UPDATE clinic_entries SET detail=detail||jsonb_build_object('paid',paid+e.amount),state=CASE WHEN paid+e.amount=amount THEN 'paid' ELSE 'partial' END WHERE tenant_id=t AND id=bill.id;
 ELSE
  PERFORM clinic_check((SELECT sum(amount) FROM clinic_entries WHERE tenant_id=t AND kind='refund' AND ref=receipt.id)<=receipt.amount,'This receipt has insufficient refundable balance.','P4009');
  credit:=round(tax*(refunded+e.amount)/bill.amount,n)-round(tax*refunded/bill.amount,n);
  PERFORM clinic_post(e,'Service revenue','Cash',e.amount-credit);
  PERFORM clinic_post(e,'Tax payable','Cash',credit);
  earn:=round(inv*refunded/bill.amount,n)-round(inv*(refunded+e.amount)/bill.amount,n)
   +round(collected*(paid-refunded-e.amount)/bill.amount,n)-round(collected*(paid-refunded)/bill.amount,n);
  UPDATE clinic_entries SET detail=detail||jsonb_build_object('refunded',refunded+e.amount),
   state=CASE WHEN refunded+e.amount=amount THEN 'refunded' ELSE state END WHERE tenant_id=t AND id=bill.id;
 END IF;
 IF earn<>0 THEN
  INSERT INTO clinic_entries(tenant_id,kind,state,label,branch,patient,provider,ref,amount,currency,actor,detail)
  VALUES(t,'earning','pending',bill.label||' · '||e.label,bill.branch,bill.patient,bill.provider,bill.id,earn,bill.currency,
    current_setting('app.actor_id')::uuid,jsonb_build_object('source',e.id));
 END IF;
END $$;
