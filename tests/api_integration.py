#!/usr/bin/env python3
"""Executable API integration and isolation tests for a disposable demo database.

Usage:
    DEMO_PASSWORD=<private value> python tests/api_integration.py
    VET_TEST_ENV=/private/runtime-env.json python tests/api_integration.py \
        --summary /tmp/vet-api-results.json

Environment: VET_TEST_BASE_URL (default http://127.0.0.1:8080; VET_API_URL alias), DEMO_PASSWORD,
VET_TEST_ENV (a JSON object of environment values, optionally under "env"),
VET_TEST_SUMMARY (optional result path), VET_TEST_TENANT (demo), and
VET_TEST_OTHER_TENANT (demo2). Existing process environment takes precedence.

These tests create uniquely prefixed fictional records. They do not delete
clinical/audit history and must run against a disposable development database.
No external messages, payments, or medicine decisions are performed. The API
contract has create/list/update register routes, not a destructive DELETE route.
An optional psycopg check uses the restricted DATABASE_URL, never a migration
administrator connection. Missing optional DB tooling is an explicit skip.
Credentials, cookies, and CSRF values are excluded from output and summaries.
"""

from __future__ import annotations

import argparse
import copy
import datetime as dt
import http.cookiejar
import importlib.util
import json
import os
from pathlib import Path
import sys
import time
import unittest
import urllib.error
import urllib.request
import uuid
from concurrent.futures import ThreadPoolExecutor
from dataclasses import dataclass, field
from typing import Any
from zoneinfo import ZoneInfo


ROOT = Path(__file__).resolve().parents[1]
UTC = dt.timezone.utc
SECRET_VALUES: set[str] = set()


def redact(text: str) -> str:
    for value in sorted(SECRET_VALUES, key=len, reverse=True):
        if value:
            text = text.replace(value, "[REDACTED]")
    return text


def iso(value: dt.datetime) -> str:
    return value.astimezone(UTC).isoformat(timespec="microseconds").replace("+00:00", "Z")


def parse_time(value: str) -> dt.datetime:
    return dt.datetime.fromisoformat(value.replace("Z", "+00:00"))


def load_settings() -> dict[str, str]:
    settings: dict[str, str] = {}
    explicit = os.environ.get("VET_TEST_ENV")
    candidate = Path(explicit) if explicit else ROOT / ".tooling" / "runtime-env.json"
    if explicit or candidate.exists():
        try:
            document = json.loads(candidate.read_text(encoding="utf-8"))
            if not isinstance(document, dict):
                raise ValueError("object required")
            values = document.get("env", document)
            if not isinstance(values, dict):
                raise ValueError("object required")
            settings.update({str(k): str(v) for k, v in values.items() if isinstance(v, (str, int, float))})
        except (OSError, ValueError):
            raise RuntimeError("VET_TEST_ENV must be a readable JSON object of environment values.") from None
    settings.update(os.environ)
    for key, value in settings.items():
        if any(part in key.upper() for part in ("PASSWORD", "SECRET", "TOKEN", "DATABASE_URL")):
            SECRET_VALUES.add(value)
    return settings


@dataclass
class ApiResponse:
    status: int
    body: Any = field(repr=False)
    headers: Any = field(repr=False)

    def diagnostic(self) -> str:
        error = self.body.get("error", {}) if isinstance(self.body, dict) else {}
        return redact(f"HTTP {self.status}; {error.get('code', 'no_error_code')}: {error.get('message', '')}")


class ApiClient:
    def __init__(self, base: str):
        self.base = base.rstrip("/").removesuffix("/api")
        self.jar = http.cookiejar.CookieJar()
        self.opener = urllib.request.build_opener(urllib.request.HTTPCookieProcessor(self.jar))
        self.csrf: str | None = None
        self.user: dict[str, Any] = {}
        self.tenant: dict[str, Any] = {}

    def clone(self) -> "ApiClient":
        other = ApiClient(self.base)
        for cookie in self.jar:
            other.jar.set_cookie(copy.copy(cookie))
        other.csrf, other.user, other.tenant = self.csrf, self.user.copy(), self.tenant.copy()
        return other

    def request(self, method: str, path: str, body: Any = None, *,
                csrf: bool = True, csrf_token: str | None = None,
                key: str | None = None, timeout: int = 20, api_version: int | None = None) -> ApiResponse:
        # The CI proxy limits each source to 60 requests per second. Pace the
        # sequential suite while retaining the concurrent write tests.
        if os.environ.get("VET_COMPOSE_CHECK")=="1":
            time.sleep(0.022)
        headers = {"Accept": "application/json"}
        if api_version is not None:
            headers["X-API-Version"] = str(api_version)
        if csrf and self.csrf:
            headers["X-CSRF-Token"] = csrf_token if csrf_token is not None else self.csrf
        if key is not None:
            headers["Idempotency-Key"] = key
        data = None
        if body is not None:
            headers["Content-Type"] = "application/json"
            data = json.dumps(body, allow_nan=False, separators=(",", ":")).encode("utf-8")
        request = urllib.request.Request(self.base + path, data=data, headers=headers, method=method)
        try:
            with self.opener.open(request, timeout=timeout) as response:
                status, response_headers, raw = response.status, response.headers, response.read()
        except urllib.error.HTTPError as error:
            status, response_headers, raw = error.code, error.headers, error.read()
        except (urllib.error.URLError, TimeoutError, OSError) as error:
            raise RuntimeError(f"{method} {path}: transport failure ({type(error).__name__}); is the test API running?") from None
        if raw:
            try:
                payload = json.loads(raw)
            except (ValueError, UnicodeDecodeError):
                raise AssertionError(f"{method} {path} returned non-JSON data (HTTP {status}).") from None
        else:
            payload = None
        return ApiResponse(status, payload, response_headers)

    def login(self, tenant: str, email: str, password: str) -> ApiResponse:
        response = self.request("POST", "/api/auth/login", {
            "tenantCode": tenant, "email": email, "password": password,
        }, csrf=False)
        if response.status != 200:
            raise AssertionError(f"Demo login failed for role fixture: {response.diagnostic()}")
        if not isinstance(response.body, dict) or not response.body.get("csrfToken"):
            raise AssertionError("Successful login must return a CSRF value.")
        self.csrf = response.body["csrfToken"]
        SECRET_VALUES.add(self.csrf)
        for cookie in self.jar:
            SECRET_VALUES.add(cookie.value)
        self.user = response.body["user"]
        self.tenant = response.body["tenant"]
        return response


class ApiIntegrationTests(unittest.TestCase):
    """Real HTTP tests: tenancy, authorization, domain invariants, and registers."""

    @classmethod
    def setUpClass(cls) -> None:
        cls.settings = load_settings()
        cls.password = cls.settings.get("DEMO_PASSWORD", "")
        if not cls.password:
            raise RuntimeError("Set DEMO_PASSWORD or VET_TEST_ENV before running integration tests.")
        cls.base = cls.settings.get("VET_TEST_BASE_URL", cls.settings.get("VET_API_URL", "http://127.0.0.1:8080"))
        cls.tenant_code = cls.settings.get("VET_TEST_TENANT", "demo")
        cls.other_tenant_code = cls.settings.get("VET_TEST_OTHER_TENANT", "demo2")
        if cls.tenant_code == cls.other_tenant_code:
            raise RuntimeError("Isolation tests require two different tenant codes.")
        cls.prefix = "it_" + dt.datetime.now(UTC).strftime("%Y%m%dT%H%M%S") + "_" + uuid.uuid4().hex[:8]
        cls.created_counts: dict[str, int] = {}
        health = ApiClient(cls.base).request("GET", "/api/health")
        if health.status != 200:
            raise RuntimeError("The API health endpoint is not ready.")
        cls.clients: dict[str, ApiClient] = {}
        emails = {
            "admin": "admin@demo.vet", "vet": "doctor@demo.vet", "vet2": "doctor2@demo.vet",
            "nurse": "nurse@demo.vet", "nurse2": "nurse2@demo.vet", "reception": "reception@demo.vet",
            "billing": "billing@demo.vet", "inventory": "inventory@demo.vet",
        }
        for role, default_email in emails.items():
            client = ApiClient(cls.base)
            client.login(cls.tenant_code, cls.settings.get("VET_TEST_" + role.upper() + "_EMAIL", default_email), cls.password)
            if client.user.get("role") != role.rstrip("2"):
                raise RuntimeError("A role fixture authenticated with an unexpected role.")
            cls.clients[role] = client
        for role, email in (("other_admin", "admin@demo.vet"), ("other_vet", "doctor@demo.vet")):
            client = ApiClient(cls.base)
            client.login(cls.other_tenant_code, email, cls.password)
            cls.clients[role] = client
        cls.catalog = json.loads((ROOT / "docs" / "module-catalog.json").read_text(encoding="utf-8"))

    @classmethod
    def tearDownClass(cls) -> None:
        for client in getattr(cls, "clients", {}).values():
            try:
                client.request("POST", "/api/auth/logout")
            except Exception:
                pass

    def call(self, role: str, method: str, path: str, body: Any = None,
             expected: int | tuple[int, ...] = 200, *, key: str | None = None,
             auto_key: bool = True, **kwargs: Any) -> Any:
        if method == "POST" and auto_key and key is None:
            key = str(uuid.uuid4())
        response = self.clients[role].request(method, path, body, key=key, **kwargs)
        permitted = (expected,) if isinstance(expected, int) else expected
        self.assertIn(response.status, permitted, f"{method} {path}: {response.diagnostic()}")
        if response.status >= 400:
            self.assertIsInstance(response.body, dict)
            self.assertIsInstance(response.body.get("error"), dict)
            self.assertTrue(response.body["error"].get("code"))
        return response.body

    def test_v2_contract_validation_and_photo_safety(self) -> None:
        client = self.clients["admin"]
        ids = set()

        def check(method, path, body, status, code, field=None):
            response = client.request(method, path, body, api_version=2, key=str(uuid.uuid4()))
            payload = response.body
            self.assertEqual(response.status, status)
            self.assertEqual(payload["success"], status < 400)
            self.assertEqual(payload["code"], code)
            self.assertTrue(payload["message"])
            self.assertEqual(response.headers.get("X-API-Version"), "2")
            reference = response.headers.get("X-Request-ID")
            self.assertEqual(payload["requestId"], reference)
            self.assertNotIn(reference, ids)
            ids.add(reference)
            if field is not None:
                self.assertEqual(payload["errors"][0]["field"], field)
                self.assertEqual(payload["errors"][0]["code"], code)
            return payload.get("data")

        self.assertIsInstance(check("GET","/api/staff",None,200,"OK"),list)
        check("POST","/api/owners",{"name":""},400,"REQUIRED","name")
        check("POST","/api/owners",{"name":"Test","other":0},400,"UNKNOWN_FIELD","other")
        check("POST","/api/work/lab",{"fields":{},"visitId":"invalid"},400,"INVALID_ID","visitId")
        check("POST","/api/work/branch",{"fields":{}},400,"REQUIRED","fields.name")
        check("GET","/api/missing-contract-test",None,404,"NOT_FOUND")
        check("POST","/api/staff",{},405,"METHOD_NOT_ALLOWED")
        pet = self.animal()
        path = f"/api/animals/{pet['id']}/portrait"
        version = check("GET",f"/api/animals/{pet['id']}/chart",None,200,"OK")["patient"]["version"]
        check("PUT",path,{"version":version},400,"REQUIRED","image")
        check("PUT",path,{"version":version,"imag":None},400,"UNKNOWN_FIELD","imag")
        check("PUT",path,{"version":version,"image":False},400,"INVALID_TYPE","image")
        # The same version must remain usable after each rejected write.
        saved = check("PUT",path,{"version":version,"image":None},200,"SAVED")
        self.assertEqual(saved["version"],version+1)
        check("PUT",path,{"version":version,"image":None},409,"VERSION_CONFLICT","version")

    def new_name(self, suffix: str) -> str:
        return f"{self.prefix}_{suffix}_{uuid.uuid4().hex[:7]}"

    def clock(self) -> dt.datetime:
        return parse_time(self.call("vet", "GET", "/api/whiteboard")["serverTime"])

    def created(self, kind: str) -> None:
        self.created_counts[kind] = self.created_counts.get(kind, 0) + 1

    def owner(self, role: str = "admin") -> dict[str, Any]:
        record = self.call(role, "POST", "/api/owners", {
            "name": self.new_name("owner"), "phone": "", "email": "fictional@example.invalid",
            "notes": "Fictional integration-test record. No external communication.",
        }, expected=(200, 201))
        self.created("owners")
        return record

    def animal(self, owner: dict[str, Any] | None = None, role: str = "admin") -> dict[str, Any]:
        owner = owner or self.owner(role)
        record = self.call(role, "POST", "/api/animals", {
            "ownerId": owner["id"], "name": self.new_name("animal"), "species": "Dog", "breed": "Mixed",
            "sex": "unknown", "birthDate": "2020-01-01", "weightKg": 10.5,
            "microchip": "", "alerts": ["Fictional test case"],
        }, expected=(200, 201))
        self.created("animals")
        return record

    def encounter(self, *, role: str = "admin", assigned: bool = True, bed: str | None = None,
                  ward: str | None = None, animal: dict[str, Any] | None = None) -> dict[str, Any]:
        animal = animal or self.animal(role=role)
        vet_role = "other_vet" if role.startswith("other_") else "vet"
        record = self.call(role, "POST", "/api/admissions", {
            "animalId": animal["id"], "ward": ward or self.new_name("ward"),
            "bed": self.new_name("bed") if bed is None else bed,
            "reason": "Fictional workflow validation", "attending": self.clients[vet_role].user["id"] if assigned else "",
            "nurse": self.clients["nurse"].user["id"] if assigned and not role.startswith("other_") else "",
        }, expected=(200, 201))
        self.created("admissions")
        return record

    def detail(self, admission: dict[str, Any], role: str = "vet") -> dict[str, Any]:
        return self.call(role, "GET", f"/api/admissions/{admission['id']}")

    def patch(self, admission: dict[str, Any], **changes: Any) -> dict[str, Any]:
        body = {key: admission[key] for key in ("version", "ward", "bed", "attending", "nurse", "stage")}
        body.update(changes)
        return body

    def task(self, admission: dict[str, Any], *, kind: str = "observation", minutes: int = 30,
             count: int = 1, interval: int = 0, role: str = "vet") -> list[dict[str, Any]]:
        rows = self.call(role, "POST", f"/api/admissions/{admission['id']}/tasks", {
            "name": self.new_name("care"), "kind": kind, "dueAt": iso(self.clock() + dt.timedelta(minutes=minutes)),
            "repeatCount": count, "intervalMinutes": interval,
        }, expected=(200, 201))
        self.created_counts["tasks"] = self.created_counts.get("tasks", 0) + len(rows)
        return rows

    def result(self, admission: dict[str, Any]) -> dict[str, Any]:
        row = self.call("vet", "POST", f"/api/admissions/{admission['id']}/results", {"name": self.new_name("result")}, expected=(200, 201))
        self.created("results")
        return row

    def checklist(self, admission: dict[str, Any], *, role: str = "vet", medical: bool = True) -> dict[str, Any]:
        return self.call(role, "PUT", f"/api/admissions/{admission['id']}/discharge-checklist", {
            "version": admission["version"], "medicalApproved": medical, "instructionsReady": True,
            "medicinesReady": True, "followUpAssigned": True, "ownerInformed": True,
        })

    def module_data(self, module: dict[str, Any]) -> dict[str, Any]:
        data: dict[str, Any] = {}
        for definition in module["fields"]:
            kind = definition["type"]
            value: Any = self.new_name(definition["key"][:20])
            if kind == "number":
                value = 1.25
            elif kind == "checkbox":
                value = False
            elif kind == "date":
                value = "2026-01-15"
            elif kind == "datetime":
                value = "2026-01-15T10:15:00Z"
            elif kind == "select":
                value = definition["options"][0]
            data[definition["key"]] = value
        if module["id"] == "appointments":
            # The booking trigger checks clinic membership, availability and whole minutes.
            data.update(
                patient_id=self.animal()["id"],
                branch_id=self.clients["admin"].tenant["id"],
                clinician_id=self.clients["vet"].user["id"],
                starts_at=iso(self.clock() + dt.timedelta(days=1)),
                duration_minutes=30,
            )
        return data

    def module_body(self, module: dict[str, Any]) -> dict[str, Any]:
        return {"title": self.new_name(module["id"]), "status": module["states"][0], "data": self.module_data(module)}

    def test_001_session_cookie_authentication_and_logout(self) -> None:
        anonymous = ApiClient(self.base)
        self.assertEqual(anonymous.request("GET", "/api/auth/me").status, 401)
        client = ApiClient(self.base)
        response = client.login(self.tenant_code, "admin@demo.vet", self.password)
        cookie = response.headers.get("Set-Cookie", "").lower()
        self.assertIn("httponly", cookie)
        self.assertIn("samesite=lax", cookie)
        self.assertIn("path=/api", cookie)
        self.assertNotIn("sessionToken", response.body)
        self.assertNotIn("accessToken", response.body)
        self.assertEqual(client.request("GET", "/api/auth/me").body["user"]["id"], client.user["id"])
        self.assertEqual(client.request("POST", "/api/auth/logout").status, 204)
        self.assertEqual(client.request("GET", "/api/auth/me").status, 401)

    def test_002_csrf_rejects_missing_wrong_and_other_session_values(self) -> None:
        name = self.new_name("csrf_rejected")
        body = {"name": name}
        for options in ({"csrf": False}, {"csrf_token": "invalid"}, {"csrf_token": self.clients["other_admin"].csrf}):
            with self.subTest(case="missing" if options.get("csrf") is False else "wrong_session_or_value"):
                response = self.clients["admin"].request("POST", "/api/owners", body, key=str(uuid.uuid4()), **options)
                self.assertEqual(response.status, 403)
                self.assertEqual(response.body["error"]["code"], "csrf")
        self.assertNotIn(name, [r["name"] for r in self.call("admin", "GET", "/api/owners")])

    def test_003_command_requires_uuid_key_and_rejects_tenant_injection(self) -> None:
        body = {"name": self.new_name("invalid_command")}
        self.call("admin", "POST", "/api/owners", body, expected=400, auto_key=False)
        self.call("admin", "POST", "/api/owners", body, expected=400, key="not-a-uuid")
        self.call("admin", "POST", "/api/owners", {**body, "tenantId": self.clients["other_admin"].tenant["id"]}, expected=400)
        response = ApiClient(self.base).request("POST", "/api/owners", body, key=str(uuid.uuid4()))
        self.assertEqual(response.status, 401)

    def test_010_owner_animal_and_unassigned_admission_remain_visible(self) -> None:
        owner = self.owner()
        animal = self.animal(owner)
        admission = self.encounter(animal=animal, assigned=False, bed="")
        self.assertEqual(animal["ownerId"], owner["id"])
        self.assertEqual(animal["ownerName"], owner["name"])
        self.assertEqual(admission["animalId"], animal["id"])
        self.assertEqual(admission["condition"], "not_assessed")
        self.assertIsNone(admission["conditionAssessedAt"])
        self.assertIsNone(admission["conditionAssessedBy"])
        self.assertEqual(admission["stage"], "admitted")
        self.assertEqual(admission["tasks"], [])
        self.assertEqual(admission["results"], [])
        self.assertEqual(admission["attending"], "")
        self.assertEqual(admission["bed"], "")
        self.assertIn(owner["id"], [r["id"] for r in self.call("admin", "GET", "/api/owners")])
        self.assertIn(animal["id"], [r["id"] for r in self.call("admin", "GET", "/api/animals")])
        board = self.call("nurse", "GET", "/api/whiteboard")
        self.assertIn(admission["id"], [r["id"] for r in board["patients"]])
        self.assertIsNotNone(parse_time(board["serverTime"]))
        self.assertIsInstance(board["revision"], (int, str))

    def test_011_cross_tenant_lists_details_and_foreign_keys_are_isolated(self) -> None:
        own_owner, other_owner = self.owner(), self.owner("other_admin")
        own_animal, other_animal = self.animal(own_owner), self.animal(other_owner, "other_admin")
        own, other = self.encounter(animal=own_animal), self.encounter(role="other_admin", animal=other_animal)
        self.assertNotEqual(self.clients["admin"].tenant["id"], self.clients["other_admin"].tenant["id"])
        for role, foreign_owner, foreign_animal, foreign_admission in (
            ("admin", other_owner, other_animal, other), ("other_admin", own_owner, own_animal, own),
        ):
            with self.subTest(tenant=role):
                self.assertNotIn(foreign_owner["id"], [r["id"] for r in self.call(role, "GET", "/api/owners")])
                self.assertNotIn(foreign_animal["id"], [r["id"] for r in self.call(role, "GET", "/api/animals")])
                self.assertNotIn(foreign_admission["id"], [r["id"] for r in self.call(role, "GET", "/api/whiteboard")["patients"]])
                self.call(role, "GET", f"/api/admissions/{foreign_admission['id']}", expected=404)
                self.call(role, "POST", "/api/animals", {"ownerId": foreign_owner["id"], "name": self.new_name("foreign"), "species": "Dog"}, expected=404)
                self.call(role, "POST", "/api/admissions", {"animalId": foreign_animal["id"], "ward": "Test", "bed": "", "reason": "Foreign reference rejection"}, expected=404)
        self.call("vet", "POST", f"/api/admissions/{other['id']}/condition", {"version": other["version"], "condition": "stable", "note": "Must be rejected"}, expected=404)
        self.call("other_vet", "POST", f"/api/admissions/{own['id']}/tasks", {"name": "Must be rejected", "kind": "observation", "dueAt": iso(self.clock())}, expected=404)
        self.call("admin", "PATCH", f"/api/admissions/{other['id']}", self.patch(other), expected=404)

    def test_012_duplicate_active_animal_and_case_insensitive_bed_are_rejected(self) -> None:
        animal = self.animal()
        first = self.encounter(animal=animal)
        self.call("admin", "POST", "/api/admissions", {
            "animalId": animal["id"], "ward": first["ward"], "bed": self.new_name("different_bed"), "reason": "Duplicate animal",
        }, expected=409)
        another = self.animal()
        self.call("admin", "POST", "/api/admissions", {
            "animalId": another["id"], "ward": first["ward"].upper(), "bed": first["bed"].upper(), "reason": "Duplicate occupied bed",
        }, expected=409)
        other_tenant = self.encounter(role="other_admin", ward=first["ward"], bed=first["bed"])
        self.assertNotEqual(other_tenant["id"], first["id"])
        pending1 = self.encounter(ward=first["ward"], bed="")
        pending2 = self.encounter(ward=first["ward"], bed="")
        self.assertNotEqual(pending1["id"], pending2["id"])

    def test_013_admission_versions_block_lost_updates_and_direct_departure(self) -> None:
        admission = self.encounter()
        body = self.patch(admission, stage="active_care")
        updated = self.call("nurse", "PATCH", f"/api/admissions/{admission['id']}", body)
        self.assertEqual(updated["version"], admission["version"] + 1)
        self.call("nurse", "PATCH", f"/api/admissions/{admission['id']}", body, expected=409)
        self.call("admin", "PATCH", f"/api/admissions/{admission['id']}", self.patch(updated, stage="discharged"), expected=400)
        self.call("admin", "PATCH", f"/api/admissions/{admission['id']}", {**self.patch(updated), "condition": "stable"}, expected=400)
        self.call("admin", "PATCH", f"/api/admissions/{admission['id']}", self.patch(updated, attending=self.clients["admin"].user["id"]), expected=400)
        current = self.detail(admission)
        self.assertEqual(current["stage"], "active_care")
        self.assertIsNone(current["dischargedAt"])

    def test_014_concurrent_admission_updates_have_one_winner(self) -> None:
        admission = self.encounter()
        path = f"/api/admissions/{admission['id']}"
        clients = [self.clients["nurse"].clone(), self.clients["vet"].clone()]
        bodies = [self.patch(admission, stage="active_care"), self.patch(admission, stage="recovery")]
        with ThreadPoolExecutor(max_workers=2) as executor:
            futures = [executor.submit(client.request, "PATCH", path, body) for client, body in zip(clients, bodies)]
            responses = [f.result() for f in futures]
        self.assertEqual(sorted(r.status for r in responses), [200, 409])
        winner = next(r.body for r in responses if r.status == 200)
        current = self.detail(admission)
        self.assertEqual(current["version"], admission["version"] + 1)
        self.assertEqual(current["stage"], winner["stage"])

    def test_015_malformed_animal_birth_dates_are_rejected_without_silent_data_loss(self) -> None:
        owner = self.owner()
        name = self.new_name("invalid_birth_date")
        body = {"ownerId": owner["id"], "name": name, "species": "Dog", "weightKg": 10.5}
        for invalid in (42, True, [], {}, "2026-99-99", "2999-01-01"):
            with self.subTest(invalid_type=type(invalid).__name__, invalid_date=invalid if isinstance(invalid, str) else None):
                self.call("admin", "POST", "/api/animals", {**body, "birthDate": invalid}, expected=400)
        self.assertNotIn(name, [r["name"] for r in self.call("admin", "GET", "/api/animals")])

    def test_016_birth_dates_use_the_authenticated_clinics_calendar_date(self) -> None:
        for role in ("admin", "other_admin"):
            with self.subTest(tenant=self.clients[role].tenant["code"]):
                timezone = ZoneInfo(self.clients[role].tenant["timeZone"])
                server_now = parse_time(self.call(role, "GET", "/api/whiteboard")["serverTime"])
                clinic_today = server_now.astimezone(timezone).date()
                owner = self.owner(role)
                body = {"ownerId": owner["id"], "name": self.new_name("newborn"), "species": "Dog",
                        "birthDate": clinic_today.isoformat(), "alerts": ["Fictional timezone regression fixture"]}
                animal = self.call(role, "POST", "/api/animals", body, expected=(200, 201))
                self.created("animals")
                self.assertEqual(animal["birthDate"], clinic_today.isoformat())
                tomorrow = (clinic_today + dt.timedelta(days=1)).isoformat()
                self.call(role, "POST", "/api/animals", {**body, "name": self.new_name("future_birth"),
                                                       "birthDate": tomorrow}, expected=400)

    def test_017_clinic_directory_chart_and_local_schedule(self) -> None:
        owner = self.owner()
        pet = self.animal(owner)
        pid = pet["id"]
        directory = "/api/directory/search"
        matches = self.call("admin", "POST", directory, {"animalId": pid, "q": owner["name"]})
        self.assertEqual([p["id"] for p in matches["items"]], [pid])
        self.assertEqual(self.call("other_admin", "POST", directory, {"animalId": pid})["items"], [])
        self.call("other_admin", "GET", f"/api/animals/{pid}/chart", expected=404)
        self.call("other_admin", "PUT", f"/api/animals/{pid}/portrait", {"version": 1, "image": None}, expected=404)
        path = "/api/modules/appointments/records"
        visit = self.call("admin", "POST", path, {
            "title": self.new_name("appointment"), "status": "requested",
            "data": {"patient_id": pid, "branch_id": self.clients["admin"].tenant["id"],
                     "service": "Fictional visit", "duration_minutes": 30,
                     "starts_at": "2034-03-20T20:00:00Z"}
        })
        self.created("module_records")
        self.assertEqual(self.call("admin", "GET", path + "/" + visit["id"]), visit)
        self.call("other_admin", "GET", path + "/" + visit["id"], expected=404)
        chart = self.call("admin", "GET", f"/api/animals/{pid}/chart")
        self.assertEqual(chart["events"][0]["record"]["id"], visit["id"])
        # Both demo time zones are east of UTC, so the booking starts the following day.
        for role, day, expected in (("admin", "21", True), ("admin", "20", False), ("other_admin", "21", False)):
            items = self.call(role, "GET", "/api/schedule/2034-03-" + day)["items"]
            self.assertEqual(any(row["id"] == visit["id"] for row in items), expected)

    def test_020_only_veterinarian_can_assess_clinical_condition(self) -> None:
        admission = self.encounter()
        path = f"/api/admissions/{admission['id']}/condition"
        body = {"version": admission["version"], "condition": "monitoring", "note": "Fictional clinician assessment"}
        for role in ("admin", "nurse", "reception", "billing", "inventory"):
            with self.subTest(role=role):
                self.call(role, "POST", path, body, expected=403)
        self.assertEqual(self.detail(admission)["condition"], "not_assessed")
        self.call("vet", "POST", path, {**body, "note": "   "}, expected=400)
        assessed = self.call("vet", "POST", path, body)
        self.assertEqual(assessed["condition"], "monitoring")
        self.assertEqual(assessed["conditionAssessedBy"], self.clients["vet"].user["name"])
        self.assertIsNotNone(assessed["conditionAssessedAt"])
        self.call("vet", "POST", path, body, expected=409)

    def test_021_medication_order_permission_and_explicit_recurrence(self) -> None:
        admission = self.encounter()
        path = f"/api/admissions/{admission['id']}/tasks"
        body = {"name": "Fictional medicine order; no dose advice", "kind": "medication", "dueAt": iso(self.clock() + dt.timedelta(hours=1)), "repeatCount": 3, "intervalMinutes": 45}
        for role in ("admin", "nurse", "reception", "billing", "inventory"):
            with self.subTest(role=role):
                self.call(role, "POST", path, body, expected=403)
        rows = self.call("vet", "POST", path, body)
        self.assertEqual(len(rows), 3)
        self.assertEqual(len({row["id"] for row in rows}), 3)
        for previous, current in zip(rows, rows[1:]):
            self.assertEqual(parse_time(current["dueAt"]) - parse_time(previous["dueAt"]), dt.timedelta(minutes=45))
        self.assertTrue(all(row["status"] == "scheduled" for row in rows))
        self.assertEqual(self.task(admission, role="nurse")[0]["kind"], "observation")
        for invalid in ({"repeatCount": 0}, {"repeatCount": 49}, {"repeatCount": 2, "intervalMinutes": 0}, {"repeatCount": 2, "intervalMinutes": -1}, {"repeatCount": "2"}, {"intervalMinutes": "45"}):
            with self.subTest(schedule=invalid):
                self.call("vet", "POST", path, {**body, **invalid}, expected=400)

    def test_022_care_completion_is_idempotent_and_does_not_change_condition(self) -> None:
        admission = self.encounter()
        assessed = self.call("vet", "POST", f"/api/admissions/{admission['id']}/condition", {"version": admission["version"], "condition": "priority_review", "note": "Fictional assessment remains independent of task completion"})
        task = self.task(admission)[0]
        path = f"/api/tasks/{task['id']}/outcome"
        body = {"version": task["version"], "status": "completed", "actualAt": iso(self.clock()), "note": "Fictional observation recorded"}
        key = str(uuid.uuid4())
        completed = self.call("nurse", "POST", path, body, key=key)
        retry = self.call("nurse", "POST", path, body, key=key)
        self.assertEqual(completed, retry)
        self.assertEqual(completed["status"], "completed")
        self.assertEqual(completed["performedBy"], self.clients["nurse"].user["name"])
        self.assertIsNotNone(completed["recordedAt"])
        self.call("nurse", "POST", path, {**body, "note": "Different request"}, key=key, expected=409)
        self.call("vet", "POST", path, {**body, "version": completed["version"], "note": "Cannot overwrite factual history"}, expected=409)
        current = self.detail(admission)
        for field_name in ("condition", "conditionAssessedAt", "conditionAssessedBy"):
            self.assertEqual(current[field_name], assessed[field_name])
        self.assertEqual(len([row for row in current["tasks"] if row["id"] == task["id"]]), 1)

    def test_023_care_exceptions_require_reason_and_actual_time_is_validated(self) -> None:
        admission = self.encounter()
        for status in ("held", "not_performed", "cancelled"):
            with self.subTest(outcome=status):
                task = self.task(admission)[0]
                path = f"/api/tasks/{task['id']}/outcome"
                body = {"version": task["version"], "status": status, "actualAt": iso(self.clock()), "note": ""}
                self.call("vet", "POST", path, body, expected=400)
                self.call("vet", "POST", path, {**body, "note": "Reason", "actualAt": iso(self.clock() + dt.timedelta(hours=1))}, expected=400)
                self.call("vet", "POST", path, {**body, "note": "Reason", "actualAt": iso(parse_time(admission["admittedAt"]) - dt.timedelta(hours=1))}, expected=400)
                if status == "cancelled":
                    self.call("nurse", "POST", path, {**body, "note": "Clinician cancellation needed"}, expected=403)
                done = self.call("vet", "POST", path, {**body, "note": "Explicit fictional exception reason"})
                self.assertEqual(done["status"], status)
                self.assertTrue(done["note"])

    def test_024_nonclinical_roles_cannot_record_care_outcomes(self) -> None:
        admission = self.encounter()
        task = self.task(admission, kind="medication")[0]
        body = {"version": task["version"], "status": "completed", "actualAt": iso(self.clock()), "note": "Fictional care event"}
        for role in ("admin", "reception", "billing", "inventory"):
            with self.subTest(role=role):
                self.call(role, "POST", f"/api/tasks/{task['id']}/outcome", body, expected=403)
        unchanged = next(row for row in self.detail(admission)["tasks"] if row["id"] == task["id"])
        self.assertEqual(unchanged["status"], "scheduled")
        self.call("nurse", "POST", f"/api/tasks/{task['id']}/outcome", body)

    def test_025_idempotency_is_scoped_to_request_operation_and_tenant(self) -> None:
        key = str(uuid.uuid4())
        body = {"name": self.new_name("retry_owner")}
        first = self.call("admin", "POST", "/api/owners", body, key=key)
        second = self.call("admin", "POST", "/api/owners", body, key=key)
        self.assertEqual(first, second)
        self.assertEqual(len([r for r in self.call("admin", "GET", "/api/owners") if r["name"] == body["name"]]), 1)
        self.call("admin", "POST", "/api/owners", {"name": self.new_name("changed_payload")}, key=key, expected=409)
        self.call("admin", "POST", "/api/animals", {"ownerId": first["id"], "name": self.new_name("reused_operation"), "species": "Dog"}, key=key, expected=409)
        other = self.call("other_admin", "POST", "/api/owners", body, key=key)
        self.assertNotEqual(first["id"], other["id"])

    def test_026_parallel_replay_commits_one_owner_and_one_audit_event(self) -> None:
        key = str(uuid.uuid4())
        data = {"name": self.new_name("retry")}
        clients = [self.clients["admin"].clone() for _ in range(4)]
        with ThreadPoolExecutor(max_workers=4) as pool:
            responses = list(pool.map(lambda c: c.request("POST", "/api/owners", data, key=key), clients))
        self.assertTrue(all(x.status in (200,201) for x in responses))
        self.assertEqual(len({x.body["id"] for x in responses}),1)
        events = self.call("admin","GET","/api/audit?page=0&q="+responses[0].body["id"])
        self.assertEqual(len(events["items"]),1)

    def test_030_result_lifecycle_requires_veterinary_review(self) -> None:
        admission = self.encounter()
        result = self.result(admission)
        path = f"/api/results/{result['id']}/transition"
        self.call("vet", "POST", path, {"version": result["version"], "status": "reviewed", "summary": "Cannot skip result"}, expected=409)
        self.call("reception", "POST", f"/api/admissions/{admission['id']}/results", {"name": "Not authorized"}, expected=403)
        collected = self.call("nurse", "POST", path, {"version": result["version"], "status": "collected", "summary": ""})
        self.call("nurse", "POST", path, {"version": collected["version"], "status": "resulted", "summary": ""}, expected=400)
        resulted = self.call("nurse", "POST", path, {"version": collected["version"], "status": "resulted", "summary": "Fictional report without clinical values"})
        review_body = {"version": resulted["version"], "status": "reviewed", "summary": "Reviewed by test veterinarian"}
        for role in ("admin", "nurse", "reception", "billing", "inventory"):
            with self.subTest(reviewer=role):
                self.call(role, "POST", path, review_body, expected=403)
        key = str(uuid.uuid4())
        reviewed = self.call("vet", "POST", path, review_body, key=key)
        self.assertEqual(self.call("vet", "POST", path, review_body, key=key), reviewed)
        self.assertEqual(reviewed["reviewedBy"], self.clients["vet"].user["name"])
        self.assertIsNotNone(reviewed["reviewedAt"])
        self.call("vet", "POST", path, {**review_body, "summary": "Different retry content"}, key=key, expected=409)
        communicated = self.call("nurse", "POST", path, {"version": reviewed["version"], "status": "communicated", "summary": "Fictional owner communication recorded"})
        self.assertEqual(communicated["status"], "communicated")
        self.assertEqual(communicated["reviewedBy"], reviewed["reviewedBy"])
        history = communicated["history"]
        self.assertEqual([event["toStatus"] for event in history], ["ordered", "collected", "resulted", "reviewed", "communicated"])
        original_report = next(event for event in history if event["toStatus"] == "resulted")
        self.assertEqual(original_report["summary"], "Fictional report without clinical values")
        self.assertEqual(history[:len(resulted["history"])], resulted["history"])
        self.assertEqual(next(event for event in history if event["toStatus"] == "reviewed")["summary"], review_body["summary"])
        self.call("vet", "POST", path, {"version": communicated["version"], "status": "resulted", "summary": "Cannot reverse lifecycle"}, expected=409)
        self.call("nurse", "POST", path, {"version": reviewed["version"], "status": "communicated", "summary": "Stale retry with a new key"}, expected=409)
        imported = self.result(admission)
        direct = self.call("nurse", "POST", f"/api/results/{imported['id']}/transition", {"version": imported["version"], "status": "resulted", "summary": "Fictional imported report"})
        self.assertEqual(direct["status"], "resulted")

    def test_040_handover_acceptance_belongs_to_designated_recipient(self) -> None:
        admission = self.encounter()
        path = f"/api/admissions/{admission['id']}/handover"
        handover = self.call("vet", "PUT", path, {"version": 0, "note": "Fictional pending care and result handover", "toStaff": self.clients["nurse"].user["id"]})
        self.assertEqual(handover["toStaff"], self.clients["nurse"].user["name"])
        self.assertIsNone(handover["acceptedAt"])
        for role in ("vet", "nurse2", "admin", "reception"):
            with self.subTest(acceptor=role):
                self.call(role, "POST", path + "/accept", {"version": handover["version"]}, expected=403)
        key = str(uuid.uuid4())
        accepted = self.call("nurse", "POST", path + "/accept", {"version": handover["version"]}, key=key)
        self.assertEqual(accepted["acceptedBy"], self.clients["nurse"].user["name"])
        self.assertIsNotNone(accepted["acceptedAt"])
        self.assertEqual(self.call("nurse", "POST", path + "/accept", {"version": handover["version"]}, key=key), accepted)
        self.call("vet", "PUT", path, {"version": handover["version"], "note": "Stale update", "toStaff": self.clients["nurse2"].user["id"]}, expected=409)
        changed = self.call("vet", "PUT", path, {"version": accepted["version"], "note": "New handover requires fresh acceptance", "toStaff": self.clients["nurse2"].user["id"]})
        self.assertIsNone(changed["acceptedAt"])
        self.assertIsNone(changed["acceptedBy"])
        self.call("nurse", "POST", path + "/accept", {"version": changed["version"]}, expected=403)
        self.call("nurse2", "POST", path + "/accept", {"version": changed["version"]})
        current = self.detail(admission)["handover"]
        self.call("vet", "PUT", path, {"version": current["version"], "note": "Invalid foreign recipient", "toStaff": self.clients["other_vet"].user["id"]}, expected=400)

    def test_041_discharge_checklist_does_not_depart_or_grant_medical_authority(self) -> None:
        admission = self.encounter()
        path = f"/api/admissions/{admission['id']}"
        body = {"version": admission["version"], "medicalApproved": True, "instructionsReady": True, "medicinesReady": True, "followUpAssigned": True, "ownerInformed": True}
        for role in ("admin", "nurse", "reception"):
            with self.subTest(role=role):
                self.call(role, "PUT", path + "/discharge-checklist", body, expected=403)
        prepared = self.checklist(admission, role="nurse", medical=False)
        self.assertIsNone(prepared["dischargedAt"])
        self.call("reception", "POST", path + "/discharge", {"version": prepared["version"], "note": "Checklist incomplete"}, expected=409)
        approved = self.checklist(prepared)
        self.assertIsNone(approved["dischargedAt"])
        self.assertIn(admission["id"], [r["id"] for r in self.call("vet", "GET", "/api/whiteboard")["patients"]])
        departed = self.call("reception", "POST", path + "/discharge", {"version": approved["version"], "note": "Fictional actual departure"})
        self.assertEqual(departed["stage"], "discharged")
        self.assertIsNotNone(departed["dischargedAt"])

    def test_042_departure_preserves_pending_results_and_scheduled_followup(self) -> None:
        admission = self.encounter()
        result = self.result(admission)
        task = self.task(admission, kind="communication", minutes=60)[0]
        approved = self.checklist(admission)
        path = f"/api/admissions/{admission['id']}"
        body = {"version": approved["version"], "note": "Fictional departure with assigned follow-up"}
        key = str(uuid.uuid4())
        departed = self.call("vet", "POST", path + "/discharge", body, key=key)
        self.assertEqual(self.call("vet", "POST", path + "/discharge", body, key=key), departed)
        self.assertNotIn(admission["id"], [r["id"] for r in self.call("vet", "GET", "/api/whiteboard")["patients"]])
        followups = self.call("vet", "GET", "/api/follow-ups")
        pending = next(r for r in followups if r["id"] == admission["id"])
        self.assertEqual(next(r for r in pending["results"] if r["id"] == result["id"])["status"], "ordered")
        self.assertEqual(next(r for r in pending["tasks"] if r["id"] == task["id"])["status"], "scheduled")
        self.call("vet", "POST", path + "/tasks", {"name": "Cannot add new inpatient care", "kind": "observation", "dueAt": iso(self.clock())}, expected=409)
        self.call("vet", "PATCH", path, self.patch(departed, stage="active_care"), expected=409)
        for status, role in (("resulted", "nurse"), ("reviewed", "vet"), ("communicated", "nurse")):
            result = self.call(role, "POST", f"/api/results/{result['id']}/transition", {"version": result["version"], "status": status, "summary": "Fictional post-departure follow-up"})
        self.assertIn(admission["id"], [r["id"] for r in self.call("vet", "GET", "/api/follow-ups")])
        self.call("nurse", "POST", f"/api/tasks/{task['id']}/outcome", {"version": task["version"], "status": "completed", "actualAt": iso(self.clock()), "note": "Fictional follow-up performed"})
        self.assertNotIn(admission["id"], [r["id"] for r in self.call("vet", "GET", "/api/follow-ups")])
        persisted = self.detail(admission)
        self.assertEqual(persisted["stage"], "discharged")
        replacement = self.encounter(ward=admission["ward"], bed=admission["bed"])
        self.assertNotEqual(replacement["id"], admission["id"])

    def test_043_routine_departure_blocks_overdue_care_and_unowned_results(self) -> None:
        admission = self.encounter(assigned=False)
        task = self.task(admission, minutes=-1)[0]
        self.result(admission)
        approved = self.checklist(admission)
        path = f"/api/admissions/{admission['id']}"
        self.call("vet", "POST", path + "/discharge", {"version": approved["version"], "note": "Overdue care unresolved"}, expected=409)
        self.call("nurse", "POST", f"/api/tasks/{task['id']}/outcome", {"version": task["version"], "status": "not_performed", "actualAt": iso(self.clock()), "note": "Explicit fictional exception; retained in care history"})
        self.call("vet", "POST", path + "/discharge", {"version": approved["version"], "note": "Result ownership unresolved"}, expected=409)
        assigned = self.call("vet", "PATCH", path, self.patch(approved, attending=self.clients["vet"].user["id"]))
        departed = self.call("vet", "POST", path + "/discharge", {"version": assigned["version"], "note": "Assigned veterinary follow-up"})
        self.assertEqual(departed["stage"], "discharged")

    def test_044_exceptional_departure_is_vet_only_and_preserves_unresolved_work(self) -> None:
        for disposition in ("transfer", "against_advice", "deceased"):
            with self.subTest(disposition=disposition):
                admission = self.encounter(assigned=False)
                task = self.task(admission, minutes=-1)[0]
                result = self.result(admission)
                path = f"/api/admissions/{admission['id']}/discharge"
                body = {"version": admission["version"], "disposition": disposition, "note": "Fictional exceptional departure; follow-up retained"}
                self.call("vet", "POST", path, {**body, "disposition": "invalid"}, expected=400)
                self.call("vet", "POST", path, {**body, "note": "   "}, expected=400)
                for role in ("admin", "nurse", "reception"):
                    with self.subTest(role=role):
                        self.call(role, "POST", path, body, expected=403)
                departed = self.call("vet", "POST", path, body)
                self.assertEqual(departed["stage"], "discharged")
                self.assertEqual(departed["disposition"], disposition)
                self.assertEqual(departed["departureNote"], body["note"])
                self.assertEqual(departed["attending"], self.clients["vet"].user["name"])
                self.assertEqual(departed["condition"], "not_assessed")
                self.assertFalse(departed["discharge"]["medicalApproved"])
                self.assertNotIn(admission["id"], [r["id"] for r in self.call("vet", "GET", "/api/whiteboard")["patients"]])
                followup = next(r for r in self.call("vet", "GET", "/api/follow-ups") if r["id"] == admission["id"])
                saved_task = next(r for r in followup["tasks"] if r["id"] == task["id"])
                self.assertEqual(saved_task["status"], "scheduled")
                self.assertIsNone(saved_task["actualAt"])
                self.assertEqual(next(r for r in followup["results"] if r["id"] == result["id"])["status"], "ordered")
                actual = iso(self.clock())
                self.call("nurse", "POST", f"/api/tasks/{task['id']}/outcome", {"version": task["version"], "status": "completed", "actualAt": actual, "note": "Cannot fabricate inpatient performance after departure"}, expected=400)
                reconciled = self.call("nurse", "POST", f"/api/tasks/{task['id']}/outcome", {"version": task["version"], "status": "not_performed", "actualAt": actual, "note": "Explicitly reconciled after exceptional departure"})
                self.assertEqual(reconciled["status"], "not_performed")
                self.assertIn(admission["id"], [r["id"] for r in self.call("vet", "GET", "/api/follow-ups")])

    def test_050_all_sixty_catalog_modules_create_read_update_and_validate(self) -> None:
        catalog = self.call("admin", "GET", "/api/modules")
        self.assertEqual(len(catalog), 60)
        self.assertEqual(catalog, self.catalog)
        self.assertEqual(len({m["id"] for m in catalog}), 60)
        for module in catalog:
            with self.subTest(module=module["id"]):
                path = f"/api/modules/{module['id']}/records"
                body = self.module_body(module)
                record = self.call("admin", "POST", path, body, expected=(200, 201))
                self.created("module_records")
                self.assertEqual(record["data"], body["data"])
                self.assertEqual(record["moduleId"], module["id"])
                found = next(r for r in self.call("admin", "GET", path) if r["id"] == record["id"])
                self.assertEqual(found, record)
                if module["id"] != "appointments":
                    url = f"{path}/{record['id']}/transactions"
                    view = self.call("admin", "GET", url)
                    self.assertEqual((view["step"], view["version"], view["history"]), (0, 1, []))
                    if not view["actions"]:
                        view = self.call("vet", "GET", url)
                    self.assertTrue(view["actions"], module["id"])
                changed = {**body, "version": record["version"], "title": body["title"] + " updated", "status": module["states"][-1]}
                updated = self.call("admin", "PUT", path + "/" + record["id"], changed)
                self.assertEqual(updated["version"], record["version"] + 1)
                self.assertEqual(updated["title"], changed["title"])
                self.assertEqual(updated["status"], changed["status"])
                saved = next(r for r in self.call("admin", "GET", path) if r["id"] == record["id"])
                self.assertEqual(saved, updated)
                self.call("admin", "PUT", path + "/" + record["id"], changed, expected=409)
                self.call("admin", "POST", path, {**body, "status": "unknown_state"}, expected=400)
                self.call("admin", "POST", path, {**body, "data": {**body["data"], "unlisted_field": "rejected"}}, expected=400)
                required = next((f for f in module["fields"] if f.get("required")), None)
                if required:
                    incomplete = dict(body["data"])
                    del incomplete[required["key"]]
                    self.call("admin", "POST", path, {**body, "data": incomplete}, expected=400)

    def test_051_register_schema_rejects_wrong_types_and_invalid_options(self) -> None:
        invalid_values: dict[str, Any] = {"text": 17, "textarea": [], "number": "1.25", "checkbox": "false", "date": "2026-99-99", "datetime": "tomorrow", "select": "__not_an_option__"}
        covered: set[str] = set()
        for module in self.catalog:
            for definition in module["fields"]:
                kind = definition["type"]
                if kind in covered:
                    continue
                with self.subTest(field_type=kind):
                    body = self.module_body(module)
                    body["data"][definition["key"]] = invalid_values[kind]
                    self.call("admin", "POST", f"/api/modules/{module['id']}/records", body, expected=400)
                    covered.add(kind)
        self.assertEqual(covered, set(invalid_values))

    def test_052_register_tenant_role_and_module_boundaries(self) -> None:
        module = next(m for m in self.catalog if m["id"] == "clients")
        body = self.module_body(module)
        path = "/api/modules/clients/records"
        record = self.call("admin", "POST", path, body)
        self.assertNotIn(record["id"], [r["id"] for r in self.call("other_admin", "GET", path)])
        self.call("other_admin", "PUT", path + "/" + record["id"], {**body, "version": record["version"]}, expected=404)
        other_module = next(m for m in self.catalog if m["id"] == "patients")
        self.call("admin", "PUT", f"/api/modules/patients/records/{record['id']}", {**self.module_body(other_module), "version": record["version"]}, expected=404)
        self.call("admin", "GET", "/api/modules/not_a_module/records", expected=404)
        self.call("admin", "POST", "/api/modules/not_a_module/records", body, expected=404)
        for module_id, denied_role in (("consultations", "reception"), ("consultations", "billing"), ("invoices", "inventory"), ("platform_operations", "nurse")):
            with self.subTest(module=module_id, role=denied_role):
                target = next(m for m in self.catalog if m["id"] == module_id)
                self.call(denied_role, "POST", f"/api/modules/{module_id}/records", self.module_body(target), expected=403)

    def test_053_generic_registers_do_not_change_canonical_clinical_records(self) -> None:
        admission = self.encounter()
        before = self.detail(admission)
        for module_id in ("patients", "inpatient_admissions", "medication_administrations", "discharges", "users_permissions"):
            with self.subTest(module=module_id):
                module = next(m for m in self.catalog if m["id"] == module_id)
                body = self.module_body(module)
                body["title"] = admission["id"]
                body["status"] = module["states"][-1]
                self.call("admin", "POST", f"/api/modules/{module_id}/records", body)
        after = self.detail(admission)
        self.assertEqual(after, before)
        self.assertEqual(self.call("admin", "GET", "/api/auth/me")["user"]["role"], "admin")
        self.assertFalse(self.call("admin", "GET", "/api/operations")["externalIntegrationsConnected"])

    def test_053b_explicit_register_execution_and_replay(self) -> None:
        path = "/api/modules/clients/records"
        name = self.new_name("linked owner")
        record = self.call("admin", "POST", path, {
            "title": name, "status": "draft",
            "data": {"display_name": name, "party_type": "Person"},
        })
        url = f"{path}/{record['id']}/transactions"
        command = {"version": 1, "step": 0, "action": "owner", "note": "Checked source"}
        self.assertEqual(self.call("admin", "GET", url)["history"], [])
        self.assertEqual(self.call("billing", "GET", url)["actions"], [])
        self.call("other_admin", "GET", url, expected=404)
        self.call("other_admin", "POST", url, command, expected=404)
        self.call("billing", "POST", url, command, expected=403)
        self.call("admin", "POST", url, {**command, "version": 2}, expected=409)
        key = str(uuid.uuid4())
        saved = self.call("admin", "POST", url, command, key=key)
        self.assertEqual(self.call("admin", "POST", url, command, key=key), saved)
        self.call("admin", "POST", url, {**command, "note": "Changed"}, key=key, expected=409)
        self.call("admin", "POST", url, command, expected=409)
        view = self.call("admin", "GET", url)
        self.assertEqual(view["step"], 1)
        self.assertEqual(view["actions"], [])
        self.assertEqual(view["history"][0]["id"], saved["id"])
        self.assertEqual([o["id"] for o in self.call("admin", "GET", "/api/owners") if o["name"] == name], [saved["id"]])

    def test_053c_register_queue_and_racing_commands(self) -> None:
        title = self.new_name("problem")
        path = "/api/modules/problems/records"
        doc = self.call("vet", "POST", path, {
            "title": title, "status": "suspected",
            "data": {"patient_id": self.animal()["id"], "problem": title,
                     "responsible_staff_id": self.clients["vet"].user["id"]},
        })
        url = f"{path}/{doc['id']}/transactions"
        start = {"version": 1, "step": 0, "action": "confirmProblem", "note": "Fictional example"}
        def confirm(_: int) -> int:
            return self.clients["vet"].request("POST", url, start, key=str(uuid.uuid4())).status
        with ThreadPoolExecutor(max_workers=2) as pool:
            self.assertEqual(sorted(pool.map(confirm, range(2))), [200, 409])
        queue = "/api/register-tasks?page=0&q=" + title
        self.assertEqual([r["id"] for r in self.call("vet", "GET", queue)["items"]], [doc["id"]])
        self.assertEqual(self.call("nurse", "GET", queue)["items"], [])
        self.assertEqual(self.call("other_admin", "GET", queue)["items"], [])
        self.call("vet", "POST", url, {**start, "step": 1, "action": "resolveProblem"})
        self.assertEqual(self.call("vet", "GET", queue)["items"], [])

    def test_053d_operations_access_replay_and_public_intake(self) -> None:
        branch = self.clients["admin"].tenant["id"]
        query, save, public = "/api/clinic/query", "/api/clinic/command", "/api/clinic/public"
        self.call("vet", "POST", query, {"branch": branch, "action": "payHistory"}, expected=403)
        self.call("admin", "POST", query, {"branch": branch, "action": "branches"}, csrf=False, expected=403)
        self.call("other_admin", "POST", query, {"branch": branch, "action": "patient"}, expected=403)
        name = self.new_name("visit")
        body = {"action": "form", "branch": branch, "reference": name, "body": "History\nFindings"}
        key = str(uuid.uuid4())
        created = self.call("admin", "POST", save, body, key=key)
        self.assertEqual(created, self.call("admin", "POST", save, body, key=key))
        self.call("admin", "POST", save, {**body, "reference": "changed"}, key=key, expected=409)
        page = self.call("vet", "POST", query, {"branch": branch, "action": "forms", "q": name})
        self.assertEqual([entry["id"] for entry in page["items"]], [created["id"]])
        publication = {**body, "action": "publish", "body": "Demo consultations"}
        key = str(uuid.uuid4())
        result = self.call("admin", "POST", save, publication, key=key)
        self.assertNotIn("code", self.call("admin", "POST", save, publication, key=key))
        anonymous = ApiClient(self.clients["admin"].base)
        read = {"code": result["code"], "action": "page"}
        site = anonymous.request("POST", public, read)
        self.assertEqual(site.status, 200)
        self.assertEqual(site.body["name"], name)
        self.assertNotIn("items", site.body)
        self.assertFalse(site.body.get("online"))
        slots = {**read, "action": "slots", "day": site.body["day"]}
        self.assertEqual(anonymous.request("POST", public, slots).status, 404)
        request = {**read, "action": "request", "name": name, "animal": "Demo", "day": site.body["day"],
                   "contact": "000000", "reason": "Visit", "consent": True, "key": str(uuid.uuid4())}
        for _ in range(2):
            self.assertEqual(anonymous.request("POST", public, request).body, {"state": "requested"})
        leads = self.call("admin", "POST", query, {"branch": branch, "action": "leads", "q": name})
        self.assertEqual(len(leads["items"]), 1)
        self.call("admin", "POST", save, {"branch": branch, "action": "unpublish"})
        self.assertEqual(anonymous.request("POST", public, read).status, 404)

    def test_053e_expansion_queries_are_role_and_branch_scoped(self) -> None:
        branch = self.clients["admin"].tenant["id"]
        for area, action, allowed, denied in (
            ("clinical", "patients", "vet", "billing"),
            ("checkout", "retail", "billing", "vet"),
            ("finance", "accounts", "billing", "nurse"),
            ("office", "rules", "admin", "reception"),
            ("ward", "visits", "vet", "billing"),
            ("supply", "orders", "admin", "vet"),
            ("settlements", "credits", "billing", "nurse"),
        ):
            with self.subTest(area=area):
                path = f"/api/expansion/{area}/query"
                body = {"branch": branch, "action": action, "q": "", "offset": 0}
                response = self.call(allowed, "POST", path, body, auto_key=False, api_version=2)
                self.assertTrue(response["success"])
                self.assertEqual(response["code"], "OK")
                page = response["data"]
                self.assertIsInstance(page["items"], list)
                self.assertLessEqual(len(page["items"]), 50)
                self.assertIsInstance(page["more"], bool)
                self.call(denied, "POST", path, body, expected=403)
                self.call("other_admin", "POST", path, body, expected=403)
        query = "/api/expansion/clinical/query"
        body = {"branch": branch, "action": "patients"}
        self.assertEqual(ApiClient(self.base).request("POST", query, body).status, 401)
        self.call("vet", "POST", query, body, csrf=False, expected=403)
        self.call("vet", "POST", "/api/expansion/unknown/query", body, expected=404)
        for invalid in ({"branch": "invalid"}, {"action": "patients "}, {"offset": -1}, {"offset": 1000001},
                        {"offset": "1"}, {"offset": 1.5}, {"offset": None},
                        {"actor": self.clients["admin"].user["id"]}, {"tenant": self.clients["other_vet"].tenant["id"]}):
            self.call("vet", "POST", query, {**body, **invalid}, expected=400)

    def test_053f_expansion_observation_and_command_replay(self) -> None:
        branch = self.clients["admin"].tenant["id"]
        path = "/api/expansion/clinical/command"
        stay = self.encounter()
        body = {"action": "observe", "branch": branch, "id": stay["id"], "version": stay["version"],
                "pulse": 80, "note": self.new_name("observation")}
        self.call("billing", "POST", path, body, expected=403)
        self.call("other_vet", "POST", path, body, expected=403)
        self.call("nurse", "POST", path, body, expected=403, csrf=False)
        self.call("nurse", "POST", path, body, expected=400, auto_key=False)
        self.call("nurse", "POST", path, {**body, "actor": self.clients["vet"].user["id"]}, expected=400)
        self.call("nurse", "POST", path, {**body, "tenant": self.clients["other_vet"].tenant["id"]}, expected=400)
        key = str(uuid.uuid4())
        result = self.call("nurse", "POST", path, body, key=key)
        self.assertEqual(self.call("nurse", "POST", path, body, key=key), result)
        self.call("nurse", "POST", path, {**body, "pulse": 82}, key=key, expected=409)
        self.call("vet", "POST", path, body, key=key, expected=409)
        self.call("nurse", "POST", path, body, expected=409)  # Stale admission version
        page = self.call("vet", "POST", "/api/expansion/clinical/query", {
            "branch": branch, "action": "observations", "id": stay["id"], "q": body["note"],
        })
        self.assertEqual([row["id"] for row in page["items"]], [result["id"]])
        for area, action in (("checkout", "checkout"), ("finance", "assign"), ("office", "rule")):
            with self.subTest(area=area):
                self.call("nurse", "POST", f"/api/expansion/{area}/command",
                          {"branch": branch, "action": action}, expected=403)

    def test_053g_expansion_portal_secret_and_revocation(self) -> None:
        branch = self.clients["admin"].tenant["id"]
        patient = self.animal()
        path, public = "/api/expansion/office/command", "/api/clinic/public"
        body = {"branch": branch, "action": "portal", "patient": patient["id"], "evidence": "Fictional check"}
        self.call("billing", "POST", path, body, expected=403)
        self.call("other_admin", "POST", path, {**body, "branch": self.clients["other_admin"].tenant["id"]},
                  expected=403)
        key = str(uuid.uuid4())
        issued = self.call("vet", "POST", path, body, key=key)
        SECRET_VALUES.add(issued["code"])
        replay = self.call("vet", "POST", path, body, key=key)
        self.assertEqual(replay["id"], issued["id"])
        self.assertNotIn("code", replay)
        guest = ApiClient(self.base)
        read = {"action": "page", "code": issued["code"]}
        response = guest.request("POST", public, read)
        self.assertEqual(response.status, 200)
        self.assertEqual(response.body["type"], "portal")
        self.assertEqual(response.body["name"], patient["name"])
        self.assertTrue({"alerts", "code", "token", "owner", "notes"}.isdisjoint(response.body))
        self.call("vet", "POST", path, {**body, "action": "revokePortal"})
        self.assertEqual(guest.request("POST", public, read).status, 404)

    def test_053h_internal_providers_require_independent_credentials(self) -> None:
        # A clinic admin cookie and CSRF token cannot authorize service callbacks.
        # The public nginx frontend hides these routes with a non-JSON 404.
        admin = self.clients["admin"]
        for area in ("terminal", "dispatch", "statement", "settlement", "diagnostics"):
            with self.subTest(provider=area):
                request = urllib.request.Request(
                    f"{admin.base}/api/internal/{area}", data=b"{}", method="POST",
                    headers={"Content-Type": "application/json", "X-CSRF-Token": admin.csrf},
                )
                with self.assertRaises(urllib.error.HTTPError) as denied:
                    with admin.opener.open(request, timeout=20):
                        pass
                with denied.exception as error:
                    if error.headers.get_content_type() == "application/json":
                        self.assertEqual(error.code, 403)
                    else:
                        self.assertEqual(error.code, 404)
        if not self.settings.get("VET_TERMINAL_KEY"):
            # An unconfigured terminal must reject requests before any invoice lookup or reservation.
            self.call("billing", "POST", "/api/expansion/checkout/command", {
                "branch": admin.tenant["id"], "action": "terminal", "invoice": str(uuid.uuid4()), "version": 1,
            }, expected=403)

    def test_054_appointment_validation_and_clinic_boundaries(self) -> None:
        path = "/api/modules/appointments/records"
        module = next(m for m in self.catalog if m["id"] == "appointments")
        body = self.module_body(module)
        client = self.clients["admin"]
        cases = (
            ("duration_minutes", 1.25, "DURATION_INVALID"),
            ("patient_id", self.animal(role="other_admin")["id"], "VISIT_PATIENT_INVALID"),
            ("clinician_id", self.clients["other_vet"].user["id"], "CLINICIAN_INVALID"),
        )
        for field_name, value, code in cases:
            with self.subTest(field=field_name):
                invalid = {**body, "data": {**body["data"], field_name: value}}
                response = client.request("POST", path, invalid, key=str(uuid.uuid4()), api_version=2)
                self.assertEqual(response.status, 400)
                self.assertEqual(response.body["code"], code)
                self.assertEqual(response.body["errors"][0]["field"], f"data.{field_name}")

        # A rejected request must not reserve the slot. A second booking must conflict.
        saved = self.call("admin", "POST", path, body, api_version=2)
        self.created("module_records")
        self.assertEqual(saved["code"], "APPT_CREATED")
        record = saved["data"]
        duplicate = client.request("POST", path, body, key=str(uuid.uuid4()), api_version=2)
        self.assertEqual(duplicate.status, 409)
        self.assertEqual(duplicate.body["code"], "APPT_SLOT_UNAVAILABLE")
        self.assertEqual(duplicate.body["errors"][0]["field"], "data.starts_at")
        matches = [r["id"] for r in self.call("admin", "GET", path) if r["title"] == body["title"]]
        self.assertEqual(matches, [record["id"]])
        self.call("admin", "PUT", f"{path}/{record['id']}",
                  {**body, "version": record["version"], "status": "cancelled"})

    def test_060_audit_is_attributable_tenant_scoped_and_read_only(self) -> None:
        own, other = self.owner(), self.owner("other_admin")
        audit = self.call("admin", "GET", "/api/audit")
        own_event = next(r for r in audit if r["entityId"] == own["id"])
        self.assertEqual(own_event["action"], "owner.created")
        self.assertEqual(own_event["actor"], self.clients["admin"].user["name"])
        self.assertNotIn(other["id"], [r["entityId"] for r in audit])
        other_audit = self.call("other_admin", "GET", "/api/audit")
        self.assertNotIn(own["id"], [r["entityId"] for r in other_audit])
        self.call("nurse", "GET", "/api/audit", expected=403)
        self.call("reception", "GET", "/api/audit", expected=403)
        self.call("admin", "POST", "/api/audit", {"action": "fabricated"}, expected=405)

    def test_061_health_is_public_and_operational_status_does_not_claim_integrations(self) -> None:
        response = ApiClient(self.base).request("GET", "/api/health")
        self.assertEqual(response.status, 200)
        self.assertEqual(response.body["status"], "ok")
        self.assertTrue(response.body.get("version"))
        self.assertTrue(set(response.body).issubset({"status", "version"}))
        operations = self.call("admin", "GET", "/api/operations")
        self.assertIs(operations["externalIntegrationsConnected"], False)
        self.call("nurse", "GET", "/api/operations", expected=403)

    def test_088_clinic_masters_permissions_versions_parents_and_audit(self) -> None:
        species = "/api/masters/species"
        breeds = "/api/masters/breeds"
        code = "QA" + uuid.uuid4().hex[:10].upper()
        body = {"name": "Species " + code, "code": code, "active": True}
        self.call("vet", "POST", species, body, expected=403)
        self.call("admin", "POST", species, body, auto_key=False, expected=400)
        key = str(uuid.uuid4())
        row = self.call("admin", "POST", species, body, key=key)
        self.assertEqual(self.call("admin", "POST", species, body, key=key), row)
        self.call("admin", "POST", species, dict(body, code=code.lower()), expected=409)
        self.call("admin", "POST", species, dict(body, code=code+"X", name=body["name"].lower()), expected=409)
        self.assertIn(row, self.call("vet", "GET", species))
        self.assertNotIn(row["id"], [r["id"] for r in self.call("other_admin", "GET", species)])
        target = species + "/" + row["id"]
        disable = dict(body, version=row["version"], active=False)
        self.call("other_admin", "PUT", target, disable, expected=404)
        self.call("nurse", "PUT", target, disable, expected=403)
        child = dict(body, name="Breed " + code, parentId=row["id"])
        self.call("other_admin", "POST", breeds, child, expected=400)
        self.call("admin", "POST", "/api/masters/kennels", child, expected=400)
        breed = self.call("admin", "POST", breeds, child)
        self.assertEqual(breed["parentName"], row["name"])
        self.call("admin", "PUT", target, disable, expected=409)
        self.call("admin", "PUT", breeds + "/" + breed["id"], dict(child, version=1, active=False))
        updated = self.call("admin", "PUT", target, disable)
        self.assertEqual(updated["version"], row["version"] + 1)
        self.call("admin", "PUT", target, disable, expected=409)
        self.assertNotIn(row["id"], [r["id"] for r in self.call("vet", "GET", species)])
        self.call("admin", "PUT", breeds + "/" + breed["id"], dict(child, version=2), expected=400)
        self.call("admin", "POST", "/api/masters/taxes", dict(body, amount=100.01), expected=400)
        self.call("admin", "POST", "/api/masters/discounts", dict(body, amount=1.555), expected=400)
        self.call("admin", "GET", "/api/masters/no_such_kind", expected=404)
        actions = [r["action"] for r in self.call("admin", "GET", "/api/audit") if r["entityId"] == row["id"]]
        self.assertCountEqual(actions, ["master.created", "master.deactivated"])

    def test_089_paged_reads_and_signed_revision_history(self) -> None:
        path = "/api/modules/clients/records"
        module = next(m for m in self.catalog if m["id"] == "clients")
        unique = uuid.uuid4().hex
        ids = {self.call("admin", "POST", path, {**self.module_body(module), "title": unique + str(i)})["id"] for i in range(3)}
        first, last = [self.call("admin", "GET", f"{path}?page={page}&size=2&q={unique}") for page in (0, 1)]
        self.assertTrue(first["more"])
        self.assertFalse(last["more"])
        self.assertEqual(ids, {r["id"] for r in first["items"] + last["items"]})
        self.assertEqual(self.call("other_admin", "GET", path+"?page=0&q="+unique)["items"], [])
        for suffix in ("?size=0", "?page=-1", "?size=501", "?tenantId=1"):
            self.call("admin", "GET", path+suffix, expected=400)
        for endpoint in ("/api/owners","/api/animals","/api/audit","/api/follow-ups","/api/masters/departments"):
            page = self.call("admin", "GET", endpoint+"?page=0&size=1")
            self.assertLessEqual(len(page["items"]), 1)
            self.assertIn("more", page)
        self.assertEqual(self.call("admin", "GET", "/api/ready")["status"], "ready")
        path = "/api/modules/consultations/records"
        body = {**self.module_body(next(m for m in self.catalog if m["id"] == "consultations")), "status":"signed"}
        self.call("nurse", "POST", path, body, expected=403)
        signed = self.call("vet", "POST", path, body)
        uri = path + "/" + signed["id"]
        for role in ("billing","inventory","reception"):
            for endpoint in (path,uri,uri+"/revisions"):
                self.call(role,"GET",endpoint,expected=403)
        change = {**body,"status":"amended","version":signed["version"],"title":"Corrected"}
        self.call("vet","PUT",uri,change,expected=400)
        change["amendmentReason"] = "Corrected heading"
        self.call("vet","PUT",uri,{**change,"status":"draft"},expected=409)
        self.call("vet","PUT",uri,change)
        history = self.call("vet","GET",uri+"/revisions?page=0")["items"]
        self.assertEqual([r["title"] for r in history], ["Corrected", body["title"]])
        self.assertEqual(history[0]["reason"],change["amendmentReason"])
        self.assertEqual(self.call("other_admin","GET",uri+"/revisions"),[])
        event = self.call("admin","GET","/api/audit?page=0&q="+signed["id"])["items"][0]
        self.assertEqual(event["actorId"],self.clients["vet"].user["id"])
        self.assertTrue(event["requestId"])
        self.assertEqual(event["requestId"],history[0]["requestId"])

    def test_089_workspace_projection_and_bounded_parallel_reads(self) -> None:
        for role in ("admin","vet","nurse","billing","inventory","reception"):
            original = self.call(role,"GET","/api/work")
            section = next(iter(original["forms"]))
            page = self.call(role,"GET",f"/api/work?section={section}&page=0")
            self.assertEqual(original["forms"],page["forms"])
            self.assertLessEqual(len(page["rows"]),200)
            self.assertNotIn("history",page)
            if page["rows"]:
                row_id = page["rows"][0]["id"]
                events = self.call(role,"GET","/api/work/"+row_id+"/history?page=0")
                self.assertTrue(all(x["id"]==row_id for x in events["items"]))
        self.call("nurse","GET","/api/work?section=payroll&page=0",expected=403)
        def read(idx: int) -> float:
            client = self.clients[("admin","vet","nurse","other_admin")[idx%4]].clone()
            start = time.monotonic()
            response = client.request("GET","/api/whiteboard?page=0&size=25",api_version=2)
            self.assertEqual(response.status,200)
            self.assertLessEqual(len(response.body["data"]["patients"]),25)
            return (time.monotonic()-start)*1000
        levels = [16]
        if os.environ.get("VET_COMPOSE_CHECK") == "1" and self.base == "http://127.0.0.1:8080":
            levels.extend([32, 4])  # Exercise more readers than pool slots, then verify recovery.
        for workers in levels:
            time.sleep(2)
            with ThreadPoolExecutor(max_workers=workers) as pool:
                timings = sorted(pool.map(read, range(64)))
            print(f"Parallel read smoke test, {workers} workers and 64 requests, "
                  f"p95 {timings[60]:.1f}ms, max {timings[-1]:.1f}ms")
        time.sleep(1)

    def test_089_audit_privacy_and_catalog_visibility(self) -> None:
        for role in ("admin", "vet", "nurse", "reception", "billing", "inventory"):
            with self.subTest(role=role):
                visible = {m["id"] for m in self.call(role, "GET", "/api/modules")}
                self.assertEqual("consultations" in visible, role in ("admin", "vet", "nurse"))
                self.assertEqual("platform_operations" in visible, role == "admin")
                self.assertEqual("invoices" in visible, role in ("admin", "billing", "vet"))

        stay = self.encounter()
        marker = uuid.uuid4().hex
        self.call("vet", "POST", f"/api/admissions/{stay['id']}/condition",
                  {"version": stay["version"], "condition": "stable", "note": marker})
        page = self.call("admin", "GET", "/api/audit?page=0&q=" + stay["id"])
        event = next(row for row in page["items"] if row["action"] == "condition.assessed")
        self.assertTrue(event["hasDetail"])
        self.assertNotIn(marker, str(page))
        self.assertEqual(self.call("vet", "GET", "/api/audit?page=0&q=" + marker)["items"], [])
        path = f"/api/audit/{event['id']}/detail"
        self.assertIn(marker, self.call("vet", "GET", path)["summary"])
        self.call("nurse", "GET", path, expected=403)
        self.call("other_admin", "GET", path, expected=404)

    def hospital_master(self, kind):
        code = "QA" + uuid.uuid4().hex[:10].upper()
        return self.call("admin", "POST", "/api/masters/" + kind,
                         {"name": kind + " " + code, "code": code, "active": True})["id"]

    def test_089_owner_booking_reminder_and_revocation(self):
        pet = self.animal()
        path = f"/api/animals/{pet['id']}/booking-access"
        start = (self.clock() + dt.timedelta(days=23)).replace(hour=4, minute=0, second=0, microsecond=0)
        day = start.date().isoformat()
        self.call("admin", "POST", "/api/work/shift", {"fields": {
            "branch": self.clients["admin"].tenant["id"], "provider": self.clients["vet2"].user["id"],
            "start": iso(start), "end": iso(start + dt.timedelta(hours=2)), "minutes": 30, "weeks": 1}})
        self.call("billing", "POST", path, {"action": "issue"}, expected=403)
        self.call("other_admin", "POST", path, {"action": "issue"}, expected=404)
        key = str(uuid.uuid4())
        code = self.call("reception", "POST", path, {"action": "issue"}, key=key)["code"]
        self.assertNotIn("code", self.call("reception", "POST", path, {"action": "issue"}, key=key))
        owner = ApiClient(self.base)
        def request(action, expected=200, **fields):
            reply = owner.request("POST", "/api/owner-booking", {"code": code, "action": action, **fields})
            self.assertEqual(reply.status, expected, reply.diagnostic())
            self.assertNotIn(code, str(reply.body))
            return reply.body
        request("slots", 400, day="2027-02-29")
        choices = request("slots", day=day)
        self.assertEqual(choices["patient"], pet["name"])
        first = choices["slots"][0]
        self.assertEqual(set(first), {"doctor","starts","minutes","shift"})
        slot = dict(day=day, starts=first["starts"], shift=first["shift"])
        booked = request("book", **slot)
        self.assertEqual(booked["state"], "confirmed")
        self.assertEqual(booked, request("book", **slot))
        def appointment():
            return next(v for v in self.call("vet", "GET", "/api/schedule/" + day)["items"]
                        if v["data"]["patient_id"] == pet["id"])
        visit = appointment()
        ref = dict(visitId=visit["id"], version=visit["version"])
        self.call("reception", "POST", path, dict(ref, action="remind", channel="Phone", consent="Test consent"))
        code = self.call("vet", "POST", path, dict(ref, action="issue"))["code"]
        last = request("slots", day=day)["slots"][-1]
        request("book", day=day, starts=last["starts"], shift=last["shift"])
        visit = appointment()
        self.assertGreater(visit["version"], ref["version"])
        ref["version"] = visit["version"]
        code = self.call("vet", "POST", path, dict(ref, action="issue"))["code"]
        self.assertEqual(request("cancel")["state"], "cancelled")
        code = self.call("vet", "POST", path, {"action":"issue"})["code"]
        self.call("vet", "POST", path, {"action":"revoke"})
        request("slots", 404)

    def test_089_linked_admission_measurements_and_signed_notes(self):
        path = "/api/modules/appointments/records"
        body = self.module_body(next(m for m in self.catalog if m["id"] == "appointments"))
        body["data"]["starts_at"] = iso(self.clock() + dt.timedelta(days=11))
        body["status"] = "confirmed"
        v = self.call("admin", "POST", path, body)
        data = body["data"]
        draft = dict(animalId=data["patient_id"], visitId=v["id"], ward="Test", bed=self.new_name("bed"),
                     reason="Synthetic visit", attending=self.clients["vet"].user["id"])
        self.call("vet", "POST", "/api/admissions", draft, expected=409)
        arrived = self.call("admin", "PUT", path + "/" + v["id"], dict(body,version=v["version"],status="arrived"))
        stay = self.call("vet", "POST", "/api/admissions", draft)
        self.assertEqual(stay["visitId"], v["id"])
        api = "/api/admissions/" + stay["id"]
        observations = api + "/observations"
        payload = dict(version=stay["version"], pulse=70, temperatureC=38.1, note="Synthetic entry")
        self.call("reception", "POST", observations, payload, expected=403)
        self.call("nurse", "POST", observations, dict(payload,pulse=-5), expected=400)
        key = str(uuid.uuid4())
        reading = self.call("nurse", "POST", observations, payload, key=key)
        self.assertEqual(reading, self.call("nurse", "POST", observations, payload, key=key))
        self.call("vet", "POST", observations, payload, expected=409)
        self.call("other_vet", "GET", observations, expected=404)
        self.call("billing", "GET", observations, expected=403)
        saved = self.call("vet", "GET", observations + "?page=0&size=1")["items"]
        self.assertEqual([r["id"] for r in saved], [reading["id"]])
        self.assertEqual(saved[0]["values"]["pulse"], 70)
        fields = dict(patient=data["patient_id"], branch=data["branch_id"], provider=data["clinician_id"])
        url = "/api/work/encounter"
        patient = self.call("vet", "GET", f"/api/animals/{data['patient_id']}/chart")["patient"]
        observed = dict(visitId=v["id"], visitVersion=arrived["version"], patientVersion=patient["version"],
                        fields=dict(fields, name="Consultation", body="Original"))
        for field in ("visitVersion", "patientVersion"):
            self.call("vet", "POST", url, {**observed, field: observed[field] + 1}, expected=409)
        entry = self.call("vet", "POST", url, observed)
        note = dict(body="History",objective="Exam",assessment="Review",plan="Follow up")
        self.call("vet", "POST", url, dict(id=entry["id"],version=1,move="revise",reason="Updated",note=note))
        self.call("nurse", "POST", url, dict(id=entry["id"],version=2,move="signed"), expected=403)
        self.call("vet", "POST", api + "/discharge", dict(version=self.detail(stay)["version"],note="Open note"),expected=409)
        self.call("vet", "POST", url, dict(id=entry["id"],version=2,move="signed"))
        amendment = dict(id=entry["id"],version=3,move="addendum",reason="Additional information")
        self.call("nurse","POST",url,amendment,expected=403)
        self.call("vet","POST",url,amendment)
        self.call("vet","POST",url,amendment,expected=409)
        history = self.call("vet","GET","/api/work/"+entry["id"]+"/history?page=0&size=10")["items"]
        self.assertEqual(history[0]["event"],"addendum")
        self.assertEqual(history[0]["note"]["plan"],"Follow up")
        self.assertTrue(history[0]["requestId"])
        lab = self.call("vet","POST","/api/work/lab",dict(visitId=v["id"],fields=dict(fields,
            name=self.new_name("lab"),test=self.hospital_master("tests"),specimen=self.hospital_master("specimens"))))
        for version, step in enumerate(["collected","recollect","collected","processing"],1):
            command = dict(id=lab["id"],version=version,move=step)
            if step=="recollect":
                command["reason"]="Specimen rejected"
            self.call("vet","POST","/api/work/lab",command)
        approved = self.checklist(self.detail(stay))
        self.call("vet","POST",api+"/discharge",dict(version=approved["version"],note="Follow-up assigned"))
        follow = self.call("vet","GET","/api/follow-ups")
        self.assertIn(v["id"],[p.get("pendingVisit") for p in follow])
        result = self.call("vet","POST","/api/work/result",dict(fields=dict(ref=lab["id"],name="Demo report",
                      body="Fictional report",flag="Urgent")))
        self.call("vet","POST","/api/work/result",dict(id=result["id"],version=1,move="signed"))
        self.call("nurse","POST","/api/work/result",dict(id=result["id"],version=2,move="communicated",reason="Called owner"))
        self.assertNotIn(stay["id"],[p["id"] for p in self.call("vet","GET","/api/follow-ups")])

    def test_accounting_and_reconciliation(self):
        ref = self.prefix + '-recon'
        branch = self.clients['admin'].tenant['id']
        common = dict(branch=branch, currency='INR', note='Fictional test')
        def page(section, role='admin'):
            return self.call(role, 'GET', '/api/desk?section='+section+'&size=5&q='+ref)
        for section in ('accounts', 'ledger', 'payables', 'bank', 'unmatched', 'bankHistory'):
            self.assertLessEqual(len(page(section,'billing')['items']),5)
            self.call('vet','GET','/api/desk?section='+section,expected=403)
        body = dict(common, action='adjust', reference=ref+'-interest', debit='Bank',
                    credit='Interest income', amount='34.10')
        self.call('billing','POST','/api/desk',body,expected=403)
        self.call('admin','POST','/api/desk',dict(body,amount='0.001'),expected=400)
        key = str(uuid.uuid4())
        entry = self.call('admin','POST','/api/desk',body,key=key)
        self.assertEqual(entry,self.call('admin','POST','/api/desk',body,key=key))
        self.call('admin','POST','/api/desk',body,expected=409)
        self.assertTrue(any(r['id']==entry['id'] for r in page('unmatched')['items']))
        line = dict(reference=ref+'-statement', amount='34.10', day=page('bank')['today'])
        batch = dict(common,action='importBank',lines=[line])
        self.call('billing','POST','/api/desk',dict(batch,lines=[line,line]),expected=409)
        self.assertEqual(page('bank')['items'],[])
        self.call('billing','POST','/api/desk',batch)
        row = page('bank')['items'][0]
        match = dict(common,action='match',id=row['id'],version=row['version'],sources=[entry['id']])
        self.call('billing','POST','/api/desk',dict(match,sources=[entry['id']]*2),expected=409)
        self.call('billing','POST','/api/desk',match)
        self.call('billing','POST','/api/desk',match,expected=409)
        self.assertEqual(page('unmatched')['items'],[])
        self.assertEqual(page('bank')['items'][0]['state'],'matched')
        self.assertEqual(page('bank','other_admin')['items'],[])
        self.assertEqual(page('ledger','other_admin')['items'],[])
        self.assertEqual(len(page('bankHistory')['items']),2)
        self.call('admin','POST','/api/desk',dict(common,action='unmatch',id=row['id'],version=2))
        self.assertEqual(page('bank')['items'][0]['state'],'open')
        correction = self.call('admin','POST','/api/desk',dict(common,action='reverse',id=entry['id'],
                  version=1,reference=ref+'-reversal'))
        self.assertEqual(len(page('unmatched')['items']),2)
        offset = dict(common,action='offset',version=1,id=correction['id'])
        self.call('billing','POST','/api/desk',offset,expected=403)
        self.call('admin','POST','/api/desk',offset)
        self.assertEqual(page('unmatched')['items'],[])
        self.call('admin','POST','/api/desk',dict(offset,action='undoOffset',version=2))
        self.assertEqual(len(page('unmatched')['items']),2)

    def test_089_service_access_and_household(self):
        branch = self.clients["admin"].tenant["id"]
        patient = self.animal()["id"]
        access = f"/api/animals/{patient}/booking-access"
        grant = self.call("admin","POST",access,dict(action="family",branch=branch,consent="Household demo"))
        client = ApiClient(self.base)
        code = dict(code=grant["code"])
        doc = client.request("POST","/api/owner-summary",code)
        self.assertEqual(doc.status,200)
        self.assertTrue(doc.body["pets"])
        self.assertEqual(set(doc.body["pets"][0]),{"name","species","balance","appointments"})
        self.call("admin","POST",access,dict(action="revokeFamily",branch=branch))
        self.assertNotEqual(client.request("POST","/api/owner-summary",code).status,200)
        self.call("vet","GET","/api/desk?section=settlements",expected=403)
        page = self.call("admin","GET","/api/work?section=purchase&index=true&page=0")
        self.assertLessEqual(len(page["rows"]),50)
        self.assertIn("states",page)
        for role in ("vet","nurse","reception"):
            email = self.prefix + role + "@branch.example"
            invite = self.call("admin","POST","/api/access",dict(action="invite",name="Branch Staff",email=email,role=role,branch=branch))
            password = str(uuid.uuid4())
            client=ApiClient(self.base)
            self.assertEqual(client.request("POST","/api/auth/activate",dict(code=invite["code"],password=password)).status,200)
            client.login(self.tenant_code,email,password)
            self.assertEqual(client.request("GET","/api/desk?section=visits").status,200)
            self.assertEqual(client.request("GET","/api/owners").status,403)
            team=client.request("GET","/api/desk?section=team")
            self.assertEqual([row["id"] for row in team.body["items"]],[invite["id"]])

    def test_089_operations_access_and_mfa(self):
        import base64
        import hmac
        branch = self.clients["admin"].tenant["id"]
        other = self.clients["other_admin"].tenant["id"]
        self.call("vet", "GET", "/api/access?page=0&size=5", expected=403)
        for section in ("balances", "rates", "stock", "earnings", "trial", "closings", "sources", "jobs", "documents"):
            result = self.call("admin", "GET", f"/api/desk?section={section}&size=1")
            self.assertLessEqual(len(result["items"]), 1)
            self.assertEqual(result["branch"], branch)
        email = self.prefix + "@desk.example"
        body = dict(action="invite", name="Desk Tester", email=email, role="billing", branch=branch)
        key = str(uuid.uuid4())
        invite = self.call("admin", "POST", "/api/access", body, key=key)
        self.assertNotIn("code", self.call("admin", "POST", "/api/access", body, key=key))
        user = ApiClient(self.base)
        activation = dict(code=invite["code"], password=str(uuid.uuid4()))
        self.assertEqual(user.request("POST", "/api/auth/activate", activation).status, 200)
        self.assertNotEqual(user.request("POST", "/api/auth/activate", activation).status, 200)
        user.login(self.tenant_code, email, activation["password"])
        self.assertEqual(user.user["deskBranch"], branch)
        self.assertEqual(user.request("GET", "/api/desk?section=trial").status, 200)
        self.assertEqual(user.request("GET", "/api/owners").status, 403)
        self.assertIn(user.request("GET", "/api/desk?section=trial&branch="+other).status, (400,403,404))
        if self.settings.get("VET_MFA_KEY"):
            factor = "/api/auth/factor"
            begin = user.request("POST", factor, dict(action="begin", password=activation["password"]))
            self.assertEqual(begin.status, 200)
            secret = begin.body["secret"]
            seed = base64.b32decode(secret+"="*(-len(secret)%8))
            digest = hmac.digest(seed, (int(time.time())//30).to_bytes(8, "big"), "sha256")
            offset = digest[-1] & 15
            otp = f"{(int.from_bytes(digest[offset:offset+4],'big')&0x7fffffff)%1000000:06d}"
            verified = user.request("POST", factor, dict(action="confirm", otp=otp))
            self.assertEqual(verified.status, 200)
            codes = verified.body["recoveryCodes"]
            self.assertEqual(len(set(codes)), 8)
            login = dict(tenantCode=self.tenant_code, email=email, password=activation["password"], otp=otp)
            self.assertNotEqual(ApiClient(self.base).request("POST", "/api/auth/login", login).status, 200)
            login["otp"] = codes[0]
            self.assertEqual(ApiClient(self.base).request("POST", "/api/auth/login", login).status, 200)
            self.assertNotEqual(ApiClient(self.base).request("POST", "/api/auth/login", login).status, 200)
            self.assertEqual(user.request("GET", "/api/auth/me").status, 401)
        row = self.call("admin", "GET", "/api/access?page=0&size=10&q="+email)["items"][0]
        self.assertEqual(row["id"], invite["id"])
        self.call("admin", "POST", "/api/access", dict(action="disable", id=row["id"], version=row["version"]))
        self.assertEqual(user.request("GET", "/api/auth/me").status, 401)

    def test_089_pharmacy_alerts_lots_and_partial_supply(self):
        patient = self.animal()
        branch = self.clients["admin"].tenant["id"]
        product = self.hospital_master("products")
        supplier = self.hospital_master("suppliers")
        def save(kind, **fields):
            return self.call("admin","POST","/api/work/"+kind, {"fields":fields})["id"]
        order = save("purchase",branch=branch,product=product,supplier=supplier,quantity=8,price=10,name=self.new_name("po"))
        self.call("admin","POST","/api/work/purchase",dict(id=order,version=1,move="approved"))
        def day(days):
            return (self.clock()+dt.timedelta(days=days)).date().isoformat()
        later = save("lot",ref=order,name=self.new_name("lot"),quantity=4,through=day(30))
        earlier = save("lot",ref=order,name=self.new_name("lot"),quantity=4,through=day(15))
        rx = save("prescription",branch=branch,provider=self.clients["vet"].user["id"],patient=patient["id"],
                  product=product,body="Fictional instructions",quantity=6,through=day(5),route="Test",frequency="Test")
        path = "/api/work/prescription"
        command = dict(id=rx,version=1,move="authorised")
        self.call("vet","POST",path,command,expected=400)
        self.call("vet","POST",path,dict(command,checked=True))
        url = "/api/work/"+rx+"/supply?page=0&size=20"
        self.call("other_vet","GET",url,expected=404)
        rows = self.call("inventory","GET",url)
        self.assertEqual([r["id"] for r in rows["items"]],[earlier,later])
        save("dispense",ref=rx,lot=earlier,quantity=4,name=self.new_name("fill"))
        self.assertEqual(self.call("inventory","GET",url)["order"]["remaining"],2)
        self.call("vet","POST",path,dict(id=rx,version=3,move="stopped",reason="Course revised"))
        self.call("inventory","GET",url,expected=404)

    def test_090_database_rls_with_restricted_connection(self) -> None:
        if os.environ.get("VET_COMPOSE_CHECK") == "1":
            from verify_stack import verify_rls
            verify_rls(self.clients["admin"].tenant["id"], self.clients["other_admin"].tenant["id"],
                       self.owner()["id"], self.owner("other_admin")["id"])
            return
        if importlib.util.find_spec("psycopg") is None:
            self.skipTest("Optional psycopg is unavailable; parent must verify direct database RLS separately.")
        database_url = self.settings.get("VET_TEST_DATABASE_URL", self.settings.get("DATABASE_URL"))
        if not database_url:
            self.skipTest("Restricted DATABASE_URL not supplied; direct database RLS verification not performed.")
        import psycopg  # type: ignore[import-not-found]
        own, other = self.owner(), self.owner("other_admin")
        try:
            connection = psycopg.connect(database_url, connect_timeout=5)
        except Exception as error:
            raise AssertionError(f"Restricted PostgreSQL connection failed ({type(error).__name__}).") from None
        with connection:
            with connection.cursor() as cursor:
                cursor.execute("SELECT rolsuper, rolbypassrls FROM pg_roles WHERE rolname=current_user")
                self.assertEqual(cursor.fetchone(), (False, False))
                cursor.execute("SELECT set_config('app.tenant_id', '', true)")
                cursor.execute("SELECT count(*) FROM owners")
                self.assertEqual(cursor.fetchone()[0], 0)
                cursor.execute("SELECT set_config('app.tenant_id', %s, true)", (self.clients["admin"].tenant["id"],))
                cursor.execute("SELECT id::text FROM owners WHERE id IN (%s::uuid,%s::uuid)", (own["id"], other["id"]))
                self.assertEqual([row[0] for row in cursor.fetchall()], [own["id"]])
                cursor.execute("SELECT id::text FROM owner_documents WHERE id IN (%s::uuid,%s::uuid)", (own["id"], other["id"]))
                self.assertEqual([row[0] for row in cursor.fetchall()], [own["id"]])
                with self.assertRaises(psycopg.errors.InsufficientPrivilege):
                    with connection.transaction():
                        cursor.execute("INSERT INTO owners(id,tenant_id,name) VALUES(%s,%s,%s)", (uuid.uuid4(), self.clients["other_admin"].tenant["id"], "Rejected cross-tenant write"))
                cursor.execute("SELECT relname,relrowsecurity,relforcerowsecurity FROM pg_class WHERE relname=ANY(%s)", (["owners", "animals", "admissions", "care_tasks", "lab_results", "handovers", "module_records", "audit_events", "command_receipts", "outbox"],))
                policies = cursor.fetchall()
                self.assertEqual(len(policies), 10)
                self.assertTrue(all(enabled and forced for _, enabled, forced in policies))
            connection.rollback()


class JsonResult(unittest.TextTestResult):
    def __init__(self, *args: Any, **kwargs: Any):
        super().__init__(*args, **kwargs)
        self.records: list[dict[str, Any]] = []
        self.started: dict[str, float] = {}
        self.subtest_count = 0

    def startTest(self, test: unittest.TestCase) -> None:
        self.started[test.id()] = time.monotonic()
        super().startTest(test)

    def record(self, test: unittest.TestCase, status: str, detail: str | None = None) -> None:
        item: dict[str, Any] = {"test": test.id(), "status": status, "durationSeconds": round(time.monotonic() - self.started.get(test.id(), time.monotonic()), 4)}
        if detail:
            item["detail"] = redact(detail)
        self.records.append(item)

    def addSuccess(self, test: unittest.TestCase) -> None:
        super().addSuccess(test)
        self.record(test, "passed")

    def addFailure(self, test: unittest.TestCase, err: Any) -> None:
        super().addFailure(test, err)
        self.record(test, "failed", self._exc_info_to_string(err, test))

    def addError(self, test: unittest.TestCase, err: Any) -> None:
        super().addError(test, err)
        self.record(test, "error", self._exc_info_to_string(err, test))

    def addSkip(self, test: unittest.TestCase, reason: str) -> None:
        super().addSkip(test, reason)
        self.record(test, "skipped", reason)

    def addSubTest(self, test: unittest.TestCase, subtest: unittest.TestCase, err: Any) -> None:
        super().addSubTest(test, subtest, err)
        self.subtest_count += 1
        if err is not None:
            self.record(subtest, "failed" if issubclass(err[0], test.failureException) else "error", self._exc_info_to_string(err, subtest))

    def _exc_info_to_string(self, err: Any, test: unittest.TestCase) -> str:
        return redact(super()._exc_info_to_string(err, test))


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--summary", help="Optional machine-readable JSON result path")
    parser.add_argument("--test", action="append", help="Run only a named test method; may be repeated")
    parser.add_argument("--quiet", action="store_true", help="Use compact unittest progress output")
    args = parser.parse_args()
    settings = load_settings()
    loader = unittest.TestLoader()
    if args.test:
        suite = unittest.TestSuite(ApiIntegrationTests(name) for name in args.test)
    else:
        suite = loader.loadTestsFromTestCase(ApiIntegrationTests)
    started = time.monotonic()
    result = unittest.TextTestRunner(verbosity=1 if args.quiet else 2, resultclass=JsonResult).run(suite)
    summary = {
        "suite": "veterinary-api-integration", "finishedAt": iso(dt.datetime.now(UTC)),
        "successful": result.wasSuccessful(), "testsRun": result.testsRun,
        "subtestsRun": result.subtest_count, "failures": len(result.failures),
        "errors": len(result.errors), "skipped": len(result.skipped),
        "durationSeconds": round(time.monotonic() - started, 3),
        "recordPrefix": getattr(ApiIntegrationTests, "prefix", None),
        "createdFixtureCounts": getattr(ApiIntegrationTests, "created_counts", {}),
        "notes": ["Unique fictional fixtures are retained for audit; no destructive cleanup.", "A skipped direct DB test does not count as verified RLS."],
        "additionalVerificationRequired": [{
            "id": "handover_same_display_name_distinct_users",
            "status": "requires_privileged_test_fixture",
            "reason": "The API deliberately has no command to create real staff accounts; users_permissions is documentation only.",
            "procedure": "In a disposable database, provision two active nurse/vet accounts in one tenant with identical display names and distinct UUIDs/emails. Assign handover to the first UUID. Verify the second user receives 403 on acceptance, the first succeeds, and name changes do not reassign responsibility. Restore the fixture afterwards.",
        }],
        "tests": result.records,
    }
    target = args.summary or settings.get("VET_TEST_SUMMARY")
    if target:
        output = Path(target)
        output.parent.mkdir(parents=True, exist_ok=True)
        output.write_text(redact(json.dumps(summary, indent=2)) + "\n", encoding="utf-8")
    print(json.dumps({key: value for key, value in summary.items() if key != "tests"}, separators=(",", ":")))
    return 0 if result.wasSuccessful() else 1


if __name__ == "__main__":
    try:
        raise SystemExit(main())
    except (RuntimeError, OSError, ValueError) as error:
        print(redact(f"Integration test configuration failed: {error}"), file=sys.stderr)
        raise SystemExit(2) from None
