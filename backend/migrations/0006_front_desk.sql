-- Existing table policies cover the portrait. It is never included in list queries.
ALTER TABLE animals ADD COLUMN portrait text;
CREATE INDEX animals_household ON animals (tenant_id, owner_id);
CREATE INDEX patient_stays ON admissions (tenant_id, animal_id, admitted_at DESC);
CREATE INDEX patient_documents ON module_records (tenant_id, (data->>'patient_id'), updated_at DESC)
  WHERE data ? 'patient_id';
CREATE INDEX clinic_owners ON owners (tenant_id, lower(name), id);
