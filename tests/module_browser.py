#!/usr/bin/env python3
"""Real-browser create/read/update coverage for all installed module forms.

The root supervisor imports run_module_checks(browser, base_url, password,
artifact_dir). Run it beside the HTTP service in the same execution namespace.
Every mutation uses the rendered UI. Authenticated API reads and captured HTTP
responses verify that the displayed forms actually persisted their contents.
No passwords, authentication tokens, cookies, or full request logs are saved.

Optional manual invocation (inside the supervisor namespace):
    DEMO_PASSWORD=<private value> python tests/module_browser.py \
        --base-url http://127.0.0.1:4173 --artifacts reports/module-browser
"""

from __future__ import annotations

import argparse
from collections import Counter
import datetime as dt
import json
import math
import os
from pathlib import Path
import re
import time
from typing import Any
from urllib.parse import quote, urlsplit
import uuid
from zoneinfo import ZoneInfo

from playwright.sync_api import Browser, Locator, Page, Response, expect, sync_playwright


class ModuleBrowserCheckError(AssertionError):
    """A concrete module, field, UI, persistence, or timing check failed."""


def _check(condition: bool, message: str) -> None:
    if not condition:
        raise ModuleBrowserCheckError(message)


def _normal(value: str) -> str:
    return " ".join(value.split())


def _timestamp(value: str) -> dt.datetime:
    return dt.datetime.fromisoformat(value.replace("Z", "+00:00")).astimezone(dt.timezone.utc)


def _response_for(method: str, path: str):
    return lambda response: response.request.method == method and urlsplit(response.url).path == path


def _successful_status(response: Response, action: str) -> None:
    # Never depend on CDP response-body buffers surviving document navigation.
    # Fresh authenticated GETs below verify persistence without repeating writes.
    _check(response.status == 200, f"{action} returned HTTP {response.status}; expected HTTP 200")


def _controls(dialog: Locator, module: dict[str, Any]) -> Locator:
    """Prefer labels for meaning; verify the catalog order before filling it."""
    area = dialog.locator("form [formgroupname='data']")
    if area.count() != 1:
        area = dialog.locator("form .fields").nth(1)
    controls = area.locator("[data-field]")
    snapshot = controls.evaluate_all("""elements => elements.map(element => ({
        tag: element.tagName.toLowerCase(),
        type: element.getAttribute('type') || '',
        label: element.querySelector('.v-caption')?.innerText || element.closest('label')?.innerText || ''
    }))""")
    _check(len(snapshot) == len(module["fields"]),
           f"{module['id']}: rendered {len(snapshot)} tailored controls; expected {len(module['fields'])}")
    for definition, actual in zip(module["fields"], snapshot):
        identity = f"{module['id']}.{definition['key']} ({definition['type']})"
        if actual["tag"] == "v-lookup" or definition["key"] == "branch_id":
            caption = re.sub(r" (?:ID|identifier)$", "", definition["label"], flags=re.IGNORECASE)
            _check(caption in _normal(actual["label"]), f"{identity}: incorrect lookup label")
            continue
        _check(_normal(definition["label"]) in _normal(actual["label"]),
               f"{identity}: the rendered label does not match the catalog field")
        expected_tag = definition["type"] if definition["type"] in ("textarea", "select") else "input"
        _check(actual["tag"] == expected_tag, f"{identity}: incorrect rendered control tag")
        if expected_tag == "input":
            expected_type = {"datetime": "datetime-local", "checkbox": "checkbox", "number": "number", "date": "date"}.get(definition["type"], "text")
            _check(actual["type"] == expected_type, f"{identity}: incorrect input type")
    return controls


def _verify_data(module: dict[str, Any], actual: dict[str, Any], expected: dict[str, Any]) -> None:
    _check(isinstance(actual, dict), f"{module['id']}: saved data is not an object")
    _check(set(actual) == set(expected), f"{module['id']}: saved field keys differ from the completed form")
    for definition in module["fields"]:
        key, kind = definition["key"], definition["type"]
        identity = f"{module['id']}.{key} ({kind})"
        value, wanted = actual[key], expected[key]
        if kind == "datetime":
            _check(isinstance(value, str) and _timestamp(value) == _timestamp(wanted),
                   f"{identity}: tenant-local datetime did not round-trip to the correct UTC instant")
        elif kind == "checkbox":
            _check(value is wanted, f"{identity}: checkbox did not persist as the expected boolean")
        elif kind == "number":
            _check(isinstance(value, (int, float)) and not isinstance(value, bool) and math.isfinite(value) and value == wanted,
                   f"{identity}: finite numeric input did not persist as a number")
        else:
            _check(isinstance(value, str) and value == wanted, f"{identity}: saved field value differs from entered text/option/date")


def _verify_detail(page: Page, module: dict[str, Any], title: str, version: int,
                   state: str, expected: dict[str, Any], datetime_display: str,
                   timeout: int) -> Locator:
    panel = page.locator(".module-editor")
    expect(panel.get_by_role("heading", name=title, exact=True)).to_be_visible(timeout=timeout)
    text = _normal(panel.locator(".panel-header").inner_text())
    _check(f"Version {version}" in text, f"{module['id']}: UI detail does not show version {version}")
    _check(_normal(state.replace("_", " ")).lower() in text.lower(), f"{module['id']}: UI detail does not show the saved state")
    for i, field in enumerate(module["fields"]):
        if field.get("displayName"):
            expect(panel.locator(".info-value").nth(i)).to_have_text(field["displayName"], timeout=timeout)
    rendered = panel.locator(".record-data > div").evaluate_all("""elements => elements.map(element => ({
        label: element.querySelector('.info-label')?.innerText || '',
        value: element.querySelector('.info-value')?.innerText || ''
    }))""")
    _check(len(rendered) == len(module["fields"]), f"{module['id']}: detail omits one or more tailored fields")
    for definition, actual in zip(module["fields"], rendered):
        key, kind = definition["key"], definition["type"]
        _check(_normal(actual["label"]) == _normal(definition["label"]),
               f"{module['id']}.{key} ({kind}): incorrect detail label")
        wanted = "Yes" if kind == "checkbox" else datetime_display if kind == "datetime" else definition.get("displayName", str(expected[key]))
        _check(actual["value"].strip() == wanted.strip(),
               f"{module['id']}.{key} ({kind}): displayed detail differs from the saved form value")
    return panel


def run_module_checks(browser: Browser, base_url: str, password: str,
                      artifact_dir: str | Path) -> dict[str, Any]:
    """Exercise all 60 module forms and 607 fields through a private UI context.

    Returns a JSON-serializable result on success. On failure, saves progress
    and a screenshot, then raises ModuleBrowserCheckError with module/field
    context. A 235-second operation budget leaves time for failure artifacts
    and context cleanup within the requested 240-second total allowance.
    """
    _check(bool(password), "A private demo password is required for module UI checks")
    started = time.monotonic()
    deadline = started + 235.0
    artifact_dir = Path(artifact_dir)
    artifact_dir.mkdir(parents=True, exist_ok=True)
    progress_path = artifact_dir / "module-browser-progress.json"
    result_path = artifact_dir / "module-browser-results.json"
    base_url = base_url.rstrip("/")
    run_id = uuid.uuid4().hex[:10]
    progress: dict[str, Any] = {
        "suite": "all-module-browser-forms", "status": "running", "runId": run_id,
        "expectedModules": 60, "expectedFields": 607, "completedModules": 0, "modulesPassed": 0,
        "fieldsFilled": 0, "fieldTypeCounts": {}, "currentModule": None,
        "currentPhase": "login", "currentField": None, "modules": [], "artifacts": {},
        "persistedReadMethod": "Captured UI HTTP 200 plus fresh authenticated APIRequestContext GET; no CDP response-body reads",
        "persistedVerificationReads": 0,
        "budgetSeconds": 240,
    }

    def safe(message: str) -> str:
        return message.replace(password, "[REDACTED]")

    def limit(cap: int = 5000) -> int:
        remaining = int((deadline - time.monotonic()) * 1000)
        if remaining <= 0:
            raise ModuleBrowserCheckError("The module browser suite exceeded its 235-second operation budget")
        return min(cap, remaining)

    def write_progress() -> None:
        progress["elapsedSeconds"] = round(time.monotonic() - started, 3)
        temporary = progress_path.with_suffix(".json.tmp")
        temporary.write_text(safe(json.dumps(progress, indent=2, ensure_ascii=False)) + "\n", encoding="utf-8")
        temporary.replace(progress_path)

    context = None
    page = None
    write_progress()
    try:
        context = browser.new_context(viewport={"width": 1440, "height": 1000}, locale="en-GB")
        page = context.new_page()
        page.set_default_timeout(5000)
        page.set_default_navigation_timeout(10000)
        page_errors: list[str] = []
        page.on("pageerror", lambda error: page_errors.append(safe(str(error))))
        page.goto(base_url + "/", wait_until="domcontentloaded", timeout=limit(10000))
        page.get_by_label("Clinic code", exact=True).fill(os.environ.get("VET_TEST_TENANT", "demo"), timeout=limit())
        page.get_by_label("Email", exact=True).fill(os.environ.get("VET_TEST_ADMIN_EMAIL", "admin@demo.vet"), timeout=limit())
        page.get_by_label("Password", exact=True).fill(password, timeout=limit())
        with page.expect_response(_response_for("POST", "/api/auth/login"), timeout=limit(10000)) as login_response:
            page.get_by_role("button", name="Sign in", exact=True).click(timeout=limit())
        _successful_status(login_response.value, "UI login")
        session_response = context.request.get(base_url + "/api/auth/me", timeout=limit())
        _check(session_response.status == 200, f"Authenticated session verification returned HTTP {session_response.status}")
        login = session_response.json()
        _check(login.get("user", {}).get("role") == "admin", "Module coverage requires the admin documentation role")
        zone = login.get("tenant", {}).get("timeZone")
        _check(isinstance(zone, str) and bool(zone), "Login did not provide the tenant time zone")
        # Do not store the session object, CSRF token, cookies, or password.
        branch_id = login["tenant"]["id"]
        branch_name = login["tenant"]["name"]
        del login
        local_time = dt.datetime(2026, 12, 13, 10, 30, tzinfo=ZoneInfo(zone))
        expected_datetime = local_time.astimezone(dt.timezone.utc).isoformat().replace("+00:00", "Z")
        catalog_response = context.request.get(base_url + "/api/modules", timeout=limit(10000))
        _check(catalog_response.status == 200, f"Authenticated catalog read returned HTTP {catalog_response.status}")
        catalog = catalog_response.json()
        _check(isinstance(catalog, list) and len(catalog) == 60, "The authenticated catalog must contain exactly 60 modules")
        _check(len({module["id"] for module in catalog}) == 60, "The catalog contains duplicate module IDs")
        _check(sum(len(module["fields"]) for module in catalog) == 607, "The installed catalog does not contain the expected 607 tailored fields")
        progress["tenantTimeZone"] = zone
        progress["testedLocalDateTime"] = "2026-12-13T10:30"
        progress["expectedUtcDateTime"] = expected_datetime
        progress["currentPhase"] = "catalog_discovery"
        write_progress()
        page.goto(base_url + "/modules", wait_until="domcontentloaded", timeout=limit(10000))
        expect(page.get_by_role("heading", name="All modules", exact=True)).to_be_visible(timeout=limit())
        groups = page.locator(".directory-group")
        expect(groups).to_have_count(27, timeout=limit())
        expect(page.locator(".submodule-link")).to_have_count(55, timeout=limit())
        from responsive import check_widths
        layout_failures = []
        module_ids = groups.evaluate_all("groups => groups.map(group => group.dataset.module)")
        destinations = []
        for area in module_ids:
            group = f'.directory-group[data-module="{area}"]'
            page.locator(group + " .directory-heading").click(timeout=limit())
            detail = page.locator(".in-module " + group)
            expect(detail).to_be_visible(timeout=limit())
            destinations.extend(detail.locator(".menu-page").evaluate_all("""
              links => links.map(a => ({
                id: a.dataset.page, name: a.title, href: a.getAttribute("href"),
                register: a.classList.contains("register-link")
              }))
            """))
            page.locator('.clinic-path a[href="/modules"]').click(timeout=limit())
            expect(groups).to_have_count(27, timeout=limit())
        _check(len(destinations) == len({p["href"] for p in destinations}) == 159,
               "Each clinic workflow, master list and register must have exactly one destination")
        finance = {"/desk?view=" + view for view in ("accounts", "ledger", "payables", "bank", "unmatched", "bankHistory")}
        _check(finance.issubset({p["href"] for p in destinations}), "Accounting destinations are missing")
        registers = [(p["id"], p["name"], p["href"]) for p in destinations if p["register"]]
        expected = [(m["id"], m["name"], "/modules?module=" + quote(m["id"])) for m in catalog]
        _check(sorted(registers) == sorted(expected), "Register links do not match the authenticated catalog")
        catalog_shot = artifact_dir / "modules-catalog.png"
        page.screenshot(path=str(catalog_shot), full_page=False, animations="disabled", timeout=limit())
        progress["artifacts"]["catalogScreenshot"] = str(catalog_shot)
        datetime_display = page.evaluate("""({value, zone}) => new Intl.DateTimeFormat('en', {
            timeZone: zone, day: '2-digit', month: 'short', hour: '2-digit', minute: '2-digit', hour12: false
        }).format(new Date(value))""", {"value": expected_datetime, "zone": zone})
        field_counts: Counter[str] = Counter()

        def module_json(response: Response, module: dict[str, Any], action: str,
                        *, record_id: str | None = None, record_title: str | None = None) -> Any:
            """Require UI HTTP success and independently read the saved entity.

            The authenticated read is always a GET, so an uncertain or failed
            mutation is never repeated. Callers still verify the unique record,
            exact versions/title/state, every tailored value and visible UI.
            """
            _successful_status(response, action)
            path = f"/api/modules/{module['id']}/records"
            fresh = context.request.get(base_url + path, timeout=limit())
            _check(fresh.status == 200,
                   f"{module['id']}: independent persisted-record read failed (HTTP {fresh.status})")
            rows = fresh.json()
            _check(isinstance(rows, list), f"{module['id']}: independent persisted-record response is not a collection")
            progress["persistedVerificationReads"] += 1
            if record_id is None and record_title is None:
                return rows
            matches = [record for record in rows if
                       (record_id is not None and record.get("id") == record_id) or
                       (record_id is None and record.get("title") == record_title)]
            _check(len(matches) == 1,
                   f"{module['id']}: the exact persisted record was not uniquely found after UI HTTP success")
            return matches[0]

        def reopen(module: dict[str, Any], saved: dict[str, Any], expected: dict[str, Any]) -> Locator:
            """Refresh from the server, then reopen the persisted row using UI controls."""
            panel = page.locator(".module-editor")
            panel.get_by_role("button", name="Close record detail", exact=True).click(timeout=limit())
            page.get_by_label("Find a record", exact=True).fill(saved["title"], timeout=limit())
            path = f"/api/modules/{module['id']}/records"
            with page.expect_response(_response_for("GET", path), timeout=limit()) as read_response:
                page.get_by_role("button", name="Refresh", exact=True).click(timeout=limit())
            rows = module_json(read_response.value, module, f"{module['id']}: UI refresh")
            persisted = next((record for record in rows if record["id"] == saved["id"]), None)
            _check(persisted is not None, f"{module['id']}: a successful save is absent from the refreshed database list")
            _check(persisted["version"] == saved["version"] and persisted["title"] == saved["title"] and persisted["status"] == saved["status"],
                   f"{module['id']}: refreshed title/state/version differs from the save response")
            _verify_data(module, persisted["data"], expected)
            page.get_by_role("button", name=saved["title"], exact=True).click(timeout=limit())
            return _verify_detail(page, module, saved["title"], saved["version"], saved["status"], expected, datetime_display, limit())

        for index, module in enumerate(catalog, start=1):
            module_started = time.monotonic()
            progress.update(currentModule=module["id"], currentPhase="open_module", currentField=None)
            write_progress()
            page_errors.clear()
            page.set_default_timeout(limit())
            page.goto(base_url + "/modules?module=" + quote(module["id"]), wait_until="domcontentloaded", timeout=limit(10000))
            expect(page.get_by_role("heading", name=module["name"], exact=True)).to_be_visible(timeout=limit())
            page.get_by_role("button", name="+ " + module["primaryAction"], exact=True).click(timeout=limit())
            heading = {"consultations": "New consultation", "appointments": "Book appointment"}.get(module["id"], module["primaryAction"])
            dialog = page.get_by_role("dialog", name=heading, exact=True)
            expect(dialog).to_be_visible(timeout=limit())
            check_widths(page, module["id"], layout_failures)
            controls = _controls(dialog, module)
            title = f"UI {run_id} {module['id']}"
            dialog.get_by_label(re.compile(r"^Record title\b")).fill(title, timeout=limit())
            dialog.get_by_label(re.compile(r"^Documented workflow state\b")).select_option(value=module["states"][0], timeout=limit())
            expected: dict[str, Any] = {}
            input_values: dict[str, str | bool] = {}
            progress["currentPhase"] = "fill_all_fields"
            for field_index, definition in enumerate(module["fields"]):
                key, kind = definition["key"], definition["type"]
                progress["currentField"] = {"key": key, "type": kind}
                write_progress()
                control = controls.nth(field_index)
                if control.evaluate("e => e.localName") == "v-lookup":
                    if control.locator(".pick-current").count():
                        control.get_by_role("button", name=re.compile("^Change ")).click(timeout=limit())
                    control.locator("input").focus(timeout=limit())
                    first = control.locator(".pick-results button").first
                    expect(first).to_be_visible(timeout=limit())
                    definition["displayName"] = first.locator("b").inner_text(timeout=limit())
                    first.click(timeout=limit())
                    expect(control.locator(".pick-current b")).to_have_text(definition["displayName"], timeout=limit())
                    expected[key] = input_values[key] = control.get_attribute("data-id")
                    _check(bool(uuid.UUID(expected[key])), f"{key} requires a real clinic reference")
                elif key == "branch_id":
                    shown = branch_id if module["id"] == "appointments" else branch_name
                    expect(control).to_have_value(shown, timeout=limit())
                    definition["displayName"] = branch_name
                    expected[key], input_values[key] = branch_id, shown
                elif kind == "checkbox":
                    control.check(timeout=limit())
                    expected[key] = input_values[key] = True
                elif kind == "select":
                    _check(bool(definition.get("options")), f"{module['id']}.{key} (select): no valid options")
                    option = definition["options"][0]
                    control.select_option(value=option, timeout=limit())
                    expected[key] = input_values[key] = option
                elif kind == "number":
                    sample = 30 if key == "duration_minutes" else 2.5
                    control.fill(str(sample), timeout=limit())
                    expected[key], input_values[key] = sample, str(sample)
                elif kind == "date":
                    control.fill("2026-12-13", timeout=limit())
                    expected[key] = input_values[key] = "2026-12-13"
                elif kind == "datetime":
                    control.fill("2026-12-13T10:30", timeout=limit())
                    expected[key], input_values[key] = expected_datetime, "2026-12-13T10:30"
                elif kind in ("text", "textarea"):
                    value = f"Fictional UI check · Zoë / العربية · {module['id']}.{key}"
                    if kind == "textarea":
                        value += "\nSaved through the visible form."
                    control.fill(value, timeout=limit())
                    expected[key] = input_values[key] = value
                else:
                    raise ModuleBrowserCheckError(f"{module['id']}.{key}: unsupported catalog field type {kind}")
                field_counts[kind] += 1
                progress["fieldsFilled"] += 1
            progress["currentField"] = None
            progress["fieldTypeCounts"] = dict(field_counts)
            if index == 1:
                dialog.get_by_role("heading", name=module["primaryAction"], exact=True).scroll_into_view_if_needed(timeout=limit())
                form_shot = artifact_dir / "module-record-form.png"
                page.screenshot(path=str(form_shot), full_page=False, animations="disabled", timeout=limit())
                progress["artifacts"]["formScreenshot"] = str(form_shot)
            progress["currentPhase"] = "create_via_ui"
            write_progress()
            collection_path = f"/api/modules/{module['id']}/records"
            save_caption = {"appointments": "Save appointment", "consultations": "Save consultation"}.get(module["id"], "Save record")
            save_button = dialog.get_by_role("button", name=save_caption, exact=True)
            expect(save_button).to_be_enabled(timeout=limit())
            with page.expect_response(_response_for("POST", collection_path), timeout=limit()) as create_response:
                save_button.click(timeout=limit())
            created = module_json(create_response.value, module, f"{module['id']}: create via UI", record_title=title)
            _check(created["version"] == 1 and created["title"] == title and created["status"] == module["states"][0],
                   f"{module['id']}: unexpected initial record title/state/version")
            _verify_data(module, created["data"], expected)
            expect(page.locator('[role="status"]').filter(has_text="Record saved.")).to_be_visible(timeout=limit())
            _verify_detail(page, module, title, 1, created["status"], expected, datetime_display, limit())
            progress["currentPhase"] = "read_persisted_create"
            write_progress()
            panel = reopen(module, created, expected)
            panel.get_by_role("button", name="Edit record", exact=True).click(timeout=limit())
            edit_dialog = page.get_by_role("dialog", name="Edit record", exact=True)
            expect(edit_dialog).to_be_visible(timeout=limit())
            edit_controls = _controls(edit_dialog, module)
            values = edit_controls.evaluate_all("elements => elements.map(element => element.localName === 'v-lookup' ? element.dataset.id : element.type === 'checkbox' ? element.checked : element.value)")
            for definition, value in zip(module["fields"], values):
                key, kind = definition["key"], definition["type"]
                _check(value == input_values[key], f"{module['id']}.{key} ({kind}): reopening Edit changed or lost the original input")
            progress["currentPhase"] = "update_title_and_state_via_ui"
            write_progress()
            revised_title = title + " revised"
            revised_state = module["states"][1]
            edit_dialog.get_by_label(re.compile(r"^Record title\b")).fill(revised_title, timeout=limit())
            edit_dialog.get_by_label(re.compile(r"^Documented workflow state\b")).select_option(value=revised_state, timeout=limit())
            with page.expect_response(_response_for("PUT", collection_path + "/" + created["id"]), timeout=limit()) as update_response:
                edit_dialog.get_by_role("button", name="Save record", exact=True).click(timeout=limit())
            updated = module_json(update_response.value, module, f"{module['id']}: update via UI", record_id=created["id"])
            _check(updated["id"] == created["id"] and updated["version"] == 2 and updated["title"] == revised_title and updated["status"] == revised_state,
                   f"{module['id']}: edit did not persist the revised title/state at version 2")
            _verify_data(module, updated["data"], expected)
            expect(page.locator('[role="status"]').filter(has_text="Record saved.")).to_be_visible(timeout=limit())
            _verify_detail(page, module, revised_title, 2, revised_state, expected, datetime_display, limit())
            progress["currentPhase"] = "read_persisted_update"
            write_progress()
            reopen(module, updated, expected)
            _check(not page_errors, f"{module['id']}: browser runtime error: {'; '.join(page_errors)}")
            progress["modules"].append({
                "moduleId": module["id"], "name": module["name"], "status": "passed",
                "fieldsFilled": len(module["fields"]), "recordId": created["id"],
                "initialVersion": 1, "updatedVersion": 2,
                "initialState": created["status"], "updatedState": revised_state,
                "uiCreate": True, "uiReadAfterCreate": True, "uiUpdate": True,
                "uiReadAfterUpdate": True, "allFieldsPreservedOnEdit": True,
                "durationSeconds": round(time.monotonic() - module_started, 3),
            })
            if index == len(catalog):
                _check(not layout_failures, str(layout_failures[:25]))
            progress["completedModules"] = index
            progress["modulesPassed"] = index
            progress["currentPhase"] = "module_passed"
            write_progress()
        _check(progress["completedModules"] == 60 and progress["fieldsFilled"] == 607,
               "The browser suite did not complete every module and tailored field")
        _check(set(field_counts) == {"text", "textarea", "number", "date", "datetime", "select", "checkbox"},
               "One or more supported field types were not exercised")
        progress.update(status="passed", currentModule=None, currentPhase="complete", currentField=None)
        progress["successful"] = True
        write_progress()
        result_path.write_text(safe(json.dumps(progress, indent=2, ensure_ascii=False)) + "\n", encoding="utf-8")
        return progress
    except Exception as error:
        message = safe(str(error))
        location = progress.get("currentModule") or "authentication_or_catalog"
        field = progress.get("currentField")
        if field:
            location += f".{field['key']} ({field['type']})"
        failure = f"Module browser check failed at {location}, phase {progress['currentPhase']}: {message}"
        progress.update(status="failed", successful=False, failure=failure)
        if page is not None:
            try:
                image_path = artifact_dir / ("module-browser-failure-" + re.sub(r"[^a-zA-Z0-9_-]", "_", str(progress.get("currentModule") or "startup")) + ".png")
                page.screenshot(path=str(image_path), full_page=False, animations="disabled", mask=[page.locator('input[type="password"]')], timeout=2000)
                progress["artifacts"]["failureScreenshot"] = str(image_path)
            except Exception:
                progress["artifacts"]["failureScreenshotUnavailable"] = True
        write_progress()
        result_path.write_text(safe(json.dumps(progress, indent=2, ensure_ascii=False)) + "\n", encoding="utf-8")
        raise ModuleBrowserCheckError(failure) from None
    finally:
        if context is not None:
            context.close()


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--base-url", default=os.environ.get("VET_UI_BASE_URL", "http://127.0.0.1:4173"))
    parser.add_argument("--artifacts", default="reports/module-browser")
    parser.add_argument("--executable", default=os.environ.get("VET_BROWSER_EXECUTABLE", "/workspace/scratch/40c3524bef7e/.tooling/chromium/root/usr/lib/chromium/chromium-headless-shell"))
    args = parser.parse_args()
    password = os.environ.get("DEMO_PASSWORD", "")
    if not password:
        parser.error("Provide DEMO_PASSWORD privately before running browser tests")
    with sync_playwright() as playwright:
        browser = playwright.chromium.launch(executable_path=args.executable, headless=True)
        try:
            result = run_module_checks(browser, args.base_url, password, args.artifacts)
            print(json.dumps({key: result[key] for key in ("suite", "status", "completedModules", "fieldsFilled", "fieldTypeCounts", "elapsedSeconds")}, ensure_ascii=False))
        finally:
            browser.close()
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
