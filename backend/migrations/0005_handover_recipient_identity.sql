ALTER TABLE handovers ADD COLUMN to_staff_id uuid;
ALTER TABLE handovers ADD CONSTRAINT handover_recipient_clinic FOREIGN KEY(tenant_id,to_staff_id) REFERENCES app_users(tenant_id,id);
UPDATE handovers h SET to_staff_id=u.id FROM app_users u WHERE h.tenant_id=u.tenant_id AND h.to_staff=u.name AND (SELECT count(*) FROM app_users s WHERE s.tenant_id=h.tenant_id AND s.name=h.to_staff)=1;
CREATE OR REPLACE VIEW admission_documents WITH (security_invoker=true) AS
 SELECT a.id,a.tenant_id,a.discharged_at,a.admitted_at,jsonb_build_object(
 'disposition',a.disposition,'departureNote',a.departure_note,'id',a.id,'animalId',a.animal_id,'animalName',p.name,'species',p.species,'ownerName',o.name,
 'ward',a.ward,'bed',a.bed,'condition',a.condition,'conditionAssessedAt',a.condition_assessed_at,'conditionAssessedBy',a.condition_assessed_by,
 'reason',a.reason,'attending',a.attending,'nurse',a.nurse,'stage',a.stage,'admittedAt',a.admitted_at,'dischargedAt',a.discharged_at,'version',a.version,'alerts',p.alerts,'discharge',a.discharge,
 'tasks',COALESCE((SELECT jsonb_agg(t.document ORDER BY t.due_at,t.id) FROM task_documents t WHERE t.tenant_id=a.tenant_id AND t.admission_id=a.id),'[]'::jsonb),
 'results',COALESCE((SELECT jsonb_agg(r.document ORDER BY r.id) FROM result_documents r WHERE r.tenant_id=a.tenant_id AND r.admission_id=a.id),'[]'::jsonb),
 'handover',(SELECT jsonb_build_object('note',h.note,'fromStaff',h.from_staff,'toStaff',h.to_staff,'toStaffId',h.to_staff_id,'acceptedAt',h.accepted_at,'acceptedBy',h.accepted_by,'version',h.version) FROM handovers h WHERE h.tenant_id=a.tenant_id AND h.admission_id=a.id)
 ) AS document FROM admissions a JOIN animals p ON p.id=a.animal_id AND p.tenant_id=a.tenant_id JOIN owners o ON o.id=p.owner_id AND o.tenant_id=p.tenant_id;
