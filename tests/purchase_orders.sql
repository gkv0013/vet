DO $supply$
DECLARE
 t uuid:='11111111-1111-4111-8111-111111111111'; admin_id uuid; vet_id uuid; branch2 uuid; stock uuid:=gen_random_uuid();
 biller uuid:=gen_random_uuid(); a uuid:=gen_random_uuid(); b uuid:=gen_random_uuid(); vendor uuid; doc uuid; l1 uuid; l2 uuid;
 ticket uuid; batch uuid; k text; po supply_orders; c jsonb; input jsonb; row1 jsonb; row2 jsonb; future date:=current_date+60;
BEGIN
 PERFORM set_config('app.tenant_id',t::text,true);
 PERFORM set_config('app.request_id',gen_random_uuid()::text,true);
 SELECT id INTO STRICT admin_id FROM app_users WHERE email='a';
 SELECT id INTO STRICT vet_id FROM app_users WHERE email='v';
 SELECT id INTO STRICT vendor FROM master_entries WHERE kind='suppliers' AND code='S';
 SELECT id INTO STRICT branch2 FROM clinic_entries WHERE kind='branch' AND label='London';
 INSERT INTO app_users(id,tenant_id,name,email,role,password_hash,desk_branch) VALUES
 (stock,t,'Store','stock-fixture@example.invalid','inventory','!',t),
 (biller,t,'Cashier','bills-fixture@example.invalid','billing','!',t);
 INSERT INTO master_entries(id,tenant_id,kind,name,code) VALUES
 (a,t,'products','Fictional A','MULTIA'),(b,t,'products','Fictional B','MULTIB');
 PERFORM office_v2_command(t,t,admin_id,jsonb_build_object('action','rule','workflow','purchase','threshold',75,
   'enabled',true,'reviewers',jsonb_build_array(admin_id)));
 input:=jsonb_build_object('action','create','supplier',vendor,'reference','PO-MULTI','lines',jsonb_build_array(
  jsonb_build_object('product',a,'quantity',5,'price','10.20'),jsonb_build_object('product',b,'quantity',4,'price',10)));
 BEGIN PERFORM supply_v2_command(t,t,biller,input); RAISE EXCEPTION 'Billing ordered inventory';
 EXCEPTION WHEN SQLSTATE 'P4003' THEN NULL; END;
 BEGIN PERFORM supply_v2_rows(t,branch2,stock,'{"action":"orders"}'); RAISE EXCEPTION 'Other branch';
 EXCEPTION WHEN SQLSTATE 'P4003' THEN NULL; END;
 BEGIN PERFORM supply_v2_rows(t,t,vet_id,'{"action":"balances"}'); RAISE EXCEPTION 'Clinical payable access';
 EXCEPTION WHEN SQLSTATE 'P4003' THEN NULL; END;
 BEGIN PERFORM supply_v2_command(t,t,stock,jsonb_set(input,'{lines,1,product}',to_jsonb(gen_random_uuid())));
  RAISE EXCEPTION 'Accepted inactive product';
 EXCEPTION WHEN SQLSTATE 'P4000' THEN NULL; END;
 ASSERT NOT EXISTS(SELECT FROM clinic_entries WHERE label='PO-MULTI/01');
 doc:=(supply_v2_command(t,t,stock,input)->>'id')::uuid;
 SELECT * INTO STRICT po FROM supply_orders WHERE id=doc;
 ASSERT po.amount=91 AND po.lines=2 AND po.status='draft';
 SELECT id INTO STRICT l1 FROM supply_lines WHERE order_id=doc AND position=1;
 SELECT id INTO STRICT l2 FROM supply_lines WHERE order_id=doc AND position=2;
 ASSERT (SELECT count(*) FROM office_reviews WHERE subject IN (l1,l2))=2;
 c:=jsonb_build_object('action','approve','id',doc,'snapshot',po.snapshot);
 BEGIN PERFORM supply_v2_command(t,t,admin_id,c); RAISE EXCEPTION 'Bypassed combined threshold';
 EXCEPTION WHEN SQLSTATE 'P4009' THEN NULL; END;
 FOR ticket IN SELECT id FROM office_reviews WHERE subject IN (l1,l2) LOOP
  PERFORM office_v2_command(t,t,admin_id,jsonb_build_object('action','vote','ticket',ticket,'step',0,'decision','approve','reason','Reviewed'));
 END LOOP;
 BEGIN PERFORM hospital_command(t,admin_id,'purchase',jsonb_build_object('id',l1,'version',1,'move','approved'));
  RAISE EXCEPTION 'Bypassed grouped approval';
 EXCEPTION WHEN SQLSTATE 'P4009' THEN NULL; END;
 PERFORM supply_v2_command(t,t,admin_id,c);
 BEGIN PERFORM supply_v2_command(t,t,admin_id,c); RAISE EXCEPTION 'Stale approval';
 EXCEPTION WHEN SQLSTATE 'P4009' THEN NULL; END;
 SELECT * INTO STRICT po FROM supply_orders WHERE id=doc;
 row1:=jsonb_build_object('id',l1,'quantity',2,'batch','MultiBatchA','through',future);
 row2:=jsonb_build_object('id',l2,'quantity',4,'batch','MultiBatchB','through',future);
 c:=jsonb_build_object('action','receive','id',doc,'snapshot',po.snapshot,'reference','GRN-MULTI-1','note','Delivered',
   'lines',jsonb_build_array(row1,row2));
 BEGIN PERFORM supply_v2_command(t,t,stock,jsonb_set(c,'{lines,1,quantity}','8')); RAISE EXCEPTION 'Accepted excess';
 EXCEPTION WHEN SQLSTATE 'P4009' THEN NULL; END;
 ASSERT NOT EXISTS(SELECT FROM clinic_entries WHERE ref=l1);
 PERFORM supply_v2_command(t,t,stock,c);
 SELECT * INTO STRICT po FROM supply_orders WHERE id=doc;
 ASSERT po.status='partial' AND po.due=60.4;
 SELECT id INTO STRICT batch FROM clinic_entries WHERE ref=l1 AND kind='lot';
 BEGIN
  PERFORM accounting_save(t,t,biller,jsonb_build_object('action','paySupplier','id',l1,'version',3,'currency',po.currency,
   'reference','Premature','amount','10','note','Unmatched')); RAISE EXCEPTION 'Payment before match';
 EXCEPTION WHEN SQLSTATE 'P4009' THEN NULL; END;
 PERFORM supply_v2_command(t,t,stock,c||jsonb_build_object('reference','GRN-MULTI-2','snapshot',po.snapshot,
  'lines',jsonb_build_array(row1||'{"quantity":3,"batch":"MultiBatchC"}')));
 SELECT * INTO STRICT po FROM supply_orders WHERE id=doc;
 ASSERT po.status='received' AND po.net=91;
 BEGIN
  PERFORM service_save(t,t,biller,jsonb_build_object('action','supplierBill','id',l2,'version',3,
    'note','Isolated attempt','reference','EXTERNAL-MULTI','amount','40'));
  RAISE EXCEPTION 'Matched one line through the legacy desk';
 EXCEPTION WHEN SQLSTATE 'P4009' THEN NULL; END;
 c:=jsonb_build_object('action','match','id',doc,'snapshot',po.snapshot,'reference','SUPBILL-1','note','Matched','amount','90');
 BEGIN PERFORM supply_v2_command(t,t,biller,c); RAISE EXCEPTION 'Accepted variance';
 EXCEPTION WHEN SQLSTATE 'P4009' THEN NULL; END;
 PERFORM supply_v2_command(t,t,biller,c||'{"amount":"91"}');
 SELECT * INTO STRICT po FROM supply_orders WHERE id=doc;
 ASSERT po.status='matched' AND po.billed=91;
 PERFORM operation_supply(t,t,stock,jsonb_build_object('action','putAway','lot',batch,'quantity',2,'bin','SHELF'));
 BEGIN
  PERFORM supply_v2_command(t,t,stock,jsonb_build_object('action','return','id',doc,'snapshot',po.snapshot,'reference','SUP-CR-1',
    'note','Defective','quantity',1,'lot',batch,'version',1));
  RAISE EXCEPTION 'Returned reserved stock';
 EXCEPTION WHEN SQLSTATE 'P4009' THEN NULL; END;
 PERFORM operation_supply(t,t,stock,jsonb_build_object('action','pick','lot',batch,'quantity',2,'bin','SHELF'));
 PERFORM supply_v2_command(t,t,stock,jsonb_build_object('action','return','id',doc,'snapshot',po.snapshot,'reference','SUP-CR-1',
   'note','Defective','quantity',1,'lot',batch,'version',1));
 SELECT * INTO STRICT po FROM supply_orders WHERE id=doc;
 ASSERT po.due=80.8 AND po.billed=91;
 ASSERT (SELECT available FROM clinic_stock WHERE branch=t AND lot=batch)=1;
 c:=jsonb_build_object('action','pay','id',doc,'snapshot',po.snapshot,'reference','SUPPAY-1','note','Bank','amount','60','confirmed',true);
 BEGIN PERFORM supply_v2_command(t,t,biller,c||'{"confirmed":false}'); RAISE EXCEPTION 'Unconfirmed supplier transfer';
 EXCEPTION WHEN SQLSTATE 'P4009' THEN NULL; END;
 BEGIN PERFORM supply_v2_command(t,t,biller,c||'{"amount":"81"}'); RAISE EXCEPTION 'Paid more than balance';
 EXCEPTION WHEN SQLSTATE 'P4009' THEN NULL; END;
 PERFORM supply_v2_command(t,t,biller,c);
 SELECT * INTO STRICT po FROM supply_orders WHERE id=doc;
 ASSERT po.status='partPaid' AND po.due=20.8;
 ASSERT (SELECT count(*) FROM clinic_entries WHERE kind='supplier_payment' AND ref IN (l1,l2))=2;
 PERFORM supply_v2_command(t,t,biller,c||jsonb_build_object('snapshot',po.snapshot,'reference','SUPPAY-2','amount','20.8'));
 SELECT * INTO STRICT po FROM supply_orders WHERE id=doc;
 ASSERT po.status='settled' AND po.due=0 AND po.paid=po.net;
 BEGIN
  PERFORM supply_v2_command(t,t,stock,jsonb_build_object('action','return','id',doc,'snapshot',po.snapshot,
   'reference','SUP-CR-2','note','Late return','quantity',1,'lot',batch,'version',1));
  RAISE EXCEPTION 'Return overcredited settled order';
 EXCEPTION WHEN SQLSTATE 'P4009' THEN NULL; END;
 FOREACH k IN ARRAY string_to_array('orders lines lots products suppliers balances history',' ') LOOP
  ASSERT EXISTS(SELECT FROM supply_v2_rows(t,t,admin_id,jsonb_build_object('action',k,'id',doc))), k;
 END LOOP;
 doc:=(supply_v2_command(t,t,stock,input||'{"reference":"PO-CANCEL"}')->>'id')::uuid;
 SELECT * INTO STRICT po FROM supply_orders WHERE id=doc;
 PERFORM supply_v2_command(t,t,stock,jsonb_build_object('action','cancel','id',doc,'snapshot',po.snapshot,'note','Wrong quantities'));
 ASSERT (SELECT status FROM supply_orders WHERE id=doc)='cancelled';
 RAISE NOTICE 'Verified consolidated orders, independent review, partial receipts, returns, bill matching and settlement.';
END $supply$;
