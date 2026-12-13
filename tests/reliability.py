#!/usr/bin/env python3
"""Bounded HTTP/DB reliability checks in an already running disposable demo stack.

The supervisor owns PostgreSQL/API/worker lifecycle. This suite never restarts
them. Synthetic staff are removed afterward; fictional clinical/audit records
are retained. Credentials are supplied through environment, never command args.
"""
from __future__ import annotations

import argparse
import datetime as dt
import json
from pathlib import Path
import queue
import shutil
import subprocess
import threading
import time
import unittest
import urllib.error
import urllib.parse
import urllib.request
import uuid
from concurrent.futures import ThreadPoolExecutor

from api_integration import ApiClient, ApiResponse, JsonResult, ROOT, SECRET_VALUES, UTC, iso, load_settings, redact


SETTINGS: dict[str, str] = {}
DEADLINE = 0.0


def remaining(maximum: float = 6.0) -> float:
    budget = DEADLINE - time.monotonic()
    if budget <= 0:
        raise RuntimeError("Reliability suite exceeded its bounded execution budget.")
    return min(maximum, budget)


def literal(value: str) -> str:
    return "'" + value.replace("'", "''") + "'"


def sql(statement: str, *, cleanup: bool = False) -> str:
    parsed = urllib.parse.urlparse(SETTINGS["MIGRATION_DATABASE_URL"])
    env = SETTINGS.copy()
    password = urllib.parse.unquote(parsed.password or "")
    SECRET_VALUES.add(password)
    env.update(PGHOST=parsed.hostname or "127.0.0.1", PGPORT=str(parsed.port or 5432),
               PGUSER=urllib.parse.unquote(parsed.username or ""), PGPASSWORD=password,
               PGDATABASE=parsed.path.lstrip("/"), PGCONNECT_TIMEOUT="3",
               PGOPTIONS="-c statement_timeout=5000 -c lock_timeout=2000")
    psql = SETTINGS.get("VET_PSQL") or shutil.which("psql")
    if not psql:
        raise RuntimeError("VET_PSQL or psql on PATH is required for reliability fixtures.")
    result = subprocess.run([psql, "-X", "-A", "-t", "-q", "-w", "-v", "ON_ERROR_STOP=1"],
                            input=statement, text=True, capture_output=True, env=env,
                            timeout=5 if cleanup else remaining())
    if result.returncode:
        raise AssertionError("Privileged test-fixture query failed: " + redact(result.stderr.strip()))
    return result.stdout.strip()


class Client(ApiClient):
    def request(self, *args, **kwargs):
        kwargs.setdefault("timeout", remaining())
        return super().request(*args, **kwargs)

    def with_headers(self, method: str, path: str, body: dict, headers: dict) -> ApiResponse:
        merged = {"Accept": "application/json", "Content-Type": "application/json",
                  "X-CSRF-Token": self.csrf or "", "Idempotency-Key": str(uuid.uuid4()), **headers}
        request = urllib.request.Request(self.base + path, method=method,
                                         data=json.dumps(body).encode(), headers=merged)
        try:
            with self.opener.open(request, timeout=remaining()) as response:
                return ApiResponse(response.status, json.loads(response.read()), response.headers)
        except urllib.error.HTTPError as error:
            return ApiResponse(error.code, json.loads(error.read()), error.headers)


class EventStream:
    """Parse SSE frames in a daemon thread with a finite socket timeout."""
    def __init__(self, client: ApiClient):
        self.client = client.clone()
        self.events: queue.Queue[dict] = queue.Queue()
        self.response = None
        self.closed = threading.Event()
        self.headers = None
        self.thread = threading.Thread(target=self._read, daemon=True)

    def start(self):
        self.thread.start()
        return self

    def _read(self):
        try:
            request = urllib.request.Request(self.client.base + "/api/events",
                                             headers={"Accept": "text/event-stream"})
            with self.client.opener.open(request, timeout=remaining(7)) as response:
                self.response, self.headers = response, response.headers
                event_name, data = "message", []
                while not self.closed.is_set():
                    raw = response.readline()
                    if not raw:
                        break
                    line = raw.decode("utf-8").rstrip("\r\n")
                    if not line:
                        if data:
                            self.events.put({"event": event_name, "data": "\n".join(data)})
                        event_name, data = "message", []
                    elif line.startswith("event:"):
                        event_name = line[6:].lstrip()
                    elif line.startswith("data:"):
                        data.append(line[5:].lstrip())
        except Exception as error:
            if not self.closed.is_set():
                self.events.put({"event": "stream_error", "data": type(error).__name__})

    def event(self, timeout: float = 3) -> dict:
        try:
            event = self.events.get(timeout=remaining(timeout))
        except queue.Empty:
            raise AssertionError("Expected SSE notification did not arrive before the deadline.") from None
        if event["event"] == "stream_error":
            raise AssertionError("SSE stream ended unexpectedly: " + event["data"])
        return event

    def no_event(self, timeout: float = 0.7):
        try:
            event = self.events.get(timeout=remaining(timeout))
        except queue.Empty:
            return
        raise AssertionError("An unrelated tenant received an SSE event: " + event["event"])

    def close(self):
        # Avoid blocking on HTTPResponse.close while another thread is in readline.
        # Finite socket timeout and daemon thread guarantee bounded resource lifetime.
        self.closed.set()


class ReliabilityTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.prefix = "reliability_" + uuid.uuid4().hex[:12]
        cls.synthetic_ids = [str(uuid.uuid4()), str(uuid.uuid4())]
        cls.clients = []
        cls.synthetic_created = False
        cls.base = SETTINGS.get("VET_TEST_BASE_URL", SETTINGS.get("VET_API_URL", "http://127.0.0.1:8080"))
        cls.tenant = SETTINGS.get("VET_TEST_TENANT", "demo")
        cls.other_tenant = SETTINGS.get("VET_TEST_OTHER_TENANT", "demo2")
        if cls.tenant == cls.other_tenant:
            raise RuntimeError("Reliability tests require distinct demo tenant codes.")
        cls.addClassCleanup(cls.cleanup)
        cls.vet = cls.login(cls.tenant, "doctor@demo.vet")
        cls.vet2 = cls.login(cls.tenant, "doctor2@demo.vet")
        cls.other = cls.login(cls.other_tenant, "doctor@demo.vet")
        cls.normal_nurse_id = sql("SELECT id FROM app_users WHERE tenant_id=" + literal(cls.vet.tenant["id"]) + " AND email='nurse@demo.vet'")
        if not cls.normal_nurse_id:
            raise RuntimeError("The demonstration nurse fixture is missing.")

    @classmethod
    def login(cls, tenant: str, email: str) -> Client:
        client = Client(cls.base)
        client.login(tenant, email, SETTINGS["DEMO_PASSWORD"])
        cls.clients.append(client)
        return client

    @classmethod
    def cleanup(cls):
        # Preserve factual/audit records and remove only this run's temporary identities.
        if getattr(cls, "synthetic_created", False):
            identifiers = ",".join(literal(value) + "::uuid" for value in cls.synthetic_ids)
            sql("BEGIN; UPDATE handovers SET to_staff_id=NULL WHERE to_staff_id IN (" + identifiers + "); "
                "DELETE FROM sessions WHERE user_id IN (" + identifiers + "); "
                "DELETE FROM app_users WHERE id IN (" + identifiers + "); COMMIT;", cleanup=True)
        for client in getattr(cls, "clients", []):
            try:
                client.request("POST", "/api/auth/logout")
            except Exception:
                pass

    def setUp(self):
        remaining()

    def call(self, client: ApiClient, method: str, path: str, body=None, *, expected=200, key=None):
        result = client.request(method, path, body, key=key or (str(uuid.uuid4()) if method == "POST" else None), timeout=remaining())
        self.assertEqual(result.status, expected, result.diagnostic())
        return result.body

    def owner_body(self, suffix: str) -> dict:
        return {"name": self.prefix + "_" + suffix, "phone": "", "email": "synthetic@example.invalid",
                "notes": "Fictional reliability fixture; no external messages."}

    def encounter(self) -> dict:
        owner = self.call(self.vet, "POST", "/api/owners", self.owner_body("identity_owner"))
        animal = self.call(self.vet, "POST", "/api/animals", {
            "ownerId": owner["id"], "name": self.prefix + "_patient", "species": "Dog", "alerts": [],
        })
        return self.call(self.vet, "POST", "/api/admissions", {
            "animalId": animal["id"], "ward": self.prefix, "bed": "identity", "reason": "Synthetic handover authorization test",
            "attending": self.vet.user["id"], "nurse": self.normal_nurse_id,
        })

    def test_01_equal_display_names_cannot_accept_another_users_handover(self):
        name = self.prefix + " Shared display name"
        emails = [self.prefix + suffix + "@example.invalid" for suffix in ("_a", "_b")]
        values = ",".join("(" + literal(identifier) + "::uuid," + literal(email) + ")"
                          for identifier, email in zip(self.synthetic_ids, emails))
        type(self).synthetic_created = True
        sql("BEGIN; INSERT INTO app_users(id,tenant_id,name,email,role,password_hash) "
            "SELECT fixture.id,source.tenant_id," + literal(name) + ",fixture.email,'nurse',source.password_hash "
            "FROM app_users source CROSS JOIN (VALUES " + values + ") fixture(id,email) "
            "WHERE source.tenant_id=" + literal(self.vet.tenant["id"]) + " AND source.email='nurse@demo.vet'; COMMIT;")
        recipient, namesake = [self.login(self.tenant, email) for email in emails]
        self.assertEqual(recipient.user["name"], namesake.user["name"])
        self.assertNotEqual(recipient.user["id"], namesake.user["id"])
        admission = self.encounter()
        path = "/api/admissions/" + admission["id"]
        handover = self.call(self.vet, "PUT", path + "/handover", {
            "version": 0, "note": "Fictional responsibility transfer to the selected UUID.", "toStaff": recipient.user["id"],
        })
        self.assertEqual(handover["toStaffId"], recipient.user["id"])
        self.call(namesake, "POST", path + "/handover/accept", {"version": handover["version"]}, expected=403)
        self.assertIsNone(self.call(self.vet, "GET", path)["handover"]["acceptedAt"])
        accepted = self.call(recipient, "POST", path + "/handover/accept", {"version": handover["version"]})
        self.assertIsNotNone(accepted["acceptedAt"])
        self.assertEqual(accepted["toStaffId"], recipient.user["id"])
        # Replace via the domain command so the accepted synthetic handover is retained in audit.
        self.call(self.vet, "PUT", path + "/handover", {
            "version": accepted["version"], "note": "Synthetic identity test completed; assigned back to demo nurse.",
            "toStaff": self.normal_nurse_id,
        })
        after = self.call(self.vet, "GET", path)
        self.assertEqual(after["handover"]["toStaffId"], self.normal_nurse_id)
        self.call(self.vet, "POST", path + "/discharge", {
            "version": after["version"], "disposition": "transfer", "note": "Fictional test completed; actual synthetic departure recorded.",
        })

    def test_02_concurrent_duplicate_and_retry_create_one_record_and_one_event(self):
        body, key = self.owner_body("duplicate"), str(uuid.uuid4())
        barrier = threading.Barrier(2)

        def request():
            client = self.vet.clone()
            barrier.wait(timeout=remaining(2))
            return client.request("POST", "/api/owners", body, key=key, timeout=remaining())

        with ThreadPoolExecutor(max_workers=2) as pool:
            futures = [pool.submit(request), pool.submit(request)]
            responses = [future.result(timeout=remaining(8)) for future in futures]
        for response in responses:
            self.assertEqual(response.status, 200, response.diagnostic())
        identifier = responses[0].body["id"]
        self.assertEqual(identifier, responses[1].body["id"])
        retry = self.call(self.vet, "POST", "/api/owners", body, key=key)
        self.assertEqual(retry["id"], identifier)
        self.call(self.vet, "POST", "/api/owners", {**body, "name": body["name"] + " changed"}, key=key, expected=409)
        self.call(self.vet2, "POST", "/api/owners", body, key=key, expected=409)
        counts = json.loads(sql("SELECT jsonb_build_object("
            "'records',(SELECT count(*) FROM owners WHERE id=" + literal(identifier) + "),"
            "'audit',(SELECT count(*) FROM audit_events WHERE action='owner.created' AND entity_id=" + literal(identifier) + "),"
            "'outbox',(SELECT count(*) FROM outbox WHERE event_type='owner.created' AND payload->>'entityId'=" + literal(identifier) + "),"
            "'receipts',(SELECT count(*) FROM command_receipts WHERE tenant_id=" + literal(self.vet.tenant["id"]) + " AND key=" + literal(key) + "))"))
        self.assertEqual(counts, {"records": 1, "audit": 1, "outbox": 1, "receipts": 1})
        visible = self.call(self.vet.clone(), "GET", "/api/owners")
        self.assertTrue(any(row["id"] == identifier for row in visible), "A subsequent authenticated read must observe the committed record.")

    def test_03_sensitive_and_error_responses_are_not_cacheable(self):
        for client, path, expected in ((self.vet, "/api/auth/me", 200), (self.vet, "/api/whiteboard", 200),
                                       (Client(self.base), "/api/whiteboard", 401)):
            response = client.request("GET", path, timeout=remaining())
            self.assertEqual(response.status, expected, response.diagnostic())
            self.assertIn("no-store", response.headers.get("Cache-Control", "").lower())
            self.assertEqual(response.headers.get("X-Content-Type-Options"), "nosniff")

    def test_04_cross_origin_mutation_is_rejected_even_with_valid_csrf(self):
        body = self.owner_body("origin")
        parsed = urllib.parse.urlsplit(self.vet.base)
        origin = parsed.scheme + "://" + parsed.netloc
        for headers in ({"Origin": "https://unrelated.example.invalid"},
                        {"Origin": origin, "Sec-Fetch-Site": "cross-site"}):
            response = self.vet.with_headers("POST", "/api/owners", body, headers)
            self.assertEqual(response.status, 403, response.diagnostic())
            self.assertIn("no-store", response.headers.get("Cache-Control", "").lower())
        count = sql("SELECT count(*) FROM owners WHERE tenant_id=" + literal(self.vet.tenant["id"]) + " AND name=" + literal(body["name"]))
        self.assertEqual(count, "0")
        same_origin = self.vet.with_headers("POST", "/api/owners", body, {"Origin": origin, "Sec-Fetch-Site": "same-origin"})
        self.assertEqual(same_origin.status, 200, same_origin.diagnostic())

    def test_05_sse_filters_other_tenants_and_reconnect_requests_fresh_state(self):
        first, second = EventStream(self.vet).start(), EventStream(self.other).start()
        streams = [first, second]
        try:
            for stream in streams:
                self.assertEqual(stream.event()["event"], "changed")
                self.assertIn("text/event-stream", stream.headers.get("Content-Type", ""))
                self.assertIn("no-store", stream.headers.get("Cache-Control", ""))
            created = self.call(self.vet, "POST", "/api/owners", self.owner_body("stream_first"))
            change = first.event()
            self.assertEqual(change["event"], "changed")
            self.assertNotIn(created["name"], change["data"], "Refresh notifications must not contain patient/client data.")
            second.no_event()
            self.call(self.other, "POST", "/api/owners", self.owner_body("stream_second"))
            self.assertEqual(second.event()["event"], "changed")
            first.no_event()
            first.close()
            reconnect = EventStream(self.vet).start()
            streams.append(reconnect)
            self.assertEqual(reconnect.event()["event"], "changed")
            refreshed = self.call(self.vet.clone(), "GET", "/api/owners")
            self.assertTrue(any(row["id"] == created["id"] for row in refreshed))
        finally:
            for stream in streams:
                stream.close()


def main() -> int:
    global SETTINGS, DEADLINE
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--summary", default=str(ROOT / "test-results" / "reliability-summary.json"))
    args = parser.parse_args()
    SETTINGS = load_settings()
    for required in ("DEMO_PASSWORD", "MIGRATION_DATABASE_URL"):
        if not SETTINGS.get(required):
            raise RuntimeError(required + " must be supplied for the disposable demo test stack.")
    started = time.monotonic()
    DEADLINE = started + 55
    result = unittest.TextTestRunner(verbosity=2, resultclass=JsonResult).run(
        unittest.defaultTestLoader.loadTestsFromTestCase(ReliabilityTests))
    summary = {"suite": "veterinary-reliability", "finishedAt": iso(dt.datetime.now(UTC)),
               "successful": result.wasSuccessful(), "testsRun": result.testsRun,
               "failures": len(result.failures), "errors": len(result.errors), "skipped": len(result.skipped),
               "durationSeconds": round(time.monotonic() - started, 3), "tests": result.records,
               "notes": ["Supervisor services were not restarted.", "Synthetic staff are removed; fictional clinical/audit records are retained.",
                         "SSE reconnect requests a state refresh; this does not claim durable event replay or offline clinical writes.",
                         "Concurrent idempotency verifies one committed record, receipt, audit event and internal outbox event."]}
    target = Path(args.summary)
    target.parent.mkdir(parents=True, exist_ok=True)
    target.write_text(redact(json.dumps(summary, indent=2)) + "\n", encoding="utf-8")
    print(json.dumps({key: value for key, value in summary.items() if key != "tests"}))
    return 0 if result.wasSuccessful() else 1


if __name__ == "__main__":
    try:
        raise SystemExit(main())
    except (RuntimeError, OSError, ValueError) as error:
        print(redact("Reliability test configuration failed: " + str(error)))
        raise SystemExit(2) from None
