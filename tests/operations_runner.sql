\set ON_ERROR_STOP on
BEGIN;
CREATE ROLE vet_work_test NOLOGIN NOSUPERUSER NOBYPASSRLS;
ALTER DEFAULT PRIVILEGES IN SCHEMA public GRANT USAGE,SELECT ON SEQUENCES TO vet_work_test;
ALTER DEFAULT PRIVILEGES IN SCHEMA public GRANT SELECT, INSERT, UPDATE, DELETE ON TABLES TO vet_work_test;
\ir ../backend/migrations/0001_foundation.sql
\ir ../backend/migrations/0002_append_only_audit.sql
\ir ../backend/migrations/0003_departure_dispositions.sql
\ir ../backend/migrations/0004_clinical_history.sql
\ir ../backend/migrations/0005_handover_recipient_identity.sql
\ir ../backend/migrations/0006_front_desk.sql
INSERT INTO tenants VALUES('11111111-1111-4111-8111-111111111111','one','Clinic 1','IN','INR','Asia/Kolkata');
\ir ../backend/migrations/0007_clinic_masters.sql
INSERT INTO tenants VALUES('22222222-2222-4222-8222-222222222222','two','Clinic 2','AE','AED','Asia/Dubai');
\ir ../backend/migrations/0008_operations.sql
\ir ../backend/migrations/0009_scheduling.sql
\ir ../backend/migrations/0010_finance.sql
\ir ../backend/migrations/0011_workflows.sql
\ir ../backend/migrations/0012_connected_visits.sql
\ir ../backend/migrations/0013_contract_rules.sql
\ir ../backend/migrations/0014_clinical_safeguards.sql
\ir ../backend/migrations/0015_work_pages.sql
\ir ../backend/migrations/0016_followup_pages.sql
\ir ../backend/migrations/0017_hospital.sql
\ir ../backend/migrations/0018_operations_control.sql
\ir ../backend/migrations/0019_accounting.sql
\ir ../backend/migrations/0020_bank_offsets.sql
\ir ../backend/migrations/0021_branch_services.sql
\ir ../backend/migrations/0022_clinic_review.sql
\ir ../backend/migrations/0023_rooms.sql
\ir ../backend/migrations/0024_test_channels.sql
\ir ../backend/migrations/0025_register_transactions.sql
\ir ../backend/migrations/0026_charge_capture.sql
\ir ../backend/migrations/0027_procurement_accounts.sql
\ir ../backend/migrations/0028_practice_relations.sql
\ir ../backend/migrations/0029_operation_workspace.sql
\ir ../backend/migrations/0030_checkout.sql
\ir ../backend/migrations/0031_finance.sql
\ir ../backend/migrations/0032_clinical.sql
\ir ../backend/migrations/0033_office.sql
\ir ../backend/migrations/0034_provider_adapters.sql
\ir ../backend/migrations/0035_branch_care.sql
\ir ../backend/migrations/0036_purchase_orders.sql
\ir ../backend/migrations/0037_settlements.sql
\ir ../backend/migrations/0038_self_booking.sql
\ir ../backend/migrations/0039_devices.sql
\ir ../backend/migrations/0040_journey_routes.sql
\ir ../backend/migrations/0041_hosted_checkout.sql
SET ROLE vet_work_test;
SAVEPOINT clinical;
\ir clinical_integrity.sql
ROLLBACK TO clinical;
\ir operations.sql
\ir hospital.sql
\ir desk.sql
\ir accounting.sql
SAVEPOINT register_cases;
\ir registers.sql
ROLLBACK TO register_cases;
SAVEPOINT expanded;
\ir expanded.sql
\ir workspace.sql
\ir operation_volume.sql
ROLLBACK TO expanded;
SAVEPOINT separate_case;
\ir clinical_v2.sql
ROLLBACK TO separate_case;
RELEASE SAVEPOINT separate_case;
SAVEPOINT separate_case;
\ir finance_v2.sql
ROLLBACK TO separate_case;
RELEASE SAVEPOINT separate_case;
SAVEPOINT separate_case;
\ir checkout_v2.sql
ROLLBACK TO separate_case;
RELEASE SAVEPOINT separate_case;
SAVEPOINT separate_case;
\ir office.sql
ROLLBACK TO separate_case;
RELEASE SAVEPOINT separate_case;
SAVEPOINT provider_adapters;
\ir providers.sql
ROLLBACK TO provider_adapters;
RELEASE SAVEPOINT provider_adapters;
-- Extended fixtures
SAVEPOINT journey_case;
\ir branch_care.sql
ROLLBACK TO journey_case;
RELEASE SAVEPOINT journey_case;
SAVEPOINT journey_case;
\ir self_booking.sql
ROLLBACK TO journey_case;
RELEASE SAVEPOINT journey_case;
SAVEPOINT journey_case;
\ir devices.sql
ROLLBACK TO journey_case;
RELEASE SAVEPOINT journey_case;
SAVEPOINT journey_case;
\ir settlements.sql
ROLLBACK TO journey_case;
RELEASE SAVEPOINT journey_case;
SAVEPOINT journey_case;
\ir purchase_orders.sql
ROLLBACK TO journey_case;
RELEASE SAVEPOINT journey_case;
-- End extended fixtures
\ir services.sql

ROLLBACK;
