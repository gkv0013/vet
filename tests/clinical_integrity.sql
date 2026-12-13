-- Disposable transaction only, run after the migrations as vet_work_test.
DO $$
DECLARE
 clinic uuid := '11111111-1111-4111-8111-111111111111';
 vet uuid := gen_random_uuid(); rec uuid := gen_random_uuid(); person uuid := gen_random_uuid();
 n int;
BEGIN
 PERFORM set_config('app.tenant_id',clinic::text,true);
 INSERT INTO app_users(id,tenant_id,name,email,role,password_hash)
 VALUES(vet,clinic,'Test clinician',vet::text,'vet','disabled');
 PERFORM set_config('app.actor_id',vet::text,true), set_config('app.request_id',gen_random_uuid()::text,true);
 INSERT INTO module_records(id,tenant_id,module_id,title,status,data)
 VALUES (rec,clinic,'consultations','Original','signed','{}');
 BEGIN
   UPDATE module_records SET status='amended',version=2 WHERE id=rec;
   RAISE EXCEPTION 'Missing reason accepted';
 EXCEPTION WHEN SQLSTATE 'P4000' THEN NULL; END;
 PERFORM set_config('app.reason','Correction',true);
 UPDATE module_records SET status='amended',title='Corrected',version=2 WHERE id=rec;
 ASSERT (SELECT array_agg(title ORDER BY version) FROM clinical_revisions WHERE record_id=rec)
   =ARRAY['Original','Corrected'];
 BEGIN
   UPDATE clinical_revisions SET title='Rewritten' WHERE record_id=rec;
   RAISE EXCEPTION 'Revision mutated';
 EXCEPTION WHEN insufficient_privilege THEN NULL; END;
 BEGIN
   UPDATE module_records SET status='draft',version=3 WHERE id=rec;
   RAISE EXCEPTION 'Signed record unlocked';
 EXCEPTION WHEN SQLSTATE 'P4009' THEN NULL; END;
 PERFORM set_config('app.tenant_id','22222222-2222-4222-8222-222222222222',true);
 ASSERT NOT EXISTS (SELECT FROM clinical_revisions WHERE record_id=rec);
 PERFORM set_config('app.tenant_id',clinic::text,true);
 INSERT INTO owners(id,tenant_id,name) VALUES (person,clinic,'Synthetic');
 INSERT INTO animals(id,tenant_id,owner_id,name,species)
 SELECT md5('p'||i)::uuid,clinic,person,'Animal '||i,'Dog' FROM generate_series(1,1010)i;
 INSERT INTO admissions(id,tenant_id,animal_id,ward,bed,reason,stage,admitted_at,discharged_at,disposition)
 SELECT md5('a'||i)::uuid,clinic,md5('p'||i)::uuid,'QA',i::text,'Test',
 CASE WHEN i<=505 THEN 'discharged' ELSE 'admitted' END,now()-interval '2 days',
 CASE WHEN i<=505 THEN now()-interval '1 day' END,CASE WHEN i<=505 THEN 'transfer' END
 FROM generate_series(1,1010)i;
 INSERT INTO care_tasks(id,tenant_id,admission_id,name,kind,due_at)
 SELECT gen_random_uuid(),clinic,md5('a'||i)::uuid,'Follow-up','observation',now()+interval '1 day'
 FROM generate_series(1,505)i;
 FOR n IN 0..1 LOOP
   ASSERT (SELECT count(*) FROM stay_page(clinic,n=1,500,500))=5;
   ASSERT (SELECT count(DISTINCT doc->>'id') FROM (
     SELECT doc FROM stay_page(clinic,n=1,0,500) doc UNION ALL
     SELECT doc FROM stay_page(clinic,n=1,500,500) doc) q)=505;
 END LOOP;
END $$;
