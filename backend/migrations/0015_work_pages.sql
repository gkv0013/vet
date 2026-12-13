CREATE INDEX clinic_rows_page ON clinic_entries(tenant_id,created DESC,id);
CREATE INDEX clinic_posting_page ON clinic_journal(tenant_id,id DESC);
CREATE INDEX clinic_master_page ON master_entries(tenant_id,name,id) WHERE active;
-- Return only the detail fields needed for references outside the selected workspace.
-- Preserve the original role checks and never expose invoice commission data to clinical users.
CREATE FUNCTION clinic_workspace_page(t uuid,who uuid,day_of date,section text,start_row bigint,chunk int) RETURNS jsonb LANGUAGE plpgsql STABLE AS $$
DECLARE role_name text; forms jsonb; data jsonb; postings jsonb; stock jsonb; slots jsonb; masters jsonb;
BEGIN
 SELECT role INTO role_name FROM app_users WHERE tenant_id=t AND id=who AND active;
 PERFORM clinic_check(role_name IS NOT NULL AND t::text=current_setting('app.tenant_id',true),'Access denied.','P4003');
 SELECT jsonb_object_agg(key,value) INTO forms FROM jsonb_each(clinic_form()) WHERE value->'read'?role_name;

 PERFORM clinic_check(forms?section,'Access denied.','P4003');
 SELECT jsonb_agg((to_jsonb(e)-'tenant_id'-'actor'-'detail'-'share_hash')||jsonb_build_object(
    'patientName',a.name,'providerName',u.name,'amount',e.amount::text,'detail',
    CASE WHEN e.kind<>section AND NOT (section='balance' AND e.kind='lot') THEN
      CASE e.kind
       WHEN 'invoice' THEN jsonb_build_object('paid',e.detail->'paid')
       WHEN 'template' THEN jsonb_build_object('body',e.detail->'body')
       WHEN 'lot' THEN jsonb_build_object('product',e.detail->'product','through',e.detail->'through')
       WHEN 'queue' THEN jsonb_build_object('visit',e.detail->'visit')
       ELSE '{}'::jsonb END
     WHEN e.kind='invoice' AND role_name NOT IN ('admin','billing') THEN
       jsonb_set(e.detail,'{lines}',(SELECT coalesce(jsonb_agg(l-ARRAY['basis','commission','rule']),'[]') FROM jsonb_array_elements(e.detail->'lines') l))
     ELSE e.detail END) ORDER BY e.created DESC,e.id)
 INTO data FROM (SELECT * FROM clinic_entries WHERE tenant_id=t AND forms?kind
     ORDER BY created DESC,id LIMIT chunk OFFSET start_row) e
 LEFT JOIN animals a ON a.tenant_id=t AND a.id=e.patient
 LEFT JOIN app_users u ON u.tenant_id=t AND u.id=e.provider;
 IF section IN ('journal','report') AND forms?'journal' THEN
    SELECT jsonb_agg((to_jsonb(q)-'tenant_id')||jsonb_build_object('amount',q.amount::text) ORDER BY q.id DESC)
      INTO postings FROM (SELECT * FROM clinic_journal WHERE tenant_id=t ORDER BY id DESC LIMIT chunk OFFSET start_row) q;
 END IF;
 IF section='balance' AND forms?'balance' THEN
    SELECT jsonb_agg(to_jsonb(b)-'tenant_id' ORDER BY b.branch,b.lot) INTO stock
      FROM (SELECT * FROM clinic_stock WHERE tenant_id=t ORDER BY branch,lot LIMIT chunk OFFSET start_row) b;
 END IF;
 IF start_row=0 AND section='slots' AND day_of IS NOT NULL THEN slots:=clinic_openings(t,day_of); END IF;
 SELECT jsonb_agg(to_jsonb(m) ORDER BY name,id) INTO masters FROM (
   SELECT kind,name,id,amount FROM master_entries WHERE tenant_id=t AND active ORDER BY name,id LIMIT chunk OFFSET start_row
 ) m;
 RETURN jsonb_build_object('forms',CASE WHEN start_row=0 THEN forms ELSE '{}'::jsonb END,
    'rows',coalesce(data,'[]'),'journal',coalesce(postings,'[]'),'stock',coalesce(stock,'[]'),
    'slots',coalesce(slots,'[]'),'masters',coalesce(masters,'[]'));
END $$;
