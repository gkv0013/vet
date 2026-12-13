-- On page one the review index can yield documents directly in order. For
-- offsets, discard skipped IDs before expanding nested clinical documents.
CREATE OR REPLACE FUNCTION stay_page(clinic uuid, departed boolean, start_row bigint, page_size bigint)
RETURNS SETOF jsonb LANGUAGE sql STABLE AS $$
 WITH outstanding AS NOT MATERIALIZED (
   SELECT d.* FROM admission_documents d
   WHERE d.tenant_id=clinic AND d.discharged_at IS NOT NULL
     AND (EXISTS (SELECT FROM lab_results r WHERE r.tenant_id=d.tenant_id
              AND r.admission_id=d.id AND r.status<>'communicated')
       OR EXISTS (SELECT FROM care_tasks t WHERE t.tenant_id=d.tenant_id
              AND t.admission_id=d.id AND t.status='scheduled'))
 ), later AS MATERIALIZED (
   SELECT id,tenant_id,discharged_at FROM outstanding
   WHERE departed AND start_row>0
   ORDER BY discharged_at DESC,id LIMIT page_size OFFSET start_row
 ), active AS MATERIALIZED (
   SELECT id,tenant_id,ward,bed,admitted_at FROM admissions
   WHERE NOT departed AND tenant_id=clinic AND discharged_at IS NULL
   ORDER BY ward,bed,admitted_at,id LIMIT page_size OFFSET start_row
 )
 (SELECT document FROM outstanding WHERE departed AND start_row=0
  ORDER BY discharged_at DESC,id LIMIT page_size)
 UNION ALL
 (SELECT d.document FROM later p JOIN admission_documents d USING (tenant_id,id)
  WHERE departed AND start_row>0 ORDER BY p.discharged_at DESC,p.id)
 UNION ALL
 (SELECT d.document FROM active p JOIN admission_documents d USING (tenant_id,id)
  WHERE NOT departed ORDER BY p.ward,p.bed,p.admitted_at,p.id)
$$;
