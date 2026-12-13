-- Clinic reference data is separate from chart and transaction records.
CREATE TABLE master_entries (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    tenant_id uuid NOT NULL REFERENCES tenants(id),
    kind text NOT NULL CHECK (kind IN ('departments', 'specialties', 'locations', 'designations', 'species', 'breeds', 'wards', 'kennels', 'complaints', 'diagnoses', 'vitals', 'procedures', 'vaccines', 'services', 'tests', 'specimens', 'laboratories', 'products', 'medicines', 'units', 'suppliers', 'manufacturers', 'tariffs', 'taxes', 'discounts', 'payers')),
    code text NOT NULL CHECK (code ~ '^[A-Z0-9][A-Z0-9_.-]{0,31}$'),
    name text NOT NULL CHECK (name = btrim(name) AND length(name) BETWEEN 1 AND 80),
    parent_id uuid,
    amount numeric(12,2),
    notes text NOT NULL DEFAULT '' CHECK (length(notes) <= 500),
    active boolean NOT NULL DEFAULT true,
    version bigint NOT NULL DEFAULT 1,
    updated_at timestamptz NOT NULL DEFAULT now(),
    UNIQUE (tenant_id, id),
    UNIQUE (tenant_id, kind, code),
    FOREIGN KEY (tenant_id, parent_id) REFERENCES master_entries(tenant_id, id),
    CHECK ((parent_id IS NOT NULL) = (kind IN ('specialties','breeds','kennels','tariffs'))),
    CHECK (CASE WHEN kind IN ('taxes','discounts') THEN amount IS NOT NULL AND amount BETWEEN 0 AND 100
                WHEN kind='tariffs' THEN amount IS NOT NULL AND amount >= 0
                ELSE amount IS NULL END)
);
CREATE UNIQUE INDEX master_name ON master_entries(tenant_id, kind, lower(name), parent_id) NULLS NOT DISTINCT;
CREATE INDEX master_children ON master_entries(tenant_id, parent_id) WHERE active AND parent_id IS NOT NULL;
ALTER TABLE master_entries ENABLE ROW LEVEL SECURITY;
ALTER TABLE master_entries FORCE ROW LEVEL SECURITY;
CREATE POLICY tenant_scope ON master_entries
  USING (tenant_id = NULLIF(current_setting('app.tenant_id', true),'')::uuid)
  WITH CHECK (tenant_id = NULLIF(current_setting('app.tenant_id', true),'')::uuid);

CREATE VIEW master_documents WITH (security_invoker = true) AS
SELECT m.tenant_id, m.kind, m.id, m.active, m.name,
       jsonb_build_object('id', m.id, 'code', m.code, 'name', m.name,
           'parentId', m.parent_id, 'parentName', p.name, 'amount', m.amount,
           'notes', m.notes, 'active', m.active, 'version', m.version,
           'updatedAt', m.updated_at) AS document
FROM master_entries m
LEFT JOIN master_entries p ON p.tenant_id=m.tenant_id AND p.id=m.parent_id;

-- Provision the previous registration choices exactly once per clinic.
CREATE FUNCTION initialize_clinic_lists(clinic uuid) RETURNS void LANGUAGE plpgsql AS $$
DECLARE previous_tenant text := current_setting('app.tenant_id', true);
BEGIN
    PERFORM set_config('app.tenant_id',clinic::text,true);
    INSERT INTO master_entries(tenant_id,kind,code,name)
    SELECT clinic,'species',upper(s),s FROM unnest(ARRAY[
      'Dog','Cat','Horse','Camel','Bird','Rabbit','Cattle','Sheep','Goat','Reptile','Other'
    ]) AS animals(s);
    INSERT INTO master_entries(tenant_id,kind,code,name) VALUES
      (clinic,'wards','GENERAL','General ward'),
      (clinic,'services','CONSULT','Consultation');
    PERFORM set_config('app.tenant_id',coalesce(previous_tenant,''),true);
END;
$$;
REVOKE EXECUTE ON FUNCTION initialize_clinic_lists(uuid) FROM PUBLIC;
SELECT initialize_clinic_lists(id) FROM tenants;
CREATE FUNCTION setup_clinic_lists() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
    PERFORM initialize_clinic_lists(NEW.id);
    RETURN NEW;
END;
$$;
CREATE TRIGGER setup_clinic_lists AFTER INSERT ON tenants
FOR EACH ROW EXECUTE FUNCTION setup_clinic_lists();
