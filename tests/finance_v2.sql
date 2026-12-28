-- The London midnight boundary differs from the home tenant. A shift
-- starting at 23:00 London time must be selected AND reserved on that day.
DO $test$
DECLARE
 t uuid:='11111111-1111-4111-8111-111111111111'; u uuid; v uuid; b uuid; dest uuid;
 today date:=(now() AT TIME ZONE 'Europe/London')::date; work_day date:=today-5;
 clock_in timestamptz; card uuid; contract_id uuid; slip_id uuid; payroll_id uuid;
 first_bank uuid; other_bank uuid; destination_bank uuid; foreign_bank uuid; stmt uuid; book_id uuid;
 x jsonb; y jsonb; a text; line_id uuid; posting uuid; zn text;
BEGIN
 PERFORM set_config('app.tenant_id',t::text,true);
 SELECT id INTO STRICT u FROM app_users WHERE email='a';
 SELECT id INTO STRICT v FROM app_users WHERE email='v';
 SELECT id INTO STRICT b FROM clinic_entries WHERE kind='branch' AND label='London';
 PERFORM set_config('app.actor_id',u::text,true);
 PERFORM set_config('app.request_id',gen_random_uuid()::text,true);
 zn:=desk_zone(t,b);
 clock_in:=(work_day+time '23:00') AT TIME ZONE zn;
 ASSERT (clock_in AT TIME ZONE 'Asia/Kolkata')::date<>work_day;
 first_bank:=operation_finance(t,b,u,'{"action":"account","currency":"GBP","reference":"Payroll"}');
 other_bank:=operation_finance(t,b,u,'{"action":"account","currency":"GBP","reference":"Other"}');
 x:=jsonb_build_object('action','contribution','day',work_day-3,'code','TEST','employee',5,'employer',10,
   'floor',50,'ceiling',350,'reference','Fictional rule');
 BEGIN PERFORM finance_v2_command(t,b,v,x); RAISE EXCEPTION 'Vet changed pay policy';
 EXCEPTION WHEN SQLSTATE 'P4003' THEN NULL; END;
 PERFORM finance_v2_command(t,b,u,x);
 x:=jsonb_build_object('action','contract','staff',v,'period',work_day-5,'through',today,
   'price',80,'hours',4,'factor',1,'withhold',5,'reference','Original');
 contract_id:=operation_finance(t,b,u,x);
 x:=jsonb_build_object('action','amendContract','id',contract_id,'revision',contract_id,'day',work_day-2,
   'price',100,'hours',3,'factor',1.5,'withhold',10,'reference','Amended');
 PERFORM finance_v2_command(t,b,u,x);
 BEGIN PERFORM finance_v2_command(t,b,u,x); RAISE EXCEPTION 'Repeated amendment';
 EXCEPTION WHEN SQLSTATE 'P4009' THEN NULL; END;
 card:=operation_new(t,u,'timecard',jsonb_build_object('branch',b,'provider',v,'start',clock_in,'end',clock_in+interval '4 hours'));
 PERFORM pg_temp.advance(card,'approved');
 x:=jsonb_build_object('action','payslip','staff',v,'period',work_day,'through',work_day);
 BEGIN PERFORM operation_finance(t,b,u,x||jsonb_build_object('period',work_day-4)); RAISE EXCEPTION 'Crossed policy effective date';
 EXCEPTION WHEN SQLSTATE 'P4000' THEN NULL; END;
 payroll_id:=operation_finance(t,b,u,x);
 BEGIN PERFORM operation_finance(t,b,u,x); RAISE EXCEPTION 'Repeated payroll';
 EXCEPTION WHEN SQLSTATE 'P4009' THEN NULL; END;
 SELECT id,data INTO STRICT slip_id,y FROM operation_events WHERE kind='payslip' AND link=payroll_id;
 ASSERT (y->>'gross')::numeric=450 AND (y->>'employee')::numeric=15 AND (y->>'employer')::numeric=30 AND (y->>'net')::numeric=390;
 ASSERT (SELECT state='reserved' FROM clinic_entries WHERE id=card);
 PERFORM pg_temp.advance(payroll_id,'posted');
 ASSERT (SELECT sum(amount)=480 FROM clinic_journal WHERE source_id=payroll_id);
 x:=jsonb_build_object('action','payNet','id',slip_id,'account',first_bank,'reference','Manual payout 1','amount',390,'confirmed',true);
 y:=finance_v2_command(t,b,u,x);
 BEGIN PERFORM finance_v2_command(t,b,u,x||'{"reference":"Duplicate"}'); RAISE EXCEPTION 'Paid twice';
 EXCEPTION WHEN unique_violation THEN NULL; END;
 PERFORM finance_v2_command(t,b,u,jsonb_build_object('action','correctPayment','id',y->>'id','version',1,
  'confirmed',true,'reference','Corrected unpaid transfer'));
 ASSERT (SELECT sum(closing) FROM account_totals(t,b,work_day,today) WHERE account='Payroll clearing')=-390;
 PERFORM finance_v2_command(t,b,u,x||'{"reference":"New payout"}');
 PERFORM finance_v2_command(t,b,u,x||'{"action":"payEmployer","amount":30,"reference":"Employer payout"}');
 PERFORM finance_v2_command(t,b,u,x||'{"action":"payDeductions","amount":60,"reference":"Withholding payout"}');
 ASSERT (SELECT sum(closing) FROM account_totals(t,b,work_day,today)
         WHERE account IN ('Payroll clearing','Employer contributions payable','Payroll deductions payable'))=0;
 -- Create a prior-day bank posting for an independent account cutoff.
 INSERT INTO clinic_entries(tenant_id,branch,kind,state,label,actor,currency,amount)
  VALUES(t,b,'adjustment','posted','Test opening',u,'GBP',25) RETURNING id INTO book_id;
 INSERT INTO clinic_journal(tenant_id,branch,source_id,debit,credit,amount,currency,created)
  VALUES(t,b,book_id,'Bank','Opening equity',25,'GBP',clock_in);
 x:=jsonb_build_object('action','assign','source',book_id,'version',1,'account',first_bank,'reference','Opening');
 y:=finance_v2_command(t,b,u,x);
 x:=jsonb_build_object('action','feed','account',first_bank,'reference','Demo',
  'lines',jsonb_build_array(jsonb_build_object('day',work_day,'amount','25','reference','opening')));
 PERFORM operation_finance(t,b,u,x);
 SELECT id INTO STRICT stmt FROM finance_bank_lines WHERE account_id=first_bank;
 PERFORM finance_v2_command(t,b,u,jsonb_build_object('action','match','id',stmt,'lineVersion',1,'account',first_bank,
   'source',book_id,'version',1,'assignment',y->>'id','reference','Matched opening'));
 PERFORM finance_v2_command(t,b,u,jsonb_build_object('action','accountClose','day',work_day,'account',first_bank,
    'balance',25,'reference','Signoff'));
 BEGIN PERFORM accounting_save(t,b,u,jsonb_build_object('action','unmatch','id',stmt,'version',2,'currency','GBP','note','Example'));
  RAISE EXCEPTION 'Reopened closed line';
 EXCEPTION WHEN SQLSTATE 'P4009' THEN NULL; END;
 x:=jsonb_set(x,'{lines,0,reference}','"second"');
 BEGIN PERFORM operation_finance(t,b,u,x); RAISE EXCEPTION 'Accepted closed period';
 EXCEPTION WHEN SQLSTATE 'P4009' THEN NULL; END;
 PERFORM operation_finance(t,b,u,x||jsonb_build_object('account',other_bank));
 ASSERT finance_account_cutoff(t,b,other_bank)='-infinity'::date;
 -- An offset clears both sides in the same account even if the reversal
 -- did not carry an explicit allocation.
 x:='{"action":"adjust","debit":"Bank fees","credit":"Bank","amount":"8","note":"Test correction","reference":"Reversed","currency":"GBP"}';
 posting:=(accounting_save(t,b,u,x)->>'id')::uuid;
 PERFORM finance_v2_command(t,b,u,jsonb_build_object('action','assign','account',first_bank,
  'source',posting,'version',1,'reference','Reversal source'));
 y:=accounting_save(t,b,u,jsonb_build_object('action','reverse','version',1,'id',posting,'currency','GBP',
   'reference','Offset reversal','note','Fictional posting'));
 PERFORM accounting_offset(t,b,u,jsonb_build_object('action','offset','id',y->>'id','version',1,'currency','GBP','note','Unpaid correction'));
 ASSERT (SELECT count(*) FROM finance_bank_book z WHERE z.account_id=first_bank AND z.line=(y->>'id')::uuid)=2;
 foreign_bank:=operation_finance(t,b,u,'{"action":"account","currency":"USD","reference":"Dollar"}');
 PERFORM operation_finance(t,b,u,jsonb_build_object('action','fx','currency','USD','period',today,'rate',0.8,'reference','Test rate'));
 PERFORM operation_finance(t,b,u,jsonb_build_object('action','feed','account',foreign_bank,'reference','Demo',
    'lines',jsonb_build_array(jsonb_build_object('day',today,'amount','10','reference','settle'))));
 SELECT id INTO STRICT line_id FROM finance_bank_lines WHERE account_id=foreign_bank;
 y:=accounting_save(t,b,u,'{"action":"adjust","debit":"Bank","credit":"Other income","amount":"7","note":"Carrying amount","reference":"FX1","currency":"GBP"}');
 x:=jsonb_build_object('action','realize','source',y->>'id','id',line_id,'account',foreign_bank,'lineVersion',1,
    'foreignAmount',10,'difference',1,'version',1,'reference','FX2');
 BEGIN PERFORM finance_v2_command(t,b,u,x||'{"difference":2}'); RAISE EXCEPTION 'Wrong exchange difference';
 EXCEPTION WHEN SQLSTATE 'P4000' THEN NULL; END;
 PERFORM finance_v2_command(t,b,u,x);
 ASSERT EXISTS(SELECT FROM clinic_journal WHERE branch=b AND credit='Realized FX gain' AND amount=1);
 ASSERT (SELECT count(*) FROM bank_matches WHERE line=line_id)=2;
 ASSERT (finance_position(t,b,foreign_bank,today)->>'difference')::numeric=0;
 PERFORM accounting_save(t,b,u,jsonb_build_object('action','unmatch','id',line_id,'version',2,'currency','GBP','note','Review adjustment'));
 BEGIN PERFORM finance_v2_command(t,b,u,x||'{"lineVersion":3,"reference":"Unwanted extra FX"}'); RAISE EXCEPTION 'Repeated realization';
 EXCEPTION WHEN SQLSTATE 'P4009' THEN NULL; END;
 dest:=operation_new(t,u,'branch','{"name":"York","country":"GB","currency":"GBP","language":"English"}');
 destination_bank:=operation_finance(t,dest,u,'{"action":"account","currency":"GBP","reference":"York operating"}');
 y:=finance_v2_command(t,b,u,jsonb_build_object('action','interbranch','account',first_bank,'destination',dest,
   'destinationAccount',destination_bank,'amount','35','reference','Internal bank transfer','confirmed',true));
 PERFORM operation_finance(t,t,u,jsonb_build_object('action','fx','currency','GBP','period',today,'rate',105,'reference','Closing'));
 ASSERT (SELECT count(*) FROM operation_report(t,t,u,jsonb_build_object('action','consolidate','from',work_day,'to',today)) r
    WHERE r?'eliminatedClosing' AND (r->>'closing')::numeric=0)=2;
 PERFORM finance_v2_command(t,b,u,jsonb_build_object('action','correctPayment','id',y->>'id','version',1,
  'confirmed',true,'reference','Cancelled paired transfer'));
 ASSERT NOT EXISTS(SELECT FROM clinic_entries WHERE kind IN ('financePayment','financeReceipt')
   AND detail->>'purpose'='interbranch' AND state='posted');
 ASSERT (SELECT sum(closing) FROM account_totals(t,b,work_day,today) WHERE account='Interbranch receivable')=0;
 ASSERT (SELECT sum(closing) FROM account_totals(t,dest,work_day,today) WHERE account='Interbranch payable')=0;
 FOREACH a IN ARRAY ARRAY['accounts','statements','postings','contracts','contributions','payouts','transfers','closings','payments'] LOOP
  PERFORM * FROM finance_v2_rows(t,b,u,jsonb_build_object('action',a,'account',other_bank));
  BEGIN PERFORM * FROM finance_v2_rows(t,b,v,jsonb_build_object('action',a)); RAISE EXCEPTION 'Unauthorized read';
  EXCEPTION WHEN SQLSTATE 'P4003' THEN NULL; END;
 END LOOP;
 PERFORM set_config('app.tenant_id','22222222-2222-4222-8222-222222222222',true);
 ASSERT NOT EXISTS(SELECT FROM finance_bank_lines) AND NOT EXISTS(SELECT FROM finance_bank_book);
 RAISE NOTICE 'Verified payroll time zones, rule snapshots, contract revisions, settlement, account isolation, FX and eliminations.';
END $test$;
