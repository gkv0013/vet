ALTER TABLE admissions ADD COLUMN disposition text CHECK(disposition IN ('routine','transfer','against_advice','deceased'));
ALTER TABLE admissions ADD COLUMN departure_note text;
UPDATE admissions SET disposition='routine',departure_note='Departure recorded before disposition tracking' WHERE discharged_at IS NOT NULL;
CREATE OR REPLACE VIEW admission_documents WITH (security_invoker=true) AS
 SELECT a.id,a.tenant_id,a.discharged_at,a.admitted_at,jsonb_build_object(
 'disposition',a.disposition,'departureNote',a.departure_note,'id',a.id,'animalId',a.animal_id,'animalName',p.name,'species',p.species,'ownerName',o.name,
 'ward',a.ward,'bed',a.bed,'condition',a.condition,'conditionAssessedAt',a.condition_assessed_at,'conditionAssessedBy',a.condition_assessed_by,
 'reason',a.reason,'attending',a.attending,'nurse',a.nurse,'stage',a.stage,'admittedAt',a.admitted_at,'dischargedAt',a.discharged_at,'version',a.version,'alerts',p.alerts,'discharge',a.discharge,
 'tasks',COALESCE((SELECT jsonb_agg(t.document ORDER BY t.due_at,t.id) FROM task_documents t WHERE t.tenant_id=a.tenant_id AND t.admission_id=a.id),'[]'::jsonb),
 'results',COALESCE((SELECT jsonb_agg(r.document ORDER BY r.id) FROM result_documents r WHERE r.tenant_id=a.tenant_id AND r.admission_id=a.id),'[]'::jsonb),
 'handover',(SELECT jsonb_build_object('note',h.note,'fromStaff',h.from_staff,'toStaff',h.to_staff,'acceptedAt',h.accepted_at,'acceptedBy',h.accepted_by,'version',h.version) FROM handovers h WHERE h.tenant_id=a.tenant_id AND h.admission_id=a.id)
 ) AS document FROM admissions a JOIN animals p ON p.id=a.animal_id AND p.tenant_id=a.tenant_id JOIN owners o ON o.id=p.owner_id AND o.tenant_id=p.tenant_id;
