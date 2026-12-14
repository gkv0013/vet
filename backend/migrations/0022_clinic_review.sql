-- The rule source is a veterinarian's review of the clinic product catalogue.
-- No built-in drug knowledge or inferred dose thresholds.
CREATE INDEX branch_pairs ON branch_actions(tenant_id,branch,subject,(detail->>'other')) WHERE action='excludePair';
CREATE FUNCTION formulary_rows(t uuid,b uuid,who uuid,section text,lo date,hi date,search text,skip_rows bigint,take_rows bigint)
 RETURNS SETOF jsonb LANGUAGE plpgsql STABLE AS $$
DECLARE r text:=desk_guard(t,b,who);
BEGIN
 PERFORM clinic_require(r IN ('admin','vet','inventory','nurse'),'Access denied.','P4003','FORBIDDEN','section');
 IF section='products' THEN
  RETURN QUERY SELECT jsonb_build_object('id',m.id,'version',m.version,'label',m.name,'kind',m.code)
   FROM master_entries m WHERE m.tenant_id=t AND m.active AND m.kind='products'
   AND strpos(lower(m.name||' '||m.code),search)>0 ORDER BY m.name,m.id LIMIT take_rows OFFSET skip_rows;
 ELSE
  RETURN QUERY SELECT jsonb_build_object('id',x.id,'version',1,'label',a.name||' / '||c.name,'kind',a.code||' / '||c.code,
     'note',x.note,'at',x.created,'provider',u.name,'state',CASE WHEN y.id IS NULL THEN 'Active' ELSE 'Retired' END,
     'reference',y.note)
   FROM branch_actions x JOIN master_entries a ON a.tenant_id=t AND a.id=x.subject
   JOIN master_entries c ON c.tenant_id=t AND c.id=(x.detail->>'other')::uuid
   JOIN app_users u ON u.tenant_id=t AND u.id=x.actor
   LEFT JOIN branch_actions y ON y.tenant_id=t AND y.parent=x.id
   WHERE x.tenant_id=t AND x.branch=b AND x.action='excludePair'
    AND strpos(lower(concat_ws(' ',a.name,c.name,a.code,c.code,x.note)),search)>0
   ORDER BY (y.id IS NULL) DESC,x.created DESC,x.id LIMIT take_rows OFFSET skip_rows;
 END IF;
END $$;

CREATE FUNCTION formulary_save(t uuid,b uuid,who uuid,cmd jsonb) RETURNS jsonb LANGUAGE plpgsql AS $$
DECLARE target uuid:=(cmd->>'id')::uuid; second_id uuid; ref uuid; saved uuid; reason text:=btrim(cmd->>'note'); op text:=cmd->>'action';
BEGIN
 PERFORM clinic_require(desk_guard(t,b,who)='vet','Vet review required.','P4003','FORBIDDEN','action');
 PERFORM clinic_lock(t);
 PERFORM clinic_require(length(reason) BETWEEN 2 AND 600,'Record the clinical source.','P4000','INVALID_NOTE','note');
 IF op='excludePair' THEN
   SELECT id INTO second_id FROM master_entries WHERE tenant_id=t AND kind='products' AND active AND id<>target
    AND lower(code)=lower(btrim(cmd->>'reference'));
   PERFORM clinic_require(FOUND AND EXISTS(SELECT FROM master_entries WHERE tenant_id=t AND kind='products' AND id=target
    AND active AND version=(cmd->>'version')::bigint),'Choose two different active products.','P4000','INVALID_PAIR','reference');
   PERFORM clinic_require(NOT EXISTS(SELECT FROM branch_actions x WHERE x.tenant_id=t AND x.branch=b AND x.action='excludePair'
    AND x.subject=least(target,second_id) AND x.detail->>'other'=greatest(target,second_id)::text
    AND NOT EXISTS(SELECT FROM branch_actions y WHERE y.tenant_id=t AND y.parent=x.id)),
    'This pair is already active.','P4009','PAIR_EXISTS','reference');
 ELSE
   ref:=target;
   SELECT subject,(detail->>'other')::uuid INTO target,second_id FROM branch_actions WHERE tenant_id=t AND branch=b AND id=ref AND action='excludePair';
   PERFORM clinic_require(FOUND AND op='retirePair' AND (cmd->>'version')::int=1 AND NOT EXISTS(SELECT FROM branch_actions WHERE tenant_id=t AND parent=ref),
    'Refresh the rule.','P4009','VERSION_CONFLICT','version');
 END IF;
 INSERT INTO branch_actions(tenant_id,branch,topic,subject,actor,action,note,detail,parent)
 VALUES(t,b,'pairs',least(target,second_id),who,op,reason,jsonb_build_object('other',greatest(target,second_id)),ref)
 RETURNING id INTO saved;
 RETURN jsonb_build_object('id',saved,'section','pairs');
END $$;

CREATE FUNCTION require_product_review() RETURNS trigger LANGUAGE plpgsql AS $$
DECLARE rx clinic_entries; product uuid;
BEGIN
 IF NEW.kind='prescription' THEN
  IF NEW.state<>'authorised' OR OLD.state<>'draft' THEN RETURN NEW; END IF;
  rx:=NEW;
 ELSE
  SELECT * INTO STRICT rx FROM clinic_entries WHERE tenant_id=NEW.tenant_id AND id=NEW.ref AND kind='prescription';
 END IF;
 product:=(rx.detail->>'product')::uuid;
 PERFORM clinic_require(NOT EXISTS(
   SELECT FROM clinic_entries p JOIN branch_actions x ON x.tenant_id=rx.tenant_id AND x.branch=rx.branch AND x.action='excludePair'
    AND x.subject=least(product,(p.detail->>'product')::uuid) AND x.detail->>'other'=greatest(product,(p.detail->>'product')::uuid)::text
   WHERE p.tenant_id=rx.tenant_id AND p.patient=rx.patient AND p.id<>rx.id AND p.kind='prescription' AND p.state IN ('authorised','partial')
    AND NOT EXISTS(SELECT FROM branch_actions y WHERE y.tenant_id=x.tenant_id AND y.parent=x.id)),
   'A clinic product rule conflicts with another open prescription. Request veterinary review.','P4009','PRODUCT_REVIEW_REQUIRED','id');
 RETURN NEW;
END $$;
CREATE TRIGGER authorise_product BEFORE UPDATE OF state ON clinic_entries FOR EACH ROW
 WHEN (NEW.kind='prescription') EXECUTE FUNCTION require_product_review();
CREATE TRIGGER issue_product BEFORE INSERT ON clinic_entries FOR EACH ROW
 WHEN (NEW.kind='dispense') EXECUTE FUNCTION require_product_review();
