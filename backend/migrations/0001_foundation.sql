CREATE TABLE tenants (
 id uuid PRIMARY KEY, code text NOT NULL UNIQUE, name text NOT NULL,
 country text NOT NULL, currency text NOT NULL, time_zone text NOT NULL
);
CREATE TABLE app_users (
 id uuid PRIMARY KEY, tenant_id uuid NOT NULL REFERENCES tenants(id),
 name text NOT NULL, email text NOT NULL, role text NOT NULL CHECK(role IN ('admin','vet','nurse','reception','billing','inventory')),
 password_hash text NOT NULL, active boolean NOT NULL DEFAULT true,
 UNIQUE(tenant_id,email), UNIQUE(tenant_id,id)
);
CREATE TABLE sessions (
 token_hash text PRIMARY KEY, user_id uuid NOT NULL REFERENCES app_users(id),
 csrf_token text NOT NULL, created_at timestamptz NOT NULL DEFAULT now(), expires_at timestamptz NOT NULL
);
CREATE INDEX sessions_expiry ON sessions(expires_at);
CREATE TABLE login_attempts (key_hash text NOT NULL, attempted_at timestamptz NOT NULL DEFAULT now());
CREATE INDEX login_attempts_key_time ON login_attempts(key_hash,attempted_at);
CREATE TABLE owners (
 id uuid PRIMARY KEY, tenant_id uuid NOT NULL REFERENCES tenants(id), name text NOT NULL,
 phone text NOT NULL DEFAULT '', email text NOT NULL DEFAULT '', notes text NOT NULL DEFAULT '', version bigint NOT NULL DEFAULT 1,
 UNIQUE(tenant_id,id)
);
CREATE TABLE animals (
 id uuid PRIMARY KEY, tenant_id uuid NOT NULL REFERENCES tenants(id), owner_id uuid NOT NULL,
 name text NOT NULL, species text NOT NULL, breed text NOT NULL DEFAULT '', sex text NOT NULL DEFAULT 'unknown',
 birth_date date, weight_kg numeric(10,3) CHECK(weight_kg > 0), microchip text NOT NULL DEFAULT '',
 alerts jsonb NOT NULL DEFAULT '[]', version bigint NOT NULL DEFAULT 1,
 FOREIGN KEY(tenant_id,owner_id) REFERENCES owners(tenant_id,id), UNIQUE(tenant_id,id)
);
CREATE INDEX animals_tenant_name ON animals(tenant_id,lower(name));
CREATE TABLE admissions (
 id uuid PRIMARY KEY, tenant_id uuid NOT NULL REFERENCES tenants(id), animal_id uuid NOT NULL,
 ward text NOT NULL, bed text NOT NULL DEFAULT '', reason text NOT NULL,
 condition text NOT NULL DEFAULT 'not_assessed' CHECK(condition IN ('not_assessed','stable','monitoring','priority_review')),
 condition_assessed_at timestamptz, condition_assessed_by text,
 attending text NOT NULL DEFAULT '', nurse text NOT NULL DEFAULT '',
 stage text NOT NULL DEFAULT 'admitted' CHECK(stage IN ('admitted','active_care','procedure','recovery','discharge_preparation','discharged')),
 admitted_at timestamptz NOT NULL DEFAULT now(), discharged_at timestamptz, version bigint NOT NULL DEFAULT 1,
 discharge jsonb NOT NULL DEFAULT '{"medicalApproved":false,"instructionsReady":false,"medicinesReady":false,"followUpAssigned":false,"ownerInformed":false}',
 FOREIGN KEY(tenant_id,animal_id) REFERENCES animals(tenant_id,id), UNIQUE(tenant_id,id),
 CHECK((stage='discharged')=(discharged_at IS NOT NULL))
);
CREATE UNIQUE INDEX active_animal_admission ON admissions(tenant_id,animal_id) WHERE discharged_at IS NULL;
CREATE UNIQUE INDEX active_bed_occupancy ON admissions(tenant_id,lower(ward),lower(bed)) WHERE discharged_at IS NULL AND bed<>'';
CREATE INDEX admission_census ON admissions(tenant_id,discharged_at,ward,bed);
CREATE TABLE care_tasks (
 id uuid PRIMARY KEY, tenant_id uuid NOT NULL REFERENCES tenants(id), admission_id uuid NOT NULL,
 name text NOT NULL, kind text NOT NULL CHECK(kind IN ('observation','medication','feeding','procedure','communication','other')),
 due_at timestamptz NOT NULL, status text NOT NULL DEFAULT 'scheduled' CHECK(status IN ('scheduled','completed','held','not_performed','cancelled')),
 actual_at timestamptz, recorded_at timestamptz, performed_by text, note text NOT NULL DEFAULT '', version bigint NOT NULL DEFAULT 1,
 FOREIGN KEY(tenant_id,admission_id) REFERENCES admissions(tenant_id,id), UNIQUE(tenant_id,id),
 CHECK((status='scheduled')=(recorded_at IS NULL)),
 CHECK(status='scheduled' OR actual_at IS NOT NULL)
);
CREATE INDEX care_tasks_due ON care_tasks(tenant_id,due_at) WHERE status='scheduled';
CREATE INDEX care_tasks_admission ON care_tasks(tenant_id,admission_id,due_at);
CREATE TABLE lab_results (
 id uuid PRIMARY KEY, tenant_id uuid NOT NULL REFERENCES tenants(id), admission_id uuid NOT NULL,
 name text NOT NULL, status text NOT NULL DEFAULT 'ordered' CHECK(status IN ('ordered','collected','resulted','reviewed','communicated')),
 summary text NOT NULL DEFAULT '', reviewed_by text, reviewed_at timestamptz, version bigint NOT NULL DEFAULT 1,
 FOREIGN KEY(tenant_id,admission_id) REFERENCES admissions(tenant_id,id), UNIQUE(tenant_id,id)
);
CREATE INDEX lab_results_admission ON lab_results(tenant_id,admission_id);
CREATE TABLE handovers (
 tenant_id uuid NOT NULL REFERENCES tenants(id), admission_id uuid NOT NULL,
 note text NOT NULL, from_staff text NOT NULL, to_staff text NOT NULL,
 accepted_at timestamptz, accepted_by text, version bigint NOT NULL DEFAULT 1,
 PRIMARY KEY(tenant_id,admission_id), FOREIGN KEY(tenant_id,admission_id) REFERENCES admissions(tenant_id,id)
);
CREATE TABLE module_records (
 id uuid PRIMARY KEY, tenant_id uuid NOT NULL REFERENCES tenants(id), module_id text NOT NULL,
 title text NOT NULL, status text NOT NULL, data jsonb NOT NULL,
 version bigint NOT NULL DEFAULT 1, created_at timestamptz NOT NULL DEFAULT now(), updated_at timestamptz NOT NULL DEFAULT now(),
 UNIQUE(tenant_id,id)
);
CREATE INDEX module_records_scope ON module_records(tenant_id,module_id,updated_at DESC);
CREATE TABLE audit_events (
 id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY, tenant_id uuid NOT NULL REFERENCES tenants(id),
 at timestamptz NOT NULL DEFAULT now(), actor text NOT NULL, action text NOT NULL,
 entity_type text NOT NULL, entity_id text NOT NULL, summary text NOT NULL
);
CREATE INDEX audit_scope ON audit_events(tenant_id,id DESC);
CREATE TABLE command_receipts (
 tenant_id uuid NOT NULL REFERENCES tenants(id), key uuid NOT NULL, operation text NOT NULL,
 request_hash text NOT NULL, response jsonb, created_at timestamptz NOT NULL DEFAULT now(),
 PRIMARY KEY(tenant_id,key)
);
CREATE TABLE outbox (
 id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY, tenant_id uuid NOT NULL REFERENCES tenants(id),
 event_type text NOT NULL, payload jsonb NOT NULL, created_at timestamptz NOT NULL DEFAULT now(),
 processed_at timestamptz, attempts integer NOT NULL DEFAULT 0
);
CREATE INDEX outbox_pending ON outbox(tenant_id,id) WHERE processed_at IS NULL;

DO $$ DECLARE tab text; BEGIN
 FOREACH tab IN ARRAY ARRAY['owners','animals','admissions','care_tasks','lab_results','handovers','module_records','audit_events','command_receipts','outbox'] LOOP
  EXECUTE format('ALTER TABLE %I ENABLE ROW LEVEL SECURITY',tab);
  EXECUTE format('ALTER TABLE %I FORCE ROW LEVEL SECURITY',tab);
  EXECUTE format('CREATE POLICY tenant_scope ON %I USING (tenant_id = NULLIF(current_setting(''app.tenant_id'', true),'''')::uuid) WITH CHECK (tenant_id = NULLIF(current_setting(''app.tenant_id'', true),'''')::uuid)',tab);
 END LOOP;
END $$;

CREATE VIEW owner_documents WITH (security_invoker=true) AS
 SELECT id,tenant_id,jsonb_build_object('id',id,'name',name,'phone',phone,'email',email,'notes',notes,'version',version) AS document FROM owners;
CREATE VIEW animal_documents WITH (security_invoker=true) AS
 SELECT a.id,a.tenant_id,jsonb_build_object('id',a.id,'ownerId',a.owner_id,'name',a.name,'species',a.species,'breed',a.breed,'sex',a.sex,'birthDate',a.birth_date,'weightKg',a.weight_kg,'microchip',a.microchip,'alerts',a.alerts,'version',a.version,'ownerName',o.name) AS document FROM animals a JOIN owners o ON o.id=a.owner_id AND o.tenant_id=a.tenant_id;
CREATE VIEW task_documents WITH (security_invoker=true) AS
 SELECT id,tenant_id,admission_id,due_at,jsonb_build_object('id',id,'admissionId',admission_id,'name',name,'kind',kind,'dueAt',due_at,'status',status,'actualAt',actual_at,'recordedAt',recorded_at,'performedBy',performed_by,'note',note,'version',version) AS document FROM care_tasks;
CREATE VIEW result_documents WITH (security_invoker=true) AS
 SELECT id,tenant_id,admission_id,jsonb_build_object('id',id,'admissionId',admission_id,'name',name,'status',status,'summary',summary,'reviewedBy',reviewed_by,'reviewedAt',reviewed_at,'version',version) AS document FROM lab_results;
CREATE VIEW admission_documents WITH (security_invoker=true) AS
 SELECT a.id,a.tenant_id,a.discharged_at,a.admitted_at,jsonb_build_object(
 'id',a.id,'animalId',a.animal_id,'animalName',p.name,'species',p.species,'ownerName',o.name,
 'ward',a.ward,'bed',a.bed,'condition',a.condition,'conditionAssessedAt',a.condition_assessed_at,'conditionAssessedBy',a.condition_assessed_by,
 'reason',a.reason,'attending',a.attending,'nurse',a.nurse,'stage',a.stage,'admittedAt',a.admitted_at,'dischargedAt',a.discharged_at,'version',a.version,'alerts',p.alerts,'discharge',a.discharge,
 'tasks',COALESCE((SELECT jsonb_agg(t.document ORDER BY t.due_at,t.id) FROM task_documents t WHERE t.tenant_id=a.tenant_id AND t.admission_id=a.id),'[]'::jsonb),
 'results',COALESCE((SELECT jsonb_agg(r.document ORDER BY r.id) FROM result_documents r WHERE r.tenant_id=a.tenant_id AND r.admission_id=a.id),'[]'::jsonb),
 'handover',(SELECT jsonb_build_object('note',h.note,'fromStaff',h.from_staff,'toStaff',h.to_staff,'acceptedAt',h.accepted_at,'acceptedBy',h.accepted_by,'version',h.version) FROM handovers h WHERE h.tenant_id=a.tenant_id AND h.admission_id=a.id)
 ) AS document FROM admissions a JOIN animals p ON p.id=a.animal_id AND p.tenant_id=a.tenant_id JOIN owners o ON o.id=p.owner_id AND o.tenant_id=p.tenant_id;
CREATE VIEW module_documents WITH (security_invoker=true) AS
 SELECT id,tenant_id,module_id,updated_at,jsonb_build_object('id',id,'moduleId',module_id,'title',title,'status',status,'data',data,'version',version,'createdAt',created_at,'updatedAt',updated_at) AS document FROM module_records;

