-- A mistaken posting and its exact reversal can be cleared as a pair when
-- neither reached the bank. Keep the correction distinct from statement data.
CREATE FUNCTION accounting_offset(t uuid,b uuid,who uuid,cmd jsonb) RETURNS jsonb LANGUAGE plpgsql AS $$
DECLARE
 undo boolean:=cmd->>'action'='undoOffset'; rev clinic_entries; original clinic_entries;
 c text:=clinic_currency(t,b); zone text:=desk_zone(t,b); cutoff date;
 operation uuid:=gen_random_uuid(); note text:=btrim(cmd->>'note');
BEGIN
 PERFORM clinic_require(desk_guard(t,b,who)='admin','Access denied.','P4003','FORBIDDEN','action');
 PERFORM clinic_lock(t);
 PERFORM set_config('app.actor_id',who::text,true);
 PERFORM clinic_require(cmd->>'currency'=c,'Reload the branch currency.','P4009','CURRENCY_MISMATCH','currency');
 PERFORM clinic_require(cmd->>'action' IN ('offset','undoOffset') AND length(note) BETWEEN 2 AND 300,
   'Enter a reason for this correction.','P4000','INVALID_NOTE','note');
 cutoff:=bank_cutoff(t,b);
 SELECT * INTO rev FROM clinic_entries WHERE tenant_id=t AND branch=b AND currency=c AND id=(cmd->>'id')::uuid
   AND kind='reversal' AND state=CASE WHEN undo THEN 'offset' ELSE 'posted' END FOR UPDATE;
 PERFORM clinic_require(FOUND AND rev.version=(cmd->>'version')::bigint,
   'Refresh this reversal.','P4009','VERSION_CONFLICT','version');
 SELECT * INTO original FROM clinic_entries WHERE tenant_id=t AND branch=b AND currency=c
   AND id=rev.ref AND kind IN ('adjustment','supplier_payment') AND state='reversed';
 PERFORM clinic_require(FOUND AND (SELECT count(*)=2 AND sum(movement)=0 AND min((posted AT TIME ZONE zone)::date)>cutoff
   FROM bank_book WHERE tenant_id=t AND branch=b AND currency=c AND source_id IN (original.id,rev.id)),
   'Select an exact bank reversal pair in an open period.','P4009','BANK_LINE_LOCKED','id');
 IF undo THEN
   PERFORM clinic_require((SELECT count(*)=2 FROM bank_matches WHERE tenant_id=t AND branch=b
     AND line=rev.id AND source_id IN (original.id,rev.id)),
     'This correction is no longer active.','P4009','BANK_LINE_LOCKED','id');
   DELETE FROM bank_matches WHERE tenant_id=t AND branch=b AND line=rev.id;
 ELSE
   PERFORM clinic_require(NOT EXISTS(SELECT FROM bank_matches WHERE tenant_id=t AND branch=b AND source_id IN (original.id,rev.id)),
     'A posting has already been reconciled.','P4009','BANK_LINE_LOCKED','id');
   INSERT INTO bank_matches(tenant_id,branch,line,source_id) VALUES(t,b,rev.id,original.id),(t,b,rev.id,rev.id);
 END IF;
 -- Use the reversal date for cutoff checks so a later correction cannot
 -- reconcile an earlier closing balance. Only statement rows affect bank totals.
 UPDATE clinic_entries SET state=CASE WHEN undo THEN 'posted' ELSE 'offset' END,
   starts=CASE WHEN NOT undo THEN rev.created END WHERE tenant_id=t AND id=rev.id;
 INSERT INTO desk_records(id,tenant_id,branch,kind,source_id,actor,business_day,amount,detail)
 VALUES(operation,t,b,CASE WHEN undo THEN 'unmatch' ELSE 'match' END,rev.id,who,(now() AT TIME ZONE zone)::date,0,
   jsonb_build_object('note',note,'sources',jsonb_build_array(original.id,rev.id),'references','Internal reversal · '||original.label));
 RETURN jsonb_build_object('id',operation,'state',cmd->>'action');
END $$;
