#!/usr/bin/env python3
"""Direct PostgreSQL security checks against an isolated demonstration database.

Set DATABASE_URL (non-superuser), MIGRATION_DATABASE_URL, and optionally VET_PSQL.
For local execution a private VET_TEST_ENV JSON file may supply the variables.
Never point this test suite at live clinical data.
"""
import json
import os
from pathlib import Path
import shutil
import subprocess
import unittest
from urllib.parse import unquote, urlparse
import uuid


def load_environment():
    env = os.environ.copy()
    path = env.get('VET_TEST_ENV')
    if path:
        env.update({k: str(v) for k, v in json.loads(Path(path).read_text()).items()})
    return env


ENV = load_environment()
PSQL = ENV.get('VET_PSQL') or shutil.which('psql')


def sql(statement, privileged=False, expected_success=True):
    """Pass SQL on stdin and credentials through environment, never command arguments."""
    parsed = urlparse(ENV['MIGRATION_DATABASE_URL' if privileged else 'DATABASE_URL'])
    env = ENV.copy()
    env.update(PGHOST=parsed.hostname or '127.0.0.1', PGPORT=str(parsed.port or 5432),
               PGUSER=unquote(parsed.username or ''), PGPASSWORD=unquote(parsed.password or ''),
               PGDATABASE=parsed.path.lstrip('/'), PGCONNECT_TIMEOUT='5')
    process = subprocess.run([PSQL, '-X', '-A', '-t', '-q', '-v', 'ON_ERROR_STOP=1'],
                             input=statement, text=True, capture_output=True, env=env)
    if expected_success and process.returncode:
        raise AssertionError('Database check failed: ' + process.stderr.strip())
    if not expected_success and not process.returncode:
        raise AssertionError('The database unexpectedly allowed a prohibited operation.')
    return process.stdout.strip(), process.stderr.strip()


@unittest.skipUnless(PSQL and ENV.get('DATABASE_URL') and ENV.get('MIGRATION_DATABASE_URL'),
                     'Set runtime/migration database URLs and install psql for direct database tests.')
class DatabaseIsolationTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.first = sql("SELECT id FROM tenants WHERE code='demo'", True)[0]
        cls.second = sql("SELECT id FROM tenants WHERE code='demo2'", True)[0]
        if not cls.first or not cls.second:
            raise AssertionError('Two isolated demo tenants must be seeded before testing.')
        cls.foreign_owner = sql(f"SELECT id FROM owners WHERE tenant_id='{cls.second}' LIMIT 1", True)[0]

    def test_01_runtime_role_cannot_bypass_row_policies(self):
        value, _ = sql('SELECT rolsuper OR rolbypassrls FROM pg_roles WHERE rolname=current_user')
        self.assertEqual(value, 'f')

    def test_02_all_clinical_tables_force_rls(self):
        value, _ = sql("""SELECT count(*) FROM pg_class WHERE relname IN
          ('owners','animals','admissions','care_tasks','lab_results','handovers',
         'module_records','register_events','master_entries','audit_events','command_receipts','outbox','bank_matches','branch_actions','household_grants','room_invites')
          AND relrowsecurity AND relforcerowsecurity""")
        self.assertEqual(value, '16')

    def test_03_no_tenant_context_returns_no_clinical_records(self):
        value, _ = sql('SELECT (SELECT count(*) FROM owners),(SELECT count(*) FROM admissions),(SELECT count(*) FROM audit_events)')
        self.assertEqual(value, '0|0|0')

    def test_04_tenant_context_cannot_read_other_tenant(self):
        value, _ = sql(f"BEGIN; SET LOCAL app.tenant_id='{self.first}'; SELECT count(*) FROM owners WHERE tenant_id='{self.second}'; ROLLBACK;")
        self.assertEqual(value, '0')

    def test_05_transaction_local_context_is_cleared(self):
        value, _ = sql(f"BEGIN; SET LOCAL app.tenant_id='{self.first}'; SELECT count(*)>0 FROM owners; COMMIT; SELECT count(*) FROM owners;")
        self.assertEqual(value.splitlines(), ['t', '0'])

    def test_06_views_preserve_caller_row_policies(self):
        value, _ = sql(f"BEGIN; SET LOCAL app.tenant_id='{self.first}'; SELECT count(*) FROM admission_documents WHERE tenant_id='{self.second}'; ROLLBACK;")
        self.assertEqual(value, '0')

    def test_07_forged_tenant_insert_rejected(self):
        _, error = sql(f"BEGIN; SET LOCAL app.tenant_id='{self.first}'; INSERT INTO owners(id,tenant_id,name) VALUES('{uuid.uuid4()}','{self.second}','Forbidden test owner'); ROLLBACK;", expected_success=False)
        self.assertIn('row-level security', error.lower())

    def test_08_cross_tenant_relationship_rejected(self):
        _, error = sql(f"BEGIN; SET LOCAL app.tenant_id='{self.first}'; INSERT INTO animals(id,tenant_id,owner_id,name,species) VALUES('{uuid.uuid4()}','{self.first}','{self.foreign_owner}','Forbidden linked animal','Dog'); ROLLBACK;", expected_success=False)
        self.assertIn('foreign key', error.lower())

    def test_09_audit_update_rejected(self):
        _, error = sql(f"BEGIN; SET LOCAL app.tenant_id='{self.first}'; UPDATE audit_events SET summary='Tampered' WHERE tenant_id='{self.first}'; ROLLBACK;", expected_success=False)
        self.assertTrue(any(word in error.lower() for word in ['append', 'immutable', 'permission']), error)

    def test_10_audit_delete_rejected(self):
        _, error = sql(f"BEGIN; SET LOCAL app.tenant_id='{self.first}'; DELETE FROM audit_events WHERE tenant_id='{self.first}'; ROLLBACK;", expected_success=False)
        self.assertTrue(any(word in error.lower() for word in ['append', 'immutable', 'permission']), error)

    def test_11_recorded_care_outcome_update_rejected(self):
        _, error = sql(f"BEGIN; SET LOCAL app.tenant_id='{self.first}'; UPDATE care_tasks SET note='Changed actual fact' WHERE tenant_id='{self.first}' AND status='completed'; ROLLBACK;", expected_success=False)
        self.assertIn('immutable', error.lower())

    def test_12_prior_diagnostic_history_cannot_be_replaced(self):
        _, error = sql(f"BEGIN; SET LOCAL app.tenant_id='{self.first}'; UPDATE lab_results SET history='[]'::jsonb WHERE tenant_id='{self.first}'; ROLLBACK;", expected_success=False)
        self.assertIn('append', error.lower())


if __name__ == '__main__':
    unittest.main(verbosity=2)
