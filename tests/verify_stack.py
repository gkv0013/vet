"""Extra verification for the disposable CI Compose project. No host DB port required."""
import os
import secrets
import sys
import tempfile
import hashlib
import re
import subprocess
import time
import urllib.request
import uuid
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]


def compose(*args, data=None):
    return subprocess.run(["docker", "compose", *args], input=data, stdout=subprocess.PIPE,
                          check=True, timeout=120, cwd=ROOT).stdout


def database(command, *args, data=None):
    return compose("exec", "-T", "database", "sh", "-ec", command, "qa", *args, data=data)


def verify_rls(tenant, other, ours, theirs):
    tenant, other, ours, theirs = map(uuid.UUID, (tenant, other, ours, theirs))
    sql = f"""
BEGIN;
DO $$ BEGIN
 ASSERT NOT EXISTS (SELECT FROM pg_roles WHERE rolname=current_user AND (rolsuper OR rolbypassrls));
 ASSERT (SELECT count(*) FROM pg_class WHERE relnamespace='public'::regnamespace AND relrowsecurity
 AND relforcerowsecurity AND relname IN ('owners','animals','admissions','care_tasks','lab_results',
 'handovers','module_records','audit_events','command_receipts','outbox','master_entries','clinic_entries',
 'clinic_journal','clinic_history','clinical_revisions','ward_observations','booking_access','desk_records','exchange_jobs','bank_matches','branch_actions','household_grants','room_invites','register_events','operation_events'))=25;
 ASSERT NOT EXISTS (SELECT FROM operation_events);
 ASSERT NOT EXISTS (SELECT FROM owners);
 PERFORM set_config('app.tenant_id','{tenant}',true);
 ASSERT (SELECT array_agg(id) FROM owners WHERE id IN ('{ours}','{theirs}'))=ARRAY['{ours}'::uuid];
 ASSERT (SELECT array_agg(id) FROM owner_documents WHERE id IN ('{ours}','{theirs}'))=ARRAY['{ours}'::uuid];
 BEGIN
   INSERT INTO owners(id,tenant_id,name) VALUES(gen_random_uuid(),'{other}','Rejected');
   RAISE EXCEPTION 'Cross-tenant insert accepted';
 EXCEPTION WHEN insufficient_privilege THEN NULL; END;
END $$;
ROLLBACK;
"""
    database('PGPASSWORD="$VET_DB_PASSWORD" psql -X -v ON_ERROR_STOP=1 -h 127.0.0.1 -U vet_runtime "$POSTGRES_DB"',
             data=sql.encode())


def wait_ready(operation):
    deadline = time.monotonic() + 50
    last = "no response"
    while time.monotonic() < deadline:
        try:
            with urllib.request.urlopen("http://127.0.0.1:8080/api/ready", timeout=2) as result:
                if result.status == 200:
                    return
                last = str(result.status)
        except OSError as err:
            last = str(err)
        time.sleep(1)
    services = compose("ps", "--format", "{{.Service}} {{.State}} {{.Health}}").decode()
    raise RuntimeError(f"Readiness failed after {operation} ({last}). Services: {services}")


def replace_api():
    # Reserve the original IP until a new API replica has joined the network.
    # The CI job removes both replicas with the rest of its disposable stack.
    original, = compose("ps", "-q", "api").decode().split()
    web = compose("ps", "-q", "web")
    compose("up", "-d", "--no-deps", "--no-recreate", "--scale", "api=2", "api")
    replicas = set(compose("ps", "-q", "api").decode().split())
    if len(replicas) != 2 or original not in replicas:
        raise RuntimeError("Failed to create a replacement API replica")
    subprocess.run(["docker", "stop", "--time", "2", original], check=True,
                   stdout=subprocess.PIPE, timeout=30, cwd=ROOT)
    wait_ready("API address change")
    if web != compose("ps", "-q", "web"):
        raise RuntimeError("Web container changed during API replacement")
    print("API replacement verified through the original proxy", flush=True)


def encrypted_drill():
    with tempfile.TemporaryDirectory() as temp:
        work = Path(temp)
        key = work / "key"
        key.write_bytes(secrets.token_hex(32).encode())
        key.chmod(0o600)
        env = dict(os.environ, RESTIC_REPOSITORY=str(work / "repository"), RESTIC_PASSWORD_FILE=str(key))
        archive = work / "sample.dump"
        archive.write_bytes(database('pg_dump --exclude-table-data=public.room_invites -Fc --no-password -U "$POSTGRES_USER" "$POSTGRES_DB"'))
        archive.with_suffix(".dump.sha256").write_text(hashlib.sha256(archive.read_bytes()).hexdigest())
        subprocess.run(["restic", "init"], check=True, env=env)
        subprocess.run([sys.executable, str(ROOT / "scripts/archive.py"), str(archive)], check=True, env=env)


def drill():
    if os.environ.get("GITHUB_ACTIONS") != "true":
        raise RuntimeError("Restart and restore checks are restricted to the disposable CI stack.")
    encrypted_drill()
    destination = "verify_" + uuid.uuid4().hex
    database('createdb -U "$POSTGRES_USER" "$1"', destination)
    try:
        runner = (ROOT / "tests/operations_runner.sql").read_text()
        sql = re.sub(r"(?m)^\\ir (.+)$", lambda m: (ROOT / "tests" / m[1]).read_text(), runner)
        database('psql -X -v ON_ERROR_STOP=1 -U "$POSTGRES_USER" "$1"', destination, data=sql.encode())
        start = time.monotonic()
        database('''d=$(mktemp -d)
export BACKUP_DIR="$d" PGUSER="$POSTGRES_USER" PGDATABASE="$POSTGRES_DB"
sh -s -- --once
pg_restore -U "$POSTGRES_USER" -1 -e -d "$1" "$d"/*.dump''', destination,
                 data=(ROOT / "infra/backup.sh").read_bytes())
        check = b"SELECT (SELECT count(*) FROM audit_events),(SELECT count(*) FROM ward_observations),(SELECT count(*) FROM desk_records),(SELECT count(*) FROM clinic_journal),(SELECT count(*) FROM bank_matches),(SELECT count(*) FROM branch_actions),(SELECT count(*) FROM household_grants),(SELECT count(*) FROM exchange_jobs),(SELECT count(*) FROM clinical_revisions),(SELECT count(*) FROM owners),(SELECT count(*) FROM module_records),(SELECT count(*) FROM pg_policies WHERE schemaname='public');"
        counts = 'psql -X -At -v ON_ERROR_STOP=1 -U "$POSTGRES_USER" "${1:-$POSTGRES_DB}"'
        original = database(counts, data=check)
        assert original and original == database(counts, destination, data=check), "Restore mismatch"
        assert database(counts, destination, data=b"SELECT count(*) FROM room_invites;").strip() == b"0", "Restored expired video signalling data"
        print(f"Fresh database restore verified in {time.monotonic()-start:.2f}s", flush=True)
        compose("restart", "worker", "api")
        wait_ready("worker and API restart")
        replace_api()
        assert original == database(counts, data=check), "Restart changed saved records"
        print("API restart and record counts verified")
    finally:
        database('dropdb -U "$POSTGRES_USER" "$1"', destination)


if __name__ == "__main__":
    drill()
