#!/usr/bin/env python3
"""Create a private real pg_dump, restore to a unique isolated DB, and verify it.

Run only inside the supervisor's disposable demonstration PostgreSQL instance.
The source database is read-only in this test. Only the uniquely generated
restore-test database is dropped. Private dumps remain outside the project.
"""
from __future__ import annotations

import argparse
import datetime as dt
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import stat
import subprocess
import time
import urllib.parse
import uuid

from api_integration import ROOT, SECRET_VALUES, UTC, iso, load_settings, redact


TABLES = ("tenants", "app_users", "owners", "animals", "admissions", "care_tasks", "lab_results",
          "handovers", "module_records", "audit_events", "command_receipts", "outbox")
RLS_TABLES = TABLES[2:]
SETTINGS: dict[str, str] = {}
DEADLINE = 0.0


def remaining(maximum: float = 15.0) -> float:
    budget = DEADLINE - time.monotonic()
    if budget <= 0:
        raise RuntimeError("Backup/restore suite exceeded its bounded execution budget.")
    return min(maximum, budget)


def pg_env(*, database: str | None = None, runtime: bool = False) -> dict[str, str]:
    parsed = urllib.parse.urlparse(SETTINGS["DATABASE_URL" if runtime else "MIGRATION_DATABASE_URL"])
    password = urllib.parse.unquote(parsed.password or "")
    SECRET_VALUES.add(password)
    env = SETTINGS.copy()
    env.update(PGHOST=parsed.hostname or "127.0.0.1", PGPORT=str(parsed.port or 5432),
               PGUSER=urllib.parse.unquote(parsed.username or ""), PGPASSWORD=password,
               PGDATABASE=database or parsed.path.lstrip("/"), PGCONNECT_TIMEOUT="3",
               PGOPTIONS="-c statement_timeout=15000 -c lock_timeout=3000")
    return env


def binary(name: str) -> str:
    if name == "psql" and SETTINGS.get("VET_PSQL"):
        return SETTINGS["VET_PSQL"]
    directory = SETTINGS.get("VET_PG_BIN")
    candidate = str(Path(directory) / name) if directory else shutil.which(name)
    if not candidate or not Path(candidate).is_file():
        raise RuntimeError("PostgreSQL executable unavailable: " + name)
    return candidate


def execute(name: str, arguments: list[str], *, database=None, runtime=False,
            statement=None, expect_success=True, timeout=15.0, cleanup=False) -> subprocess.CompletedProcess:
    result = subprocess.run([binary(name), *arguments], input=statement, text=True, capture_output=True,
                            env=pg_env(database=database, runtime=runtime), timeout=6 if cleanup else remaining(timeout))
    if expect_success and result.returncode:
        raise AssertionError(name + " failed: " + redact(result.stderr.strip()))
    if not expect_success and not result.returncode:
        raise AssertionError("Restored database unexpectedly allowed an immutable-history mutation.")
    return result


def sql(statement: str, *, database=None, runtime=False, expect_success=True) -> str:
    result = execute("psql", ["-X", "-A", "-t", "-q", "-w", "-v", "ON_ERROR_STOP=1"], database=database,
                     runtime=runtime, statement=statement, expect_success=expect_success)
    return result.stdout.strip() if expect_success else result.stderr.strip()


def snapshot(database=None) -> dict:
    counts = ",".join("'" + table + "',(SELECT count(*) FROM " + table + ")" for table in TABLES)
    names = ",".join("'" + table + "'" for table in RLS_TABLES)
    statement = """SELECT jsonb_build_object(
      'counts',jsonb_build_object(COUNTS),
      'tenants',(SELECT jsonb_agg(jsonb_build_object('id',id,'code',code,'country',country,'currency',currency,'timeZone',time_zone) ORDER BY id) FROM tenants),
      'rls',(SELECT jsonb_agg(jsonb_build_object('table',c.relname,'enabled',c.relrowsecurity,'forced',c.relforcerowsecurity) ORDER BY c.relname)
        FROM pg_class c JOIN pg_namespace n ON n.oid=c.relnamespace WHERE n.nspname='public' AND c.relname IN (NAMES)),
      'policies',(SELECT jsonb_agg(jsonb_build_object('table',tablename,'policy',policyname,'roles',roles,'using',qual,'check',with_check) ORDER BY tablename,policyname)
        FROM pg_policies WHERE schemaname='public' AND tablename IN (NAMES)),
      'triggers',(SELECT jsonb_agg(jsonb_build_object('table',c.relname,'name',t.tgname,'enabled',t.tgenabled,'definition',pg_get_triggerdef(t.oid,true),'function',pg_get_functiondef(t.tgfoid)) ORDER BY c.relname,t.tgname)
        FROM pg_trigger t JOIN pg_class c ON c.oid=t.tgrelid JOIN pg_namespace n ON n.oid=c.relnamespace WHERE n.nspname='public' AND NOT t.tgisinternal),
      'views',(SELECT jsonb_agg(jsonb_build_object('name',relname,'options',reloptions) ORDER BY relname)
        FROM pg_class c JOIN pg_namespace n ON n.oid=c.relnamespace WHERE n.nspname='public' AND c.relkind='v')
    );""".replace("COUNTS", counts).replace("NAMES", names)
    return json.loads(sql(statement, database=database))


def main() -> int:
    global SETTINGS, DEADLINE
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--summary", default=str(ROOT / "test-results" / "backup-restore-summary.json"))
    args = parser.parse_args()
    SETTINGS = load_settings()
    if not SETTINGS.get("DATABASE_URL") or not SETTINGS.get("MIGRATION_DATABASE_URL"):
        raise RuntimeError("Runtime and migration database URLs are required.")
    started = time.monotonic()
    DEADLINE = started + 54
    suffix = uuid.uuid4().hex[:20]
    database = "vet_restore_test_" + suffix
    source = urllib.parse.urlparse(SETTINGS["MIGRATION_DATABASE_URL"]).path.lstrip("/")
    if not re.fullmatch(r"vet_restore_test_[a-f0-9]{20}", database) or database == source:
        raise RuntimeError("Generated restore database failed the isolation guard.")
    directory = ROOT.parent / ".local" / "test-backups"
    directory.mkdir(parents=True, exist_ok=True, mode=0o700)
    directory.chmod(0o700)
    dump = directory / ("veterinary_restore_test_" + suffix + ".dump")
    descriptor = os.open(dump, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
    os.close(descriptor)
    created = False
    checks: list[dict] = []
    failure = None
    cleanup_ok = False
    dump_done = False
    restore_done = False
    source_counts = None
    try:
        before = snapshot()
        source_counts = before["counts"]
        assert len(before["rls"]) == 10 and all(row["enabled"] and row["forced"] for row in before["rls"]), "Source RLS baseline is incomplete."
        assert len(before["policies"]) == 10, "Expected one tenant policy on each protected table."
        execute("pg_dump", ["--format=custom", "--no-password", "--file", str(dump)], timeout=15)
        dump_done = True
        assert dump.stat().st_size > 0, "Dump is empty."
        assert stat.S_IMODE(dump.stat().st_mode) == 0o600, "Dump file permissions must be private."
        with dump.open("rb") as handle:
            assert handle.read(5) == b"PGDMP", "Expected PostgreSQL custom-format archive."
        after = snapshot()
        assert before == after, "Source core data changed during the dump; a stable count comparison is unavailable."
        checks.append({"test": "real_custom_format_private_backup", "status": "passed"})
        execute("createdb", ["--no-password", "--maintenance-db=postgres", "--template=template0", database])
        created = True
        execute("pg_restore", ["--no-password", "--exit-on-error", "--single-transaction", "--dbname", database, str(dump)], timeout=20)
        restore_done = True
        restored = snapshot(database)
        assert restored["counts"] == before["counts"], "Restored core table counts differ from source."
        assert restored["tenants"] == before["tenants"], "Tenant identities or locale configuration did not restore."
        checks.append({"test": "restore_core_counts_and_tenant_configuration", "status": "passed", "tablesCompared": len(TABLES)})
        for part in ("rls", "policies", "triggers", "views"):
            assert restored[part] == before[part], "Restored " + part + " definitions differ from source."
        required_triggers = {"audit_is_append_only", "care_outcomes_are_immutable", "result_history_is_append_only"}
        assert required_triggers.issubset({row["name"] for row in restored["triggers"]}), "An immutable-history trigger is missing."
        checks.append({"test": "restore_forced_rls_policies_views_and_history_triggers", "status": "passed"})
        error = sql("BEGIN; UPDATE audit_events SET summary=summary; ROLLBACK;", database=database, expect_success=False)
        assert any(word in error.lower() for word in ("append", "immutable", "permission")), "Audit mutation did not fail for the expected immutable-history reason."
        checks.append({"test": "restored_audit_remains_append_only", "status": "passed"})
        unseen = sql("SELECT count(*) FROM owners;", database=database, runtime=True)
        assert unseen == "0", "Restored runtime role can read tenant data without a tenant context."
        tenants = restored["tenants"]
        assert len(tenants) >= 2, "Two demo tenants are required for restored isolation verification."
        first, second = tenants[0]["id"], tenants[1]["id"]
        hidden = sql("BEGIN; SET LOCAL app.tenant_id='" + first + "'; SELECT count(*) FROM owners WHERE tenant_id='" + second + "'; ROLLBACK;", database=database, runtime=True)
        assert hidden == "0", "Restored tenant row isolation failed."
        checks.append({"test": "restored_runtime_cannot_cross_tenant_boundary", "status": "passed"})
    except Exception as error:
        failure = redact(type(error).__name__ + ": " + str(error))
        checks.append({"test": "backup_restore_workflow", "status": "failed", "detail": failure})
    finally:
        if created:
            try:
                # The name is generated locally and guarded above; no user-supplied DB is dropped.
                execute("dropdb", ["--no-password", "--if-exists", "--force", "--maintenance-db=postgres", database], cleanup=True)
                cleanup_ok = True
            except Exception as error:
                failure = redact("Isolated restore-test database cleanup failed: " + str(error))
                checks.append({"test": "remove_only_generated_restore_database", "status": "failed", "detail": failure})
        else:
            cleanup_ok = True
    if created and cleanup_ok:
        checks.append({"test": "remove_only_generated_restore_database", "status": "passed"})
    digest = None
    if dump.exists() and dump.stat().st_size:
        with dump.open("rb") as handle:
            digest = hashlib.file_digest(handle, "sha256").hexdigest()
    summary = {"suite": "veterinary-backup-restore", "finishedAt": iso(dt.datetime.now(UTC)),
               "successful": failure is None and cleanup_ok, "durationSeconds": round(time.monotonic() - started, 3),
               "testsRun": len(checks), "checks": checks, "coreTableCounts": source_counts,
               "backupFormat": "PostgreSQL custom", "backupMode": "0600", "backupSha256": digest,
               "backupStoredOutsideProject": True, "temporaryDatabaseCreated": created,
               "temporaryDatabaseDropped": created and cleanup_ok, "dumpExecuted": dump_done, "restoreExecuted": restore_done,
               "notes": ["Execution flags and individual checks report the stages that completed.",
                         "The source database was not modified by this suite.",
                         "Private backup files contain database contents and are deliberately excluded from the source package.",
                         "This local recovery check does not establish a production recovery-time or recovery-point objective."]}
    target = Path(args.summary)
    target.parent.mkdir(parents=True, exist_ok=True)
    target.write_text(redact(json.dumps(summary, indent=2)) + "\n", encoding="utf-8")
    print(json.dumps({key: value for key, value in summary.items() if key != "checks"}))
    return 0 if summary["successful"] else 1


if __name__ == "__main__":
    try:
        raise SystemExit(main())
    except (RuntimeError, OSError, ValueError) as error:
        print(redact("Backup/restore test configuration failed: " + str(error)))
        raise SystemExit(2) from None
