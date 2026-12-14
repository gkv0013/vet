#!/usr/bin/env python3
"""Real Chromium journeys against the running Angular + Rust + PostgreSQL stack.

Requires Python Playwright and a browser (`playwright install chromium`).
Set CHROMIUM_EXECUTABLE when using a system/headless-shell build, plus
DEMO_PASSWORD and optionally VET_BROWSER_BASE_URL / VET_ARTIFACT_DIR.
Only fictional records are created. No passwords or session artifacts are saved.
"""
from datetime import datetime, timedelta
import json
import os
from pathlib import Path
import re
import sys
import time
import unittest
import uuid
from zoneinfo import ZoneInfo

from playwright.sync_api import sync_playwright, expect

ROOT = Path(__file__).resolve().parents[1]
BASE = os.environ.get('VET_BROWSER_BASE_URL', 'http://127.0.0.1:4200').rstrip('/')
OUT = Path(os.environ.get('VET_ARTIFACT_DIR', ROOT / 'test-results'))
OUT.mkdir(parents=True, exist_ok=True)
PASSWORD = os.environ.get('DEMO_PASSWORD', '')
REPORT = {'suite': 'browser-journeys', 'checks': [], 'moduleChecks': None}


def browser_path():
    explicit = os.environ.get('CHROMIUM_EXECUTABLE')
    if explicit:
        return explicit
    local = ROOT.parent / '.tooling/chromium/root/usr/lib/chromium/chromium-headless-shell'
    return str(local) if local.exists() else None


class BrowserJourneys(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        if not PASSWORD:
            raise RuntimeError('Supply DEMO_PASSWORD privately before browser testing.')
        cls.playwright = sync_playwright().start()
        options = {'headless': True, 'args': ['--use-fake-device-for-media-stream',
            '--use-fake-ui-for-media-stream']}
        if browser_path():
            options['executable_path'] = browser_path()
        cls.browser = cls.playwright.chromium.launch(**options)
        REPORT['browserVersion'] = cls.browser.version

    @classmethod
    def tearDownClass(cls):
        cls.browser.close()
        cls.playwright.stop()

    def setUp(self):
        self.context = self.browser.new_context(viewport={'width': 1440, 'height': 1000})
        self.page = self.context.new_page()
        self.page.set_default_timeout(10000)
        self.errors = []
        self.csp_errors = []
        self.page.on('pageerror', lambda error: self.errors.append(str(error)))
        self.page.on('console', lambda message: self.csp_errors.append(message.text)
                     if message.type == 'error' and ('Content Security Policy' in message.text or 'Refused to execute' in message.text) else None)
        self.prefix = 'UI-' + uuid.uuid4().hex[:7]
        self.started = time.monotonic()

    def tearDown(self):
        if any(test is self for test,_ in self._outcome.result.failures+self._outcome.result.errors):
            try:
                self.page.screenshot(path=str(OUT/(self._testMethodName+'-failure.png')),full_page=False,timeout=2000)
            except Exception:
                pass
        if self.errors or self.csp_errors:
            (OUT / (self._testMethodName + '-console.json')).write_text(json.dumps({
                'pageErrors': self.errors, 'cspErrors': self.csp_errors}, indent=2))
        REPORT['checks'].append({'name': self._testMethodName,
                                 'durationSeconds': round(time.monotonic()-self.started, 3),
                                 'pageErrors': self.errors, 'cspErrors': self.csp_errors})
        self.context.close()

    def login(self, page=None, email='doctor@demo.vet', tenant='demo'):
        page = page or self.page
        page.goto(BASE + '/whiteboard', wait_until='domcontentloaded')
        page.get_by_label('Clinic code', exact=True).fill(tenant)
        page.get_by_label('Email', exact=True).fill(email)
        page.get_by_label('Password', exact=True).fill(PASSWORD)
        page.get_by_role('button', name='Sign in', exact=True).click()
        expect(page.get_by_role('heading', name='Inpatient whiteboard', exact=True)).to_be_visible()
        expect(page.get_by_role('button', name='Rocky', exact=True)).to_be_visible()

    def api(self, method, path, data=None, page=None):
        page = page or self.page
        session = page.request.get(BASE + '/api/auth/me')
        self.assertEqual(session.status, 200)
        headers = {'X-CSRF-Token': session.json()['csrfToken'], 'Idempotency-Key': str(uuid.uuid4())}
        response = page.request.fetch(BASE + '/api' + path, method=method, data=data, headers=headers)
        self.assertIn(response.status, (200, 201, 204), f'{method} {path}: HTTP {response.status}')
        return response.json() if response.status != 204 else None

    def open_page(self, area, page_id):
        self.page.locator(f'.module-branch[data-module="{area}"] .branch-head a').click()
        self.page.locator(f'.directory-group[data-module="{area}"] .menu-page[data-page="{page_id}"]').click()

    def fixture(self):
        owner = self.api('POST', '/owners', {'name': self.prefix + ' Owner', 'phone': '', 'email': '', 'notes': 'Fictional browser test'})
        animal = self.api('POST', '/animals', {'ownerId': owner['id'], 'name': self.prefix + ' Patient', 'species': 'Cat', 'alerts': []})
        return self.api('POST', '/admissions', {'animalId': animal['id'], 'ward': 'Browser validation',
                   'bed': self.prefix, 'reason': 'Fictional workflow verification', 'attending': 'Dr Maya', 'nurse': 'Nurse Asha'})

    def click_save(self, locator, suffix):
        with self.page.expect_response(lambda r: r.url.endswith(suffix) and r.request.method in ('POST','PUT','PATCH')) as observed:
            locator.click()
        response = observed.value
        self.assertEqual(response.status, 200, f'Save failed: {suffix}, HTTP {response.status}')
        # Read committed state through the cookie-sharing request context. This
        # avoids CDP response-buffer eviction without repeating any mutation.
        if suffix in ('/api/owners','/api/animals','/api/admissions'):
            body=response.request.post_data_json
            path='/api/whiteboard' if suffix=='/api/admissions' else suffix
            persisted=self.page.request.get(BASE+path)
            self.assertEqual(persisted.status,200)
            rows=persisted.json()['patients'] if suffix=='/api/admissions' else persisted.json()
            matches=[row for row in rows if (row['animalId']==body['animalId']
                     if suffix=='/api/admissions' else row['name']==body['name'])]
            self.assertEqual(len(matches),1,'Saved identity must be uniquely discoverable after commit')
            return matches[0]
        if suffix=='/discharge':
            persisted=self.page.request.get(response.url.removesuffix('/discharge'))
            self.assertEqual(persisted.status,200)
            return persisted.json()
        return None

    def assert_clean(self):
        self.assertEqual(self.errors, [], 'Uncaught browser exceptions')
        self.assertEqual(self.csp_errors, [], 'Production CSP blocked application code/styles')

    def test_01_production_css_census_filters_and_unknown_condition(self):
        self.login()
        self.assertIn(self.page.locator('.app-shell').evaluate('el=>getComputedStyle(el).display'), ['grid','flex'])
        self.assertLessEqual(self.page.evaluate('document.documentElement.scrollWidth'), 1440)
        self.page.get_by_label('Find patient', exact=True).fill('Simba')
        expect(self.page.get_by_role('button', name='Simba', exact=True)).to_be_visible()
        expect(self.page.get_by_text('Assessment needed', exact=True)).to_be_visible()
        expect(self.page.get_by_role('table').get_by_text('No scheduled care', exact=True)).to_be_visible()
        expect(self.page.get_by_text('Attending unassigned', exact=True)).to_be_visible()
        self.page.get_by_label('Find patient', exact=True).fill('does-not-exist-' + self.prefix)
        expect(self.page.get_by_role('heading', name='No patients match these filters')).to_be_visible()
        self.page.get_by_role('button', name='Clear all filters', exact=True).click()
        expect(self.page.get_by_role('button', name='Rocky', exact=True)).to_be_visible()
        self.page.screenshot(path=str(OUT / 'whiteboard-desktop.png'), full_page=False)
        self.assert_clean()

    def test_02_complete_clinical_journey_through_browser(self):
        self.login()
        self.open_page('reception', 'directory')
        self.page.get_by_role('button', name='+ Add owner', exact=True).click()
        dialog = self.page.get_by_role('dialog')
        owner_name = self.prefix + ' أمينة'
        dialog.get_by_label('Owner / organization name').fill(owner_name)
        dialog.get_by_label('Email', exact=True).fill(self.prefix.lower() + '@example.invalid')
        owner = self.click_save(dialog.get_by_role('button', name='Save owner', exact=True), '/api/owners')
        expect(dialog).not_to_be_visible()
        self.page.get_by_role('button', name='+ Register animal', exact=True).click()
        dialog = self.page.get_by_role('dialog')
        expect(dialog.locator('.pick-current')).to_contain_text(owner_name)
        animal_name = self.prefix + ' Nova'
        dialog.get_by_label('Animal name', exact=True).fill(animal_name)
        dialog.get_by_label('Species', exact=True).select_option('Cat')
        dialog.get_by_label('Known alerts, one per line').fill('Fictional handling note')
        animal = self.click_save(dialog.get_by_role('button', name='Register animal', exact=True), '/api/animals')
        expect(dialog).not_to_be_visible()
        self.open_page('inpatient', 'whiteboard')
        self.page.get_by_role('button', name='+ Admit patient', exact=True).click()
        dialog = self.page.get_by_role('dialog', name='Admit patient', exact=True)
        dialog.get_by_label('Registered animal', exact=True).fill(animal_name)
        dialog.locator('.pick-results button').filter(has_text=animal_name).click()
        expect(dialog.locator('.pick-current')).to_contain_text(animal_name)
        dialog.get_by_label('Ward', exact=True).fill('Browser journey')
        dialog.get_by_label('Cage / bed', exact=True).fill(self.prefix)
        dialog.get_by_label('Admission reason', exact=True).fill('Fictional admission for interface verification')
        dialog.get_by_label('Attending veterinarian', exact=True).select_option(label='Dr Maya')
        dialog.get_by_label('Nurse / technician', exact=True).select_option(label='Nurse Asha')
        admission = self.click_save(dialog.get_by_role('button', name='Admit patient', exact=True), '/api/admissions')
        expect(dialog).not_to_be_visible()
        record = self.page.get_by_role('dialog', name='Inpatient record')
        expect(record).to_be_visible()
        expect(record.get_by_text('Not Assessed', exact=True)).to_be_visible()
        record.get_by_label('Condition', exact=True).select_option('priority_review')
        record.get_by_label('Assessment note', exact=True).fill('Fictional assessment recorded by veterinarian')
        self.click_save(record.get_by_role('button', name='Record assessment', exact=True), '/condition')
        record.get_by_role('button', name='Care', exact=True).click()
        record.get_by_role('button', name='Schedule care', exact=True).click()
        record.get_by_label('Care task',exact=True).fill('Fictional comfort observation')
        record.get_by_label('Kind',exact=True).select_option('observation')
        due = (datetime.now(ZoneInfo('Asia/Kolkata')) + timedelta(minutes=15)).strftime('%Y-%m-%dT%H:%M')
        record.get_by_label(re.compile('^First due time')).fill(due)
        self.click_save(record.get_by_role('button', name='Save care schedule', exact=True), '/tasks')
        record.get_by_role('button', name='Record outcome', exact=True).click()
        record.get_by_label('Notes / exception reason', exact=True).fill('Fictional observation completed')
        self.click_save(record.get_by_role('button', name='Save outcome', exact=True), '/outcome')
        expect(record.locator('.care-item').filter(has_text='Fictional comfort observation').get_by_text('Completed', exact=True)).to_be_visible()
        record.get_by_role('button', name='Overview', exact=True).click()
        expect(record.get_by_text('Priority Review', exact=True)).to_be_visible()
        record.get_by_role('button', name='Diagnostics', exact=True).click()
        record.get_by_label('Test / investigation name', exact=True).fill('Fictional laboratory report')
        self.click_save(record.get_by_role('button', name='Add diagnostic order', exact=True), '/results')
        record.get_by_role('button', name='Enter report', exact=True).click()
        record.get_by_label('Report / review summary', exact=True).fill('Original fictional report preserved')
        self.click_save(record.get_by_role('button', name='Save result action', exact=True), '/transition')
        record.get_by_role('button', name='Record clinical review', exact=True).click()
        record.get_by_label('Report / review summary', exact=True).fill('Fictional veterinarian review recorded')
        self.click_save(record.get_by_role('button', name='Save result action', exact=True), '/transition')
        record.locator('summary').filter(has_text='Report & review history').click()
        expect(record.get_by_text('Original fictional report preserved', exact=True).last).to_be_visible()
        record.get_by_role('button', name='Handover', exact=True).click()
        staff = self.api('GET', '/staff')
        nurse = next(person for person in staff if person['email']=='nurse@demo.vet')
        record.get_by_label('Receiving staff', exact=True).select_option(nurse['id'])
        record.get_by_label('Handover note', exact=True).fill('Fictional shift handover; pending diagnostic communication remains')
        self.click_save(record.get_by_role('button', name='Save handover', exact=True), '/handover')
        nurse_context = self.browser.new_context(viewport={'width': 1280, 'height': 900})
        try:
            nurse_page = nurse_context.new_page()
            self.login(nurse_page, email='nurse@demo.vet')
            nurse_page.get_by_label('Find patient', exact=True).fill(animal_name)
            nurse_page.get_by_role('button', name=animal_name, exact=True).click()
            nurse_record = nurse_page.get_by_role('dialog', name='Inpatient record')
            expect(nurse_record.get_by_role('button', name='Record assessment')).to_have_count(0)
            nurse_record.get_by_role('button', name='Care', exact=True).click()
            nurse_record.get_by_role('button', name='Schedule care', exact=True).click()
            expect(nurse_record.get_by_label('Kind',exact=True).locator('option[value="procedure"]')).to_have_count(0)
            expect(nurse_record.get_by_label('Kind',exact=True).locator('option[value="medication"]')).to_have_count(0)
            nurse_record.get_by_role('button', name='Handover', exact=True).click()
            nurse_record.get_by_role('button', name='Accept handover', exact=True).click()
            expect(nurse_record.get_by_text('Accepted', exact=True)).to_be_visible()
        finally:
            nurse_context.close()
        record.get_by_role('button', name='Discharge', exact=True).click()
        for label in ['Medical discharge approved','Owner instructions prepared','Take-home medicines reconciled / not required',
                      'Follow-up and pending-result responsibility assigned','Owner informed and collection arranged']:
            record.get_by_label(re.compile('^'+re.escape(label))).check()
        self.click_save(record.get_by_role('button', name='Save preparation', exact=True), '/discharge-checklist')
        record.get_by_label('Departure / handover note', exact=True).fill('Fictional owner collection; clinician retains diagnostic communication follow-up')
        departed = self.click_save(record.get_by_role('button', name='Record patient departure', exact=True), '/discharge')
        self.assertEqual(departed['stage'], 'discharged')
        record.get_by_role('button',name='Handover',exact=True).click()
        expect(record.get_by_role('button',name='Save handover',exact=True)).to_have_count(0)
        record.get_by_role('button', name='Close patient record', exact=True).click()
        expect(self.page.get_by_role('button', name=animal_name, exact=True)).not_to_be_visible()
        self.open_page('clinical', 'followups')
        expect(self.page.get_by_role('button', name=animal_name, exact=True)).to_be_visible()
        persisted = self.api('GET', '/admissions/' + admission['id'])
        self.assertEqual(persisted['condition'], 'priority_review')
        self.assertEqual(persisted['tasks'][0]['status'], 'completed')
        self.assertIsNotNone(persisted['handover']['acceptedAt'])
        self.assertEqual(persisted['results'][0]['status'], 'reviewed')
        self.assert_clean()

    def test_03_mobile_tablet_rtl_and_keyboard(self):
        self.login()
        for width, height in [(390,844),(768,1024),(1440,1000)]:
            self.page.set_viewport_size({'width':width,'height':height})
            self.assertLessEqual(self.page.evaluate('document.documentElement.scrollWidth'), width+1,
                                 f'Horizontal page overflow at {width}px')
        self.page.set_viewport_size({'width':390,'height':844})
        self.page.get_by_role('button',name='Toggle navigation',exact=True).click()
        expect(self.page.get_by_role('link',name='All modules',exact=False).first).to_be_visible()
        self.page.keyboard.press('Escape')
        self.page.get_by_label('Find patient',exact=True).fill('Rocky')
        opener = self.page.get_by_role('button',name='Rocky',exact=True)
        opener.click()
        expect(self.page.get_by_role('dialog',name='Inpatient record')).to_be_visible()
        self.page.keyboard.press('Escape')
        expect(self.page.get_by_role('dialog',name='Inpatient record')).not_to_be_visible()
        expect(opener).to_be_focused()
        self.page.screenshot(path=str(OUT/'whiteboard-mobile.png'),full_page=False)
        self.page.set_viewport_size({'width':1440,'height':1000})
        self.page.goto(BASE+'/settings',wait_until='domcontentloaded')
        self.page.locator('.settings-language').click()
        expect(self.page.locator('.app-shell')).to_have_attribute('dir','rtl')
        self.page.goto(BASE+'/whiteboard',wait_until='domcontentloaded')
        # A full navigation and subsequent in-app transitions preserve language.
        expect(self.page.locator('html')).to_have_attribute('lang', 'ar')
        self.open_page('admin', 'settings')
        expect(self.page.locator('.settings-language')).to_have_text('English')
        self.open_page('inpatient', 'whiteboard')
        expect(self.page.locator('.app-shell')).to_have_attribute('dir','rtl')
        self.assertLessEqual(self.page.evaluate('document.documentElement.scrollWidth'),1441)
        self.page.screenshot(path=str(OUT/'whiteboard-rtl.png'),full_page=False)
        self.assert_clean()

    def test_04_stale_snapshot_error_and_recovery(self):
        self.login()
        outage = True

        def respond(route):
            if not outage:
                return route.continue_()
            route.fulfill(status=503, headers={'X-API-Version': '2', 'X-Request-ID': 'test-outage'},
                          json={'success': False, 'code': 'SERVICE_UNAVAILABLE', 'errors': [],
                                'message': 'Controlled test outage', 'requestId': 'test-outage'})

        self.page.route('**/api/whiteboard', respond)
        refresh = self.page.get_by_role('button', name='Refresh', exact=True)
        alert = self.page.get_by_role('alert').filter(has_text='Updates are unavailable.')
        with self.page.expect_response('**/api/whiteboard') as failed:
            refresh.click()
        self.assertEqual(failed.value.status, 503)
        expect(alert).to_contain_text('Controlled test outage')
        expect(alert).to_contain_text('Showing the last successful snapshot')
        expect(self.page.get_by_role('button', name='Rocky', exact=True)).to_be_visible()
        outage = False
        with self.page.expect_response('**/api/whiteboard') as restored:
            refresh.click()
        self.assertEqual(restored.value.status, 200)
        expect(alert).not_to_be_visible()
        expect(refresh).to_be_enabled()
        self.assert_clean()

    def test_05_tenant_switch_clears_old_data_and_no_stored_session(self):
        self.login()
        fixture = self.fixture()
        self.page.get_by_role('button',name='Sign out',exact=True).click()
        expect(self.page.get_by_role('heading',name='Sign in to your clinic',exact=True)).to_be_visible()
        self.login(tenant='demo2')
        expect(self.page.get_by_text('Second Demonstration Clinic',exact=False).first).to_be_visible()
        response=self.page.request.get(BASE+'/api/admissions/'+fixture['id'])
        self.assertEqual(response.status,404)
        self.assertNotIn(fixture['animalName'],self.page.locator('body').inner_text())
        self.assertEqual(self.page.evaluate('localStorage.length'),0)
        self.assertEqual(self.page.evaluate('sessionStorage.length'),0)
        expect(self.page.get_by_text('Asia/Dubai',exact=False).first).to_be_visible()
        self.assert_clean()

    def test_06_live_update_reaches_second_browser_session(self):
        self.login()
        second = self.browser.new_context(viewport={'width':1280,'height':900})
        try:
            page=second.new_page()
            self.login(page,email='doctor2@demo.vet')
            expect(page.get_by_text('Live updates',exact=False).first).to_be_visible()
            record=self.fixture()
            expect(page.get_by_role('button',name=record['animalName'],exact=True)).to_be_visible(timeout=7000)
        finally:
            second.close()
        self.assert_clean()

    def test_07_all_sixty_module_forms_create_read_and_edit(self):
        from module_browser import run_module_checks
        REPORT['moduleChecks']=run_module_checks(self.browser,BASE,PASSWORD,OUT)
        self.assertEqual(REPORT['moduleChecks']['modulesPassed'],60)

    def test_08_untrusted_record_text_is_rendered_as_text(self):
        self.login()
        payload='<img src=x onerror="window.injectedRecordScript=true">'
        owner=self.api('POST','/owners',{'name':self.prefix+payload,'notes':'Fictional escaping test'})
        self.api('POST','/animals',{'ownerId':owner['id'],'name':self.prefix+' Text check','species':'Cat','alerts':[payload]})
        self.open_page('reception', 'directory')
        self.page.get_by_label('Search registry',exact=True).fill(self.prefix)
        self.page.get_by_role('button',name='Open chart',exact=True).click()
        expect(self.page.locator('.dossier').get_by_text(payload,exact=True)).to_be_visible()
        self.assertEqual(self.page.locator('img[src="x"]').count(),0)
        self.assertFalse(self.page.evaluate('Boolean(window.injectedRecordScript)'))
        self.assert_clean()


    def test_09_module_navigation(self):
        self.login()
        page = self.page
        page.get_by_role('button', name='Expand Billing', exact=True).click()
        page.locator('#branch-billing').get_by_text('Billing desk', exact=True).click()
        page.locator('.page-switcher a[href="/modules?module=invoices"]').click()
        expect(page.locator('.branch-children .chosen span').first).to_have_text('Billing desk')
        expect(page.locator('.page-switcher [aria-current="page"]')).to_contain_text('Invoices & credits')
        access = page.locator('.register-info')
        expect(access).to_contain_text('View only')
        access.get_by_text('About this register', exact=True).click()
        expect(access.get_by_text('Your role can review records here.', exact=False)).to_be_visible()
        expect(page.locator('.page-content .heading-actions .primary')).to_have_count(0)
        self.open_page('inpatient', 'kennels')
        page.reload(wait_until='domcontentloaded')
        expect(page.locator('.page-switcher [aria-current]')).to_have_text('Kennels')
        page.locator('.page-switcher a[href="/whiteboard"]').click()
        expect(page.get_by_role('heading', name='Inpatient whiteboard', exact=True)).to_be_visible()
        page.go_back()
        expect(page.locator('.page-switcher [aria-current]')).to_have_text('Kennels')
        page.locator('.clinic-path a[href="/modules"]').click()
        page.get_by_label('Find a module or page').fill('opd vitals')
        page.locator('.menu-page[data-page="observations"]').click()
        expect(page.locator('.page-switcher [aria-current]')).to_contain_text('Vitals')
        self.assert_clean()


    def test_10_ward_filters_and_registry_views(self):
        self.login()
        page = self.page
        metrics = page.locator('.ward-metrics')
        care = page.get_by_label('Care & responsibility', exact=True)
        for tile, value in [('priority', 'attention'), ('overdue', 'overdue'), ('result', 'review')]:
            button = metrics.locator('.' + tile + '-count')
            button.click()
            expect(button).to_have_attribute('aria-pressed', 'true')
            expect(care).to_have_value(value)
        page.get_by_label('Find patient', exact=True).fill('Simba')
        metrics.locator('.census-count').click()
        expect(care).to_have_value('')
        expect(page.get_by_label('Find patient', exact=True)).to_have_value('')
        expect(page.get_by_role('button', name='Rocky', exact=True)).to_be_visible()
        self.open_page('reception', 'directory')
        expect(page.locator('.pet-card').first).to_be_visible()
        page.get_by_role('button', name='Card view').click()
        expect(page.locator('.as-cards .pet-card').first).to_be_visible()
        for width in [390, 768, 1440]:
            page.set_viewport_size({'width': width, 'height': 960})
            self.assertLessEqual(page.evaluate('document.documentElement.scrollWidth'), width + 1)
        page.get_by_role('button', name='List view').click()
        expect(page.locator('.as-cards')).to_have_count(0)
        self.assert_clean()


    def test_11_master_list_editor_and_inactive_filter(self):
        self.login(email="admin@demo.vet")
        page = self.page
        page.locator('.branch-head a[href="/masters"]').click()
        expect(page.locator(".submodule-card")).to_have_count(6)
        expect(page.locator(".menu-page")).to_have_count(26)
        page.locator('[data-page="master_departments"]').click()
        page.get_by_role("button", name="Add department", exact=True).click()
        dialog = page.get_by_role("dialog")
        code = "QA" + uuid.uuid4().hex[:8].upper()
        name = "Test department " + code
        dialog.locator('[name="code"]').fill(code)
        dialog.locator('[name="name"]').fill(name)
        dialog.get_by_role("button", name="Save department").click()
        page.get_by_role("button", name="Edit " + name, exact=True).click()
        dialog.get_by_role("checkbox", name="Active").uncheck()
        dialog.get_by_role("button", name="Save changes").click()
        expect(dialog).to_have_count(0)
        page.locator(".master-filter button").last.click()
        page.get_by_label("Search entries").fill(code)
        expect(page.locator(".master-panel tbody tr")).to_have_count(1)
        expect(page.locator(".master-panel .pill")).to_have_text("Inactive")
        self.assert_clean()

    def test_12_master_lists_for_staff(self):
        self.login()
        self.page.locator('.branch-head a[href="/masters"]').click()
        self.page.locator('[data-page="master_species"]').click()
        expect(self.page.locator(".master-panel tbody tr").first).to_be_visible()
        expect(self.page.locator("v-masters .primary, .master-actions")).to_have_count(0)
        self.assert_clean()

    def test_13_audit_privacy_and_pagination(self):
        self.login()
        stay = self.fixture()
        marker = uuid.uuid4().hex
        self.api('POST', '/admissions/' + stay['id'] + '/condition',
                 {'version': stay['version'], 'condition': 'stable', 'note': marker})
        first = self.api('GET', '/audit?page=0&size=50')
        if not first['more']:
            for index in range(51 - len(first['items'])):
                self.api('POST', '/owners', {'name': self.prefix + ' Audit ' + str(index)})
        self.page.goto(BASE + '/audit?entity=' + stay['id'])
        feed = self.page.locator('vet-audit')
        expect(feed).to_contain_text('Clinical note hidden')
        expect(feed).not_to_contain_text(marker)
        feed.get_by_role('button', name='View clinical note', exact=True).click()
        expect(feed).to_contain_text(marker)
        feed.get_by_role('button', name='Hide clinical note', exact=True).click()
        expect(feed).not_to_contain_text(marker)
        feed.get_by_role('button', name='Clear filter', exact=True).click()
        pager = feed.locator('vet-pager')
        pager.get_by_role('button', name='Next', exact=True).click()
        expect(pager).to_contain_text('Page 2')
        pager.get_by_role('button', name='Previous', exact=True).click()
        expect(pager).to_contain_text('Page 1')
        self.assert_clean()

    def test_14_repeated_navigation_retention(self):
        self.login()
        devtools = self.context.new_cdp_session(self.page)

        def sample():
            devtools.send('HeapProfiler.collectGarbage')
            dom = devtools.send('Memory.getDOMCounters')
            return {'heapBytes': devtools.send('Runtime.getHeapUsage')['usedSize'],
                    'nodes': dom['nodes'], 'listeners': dom['jsEventListeners']}

        def round_trip():
            self.open_page('admin', 'settings')
            expect(self.page.locator('.settings-language')).to_be_visible()
            self.open_page('inpatient', 'whiteboard')
            expect(self.page.get_by_role('button', name='Rocky', exact=True)).to_be_visible()

        try:
            round_trip()  # Warm lazy routes and the component caches.
            before = sample()
            for _ in range(8):
                round_trip()
            after = sample()
            REPORT['navigationMemory'] = {'baseline': before, 'afterEightReturns': after}
            print('Navigation memory', before, after)
            # A short regression check for retained pages, not an absolute device budget.
            for metric, allowance in [('heapBytes', 8 * 1024 * 1024), ('nodes', 2000), ('listeners', 300)]:
                self.assertLessEqual(after[metric] - before[metric], allowance, metric)
        finally:
            devtools.detach()
        self.assert_clean()


    def test_15_owner_access_and_ward_observations(self):
        self.login()
        p = self.page
        stay = self.fixture()
        p.goto(BASE + '/patient/' + stay['animalId'])
        p.get_by_role('button', name='Create booking code', exact=True).click()
        p.get_by_role('button', name='Issue private code', exact=True).click()
        code = p.get_by_label('One-use code').input_value()
        self.assertTrue(code)
        p.locator('vet-booking-access').get_by_role('button', name='Close', exact=True).click()
        owner = self.browser.new_context()
        try:
            public = owner.new_page()
            public.goto(BASE + '/today')
            public.get_by_role('button', name='Manage an appointment').click()
            public.get_by_label('Booking code').fill(code)
            public.get_by_role('button', name='Find appointments').click()
            expect(public.get_by_label('Visit date')).to_be_visible()
            self.assertNotIn(code, public.url)
        finally:
            owner.close()
        p.get_by_role('button', name='Open inpatient record').click()
        p.get_by_role('button', name='Observations', exact=True).click()
        p.get_by_label('Pulse (beats/min)').fill('78')
        p.get_by_label('Observation note').fill('Fictional bedside round')
        p.get_by_role('button', name='Record observations', exact=True).click()
        expect(p.get_by_text('Fictional bedside round',exact=True)).to_be_visible()
        self.assert_clean()

    def test_16_revise_sign_and_append_to_consultation(self):
        self.login()
        p = self.page
        session = self.api('GET','/auth/me')
        patient = self.fixture()['animalId']
        note = self.api('POST','/work/encounter',{'fields': {
            'branch':session['tenant']['id'], 'patient':patient, 'provider':session['user']['id'],
            'name':self.prefix + ' Consultation', 'body':'Fictional history'}})
        url = BASE + '/work/encounter?record=' + note['id']
        dialog = p.locator('vet-modal')
        def transition(label, fields):
            p.goto(url)
            button = dialog.get_by_role('button', name=label, exact=True)
            button.click()
            for caption, text in fields.items():
                dialog.get_by_label(caption, exact=True).fill(text)
            expect(dialog.locator('.notice.warning')).to_be_visible()
            self.click_save(button, '/api/work/encounter')
            expect(dialog).to_have_count(0)
        transition('Revise draft', {'Assessment':'Fictional assessment','Reason for revision':'Review completed'})
        transition('Sign note', {})
        transition('Add signed addendum', {'Signed addendum':'Fictional correction'})
        p.goto(url)
        expect(dialog.get_by_text('Fictional assessment',exact=True)).to_be_visible()
        expect(dialog.get_by_text('Fictional correction',exact=True)).to_be_visible()
        expect(dialog.get_by_role('button',name='Revise draft')).to_have_count(0)
        self.assert_clean()


    def test_17_operations_desk(self):
        self.login(email='admin@demo.vet')
        p = self.page
        p.goto(BASE + '/desk')
        desk = p.locator('vet-desk')
        expect(desk.get_by_text('Outstanding now', exact=True)).to_be_visible()
        desk.get_by_role('button', name='العربية', exact=True).click()
        expect(desk.locator('section.desk')).to_have_attribute('dir','rtl')
        desk.get_by_role('button', name='English', exact=True).click()
        desk.get_by_role('button', name='Staff access', exact=True).click()
        desk.get_by_role('button', name='Add staff', exact=True).click()
        expect(p.get_by_role('dialog').get_by_label('Work email')).to_be_visible()
        p.keyboard.press('Escape')
        desk.get_by_role('button', name='Country review', exact=True).click()
        expect(desk.get_by_role('button', name='New tax profile')).to_be_visible()
        p.set_viewport_size({'width':390, 'height':844})
        self.assertTrue(desk.evaluate('(el) => el.scrollWidth <= el.clientWidth + 1'))
        self.assert_clean()


    def test_18_accounting_mobile_journey(self):
        self.login(email='admin@demo.vet')
        p = self.page
        p.set_viewport_size({'width': 360, 'height': 740})
        p.goto(BASE+'/desk?view=ledger')
        desk = p.locator('vet-desk')
        dialog = p.get_by_role('dialog')
        def command(scope, label):
            scope.get_by_role('button', name=label, exact=True).click()
        def save(label):
            dialog.locator('[name=note]').fill('Fictional monthly charge')
            command(dialog, label)
            expect(dialog).not_to_be_visible()
            expect(desk.locator('.list')).to_be_visible()
        command(desk, 'Post adjustment')
        expect(dialog.locator('button[type=submit]')).to_be_disabled()
        dialog.locator('[name=reference]').fill(self.prefix+'-fee')
        dialog.locator('[name=amount]').fill('7.15')
        save('Post adjustment')
        expect(desk.locator('article').filter(has_text=self.prefix+'-fee')).to_be_visible()
        picker = desk.locator('.section-picker select')
        picker.select_option('bank')
        command(desk,'Import statement')
        day = desk.locator('input[name=through]').input_value()
        xml = f"""<Document xmlns="urn:iso:std:iso:20022:tech:xsd:camt.053.001.08">
          <BkToCstmrStmt><Stmt><Acct><Id><Othr><Id>TEST1234</Id></Othr></Id></Acct>
          <Ntry><Amt Ccy="INR">7.15</Amt><CdtDbtInd>DBIT</CdtDbtInd><Sts><Cd>BOOK</Cd></Sts>
          <BookgDt><Dt>{day}</Dt></BookgDt><AcctSvcrRef>{self.prefix}-statement</AcctSvcrRef>
          </Ntry></Stmt></BkToCstmrStmt></Document>"""
        def upload(content):
            dialog.locator('input[type=file]').set_input_files(dict(name='sample.xml',mimeType='application/xml',buffer=content.encode()))
        upload(xml.replace('INR','AED'))
        expect(dialog).to_contain_text("Choose a camt.")
        expect(dialog.locator('[name=statement]')).to_have_value("")
        upload(xml)
        expect(dialog.locator('[name=statement]')).to_have_value(f'{day},AC-1234/{self.prefix}-statement,-7.15')
        save('Import statement')
        row = desk.locator('article').filter(has_text=self.prefix+'-statement')
        command(row,'Match postings')
        dialog.locator('[name=matchQuery]').fill(self.prefix+'-fee')
        command(dialog,'Search postings')
        dialog.locator('.match-list label').filter(has_text=self.prefix+'-fee').locator('input').check()
        expect(dialog.locator('.match-total')).to_contain_text('0.00')
        self.assertLessEqual(dialog.evaluate('d=>d.scrollWidth-d.clientWidth'),1)
        save('Match postings')
        expect(row).to_contain_text(self.prefix+'-fee')
        command(row,'Undo match')
        save('Undo match')
        expect(row).to_contain_text('Match postings')
        picker.select_option('accounts')
        with p.expect_download() as exported:
            command(desk,'Export CSV')
        self.assertIn('Bank fees',exported.value.path().read_text(encoding='utf-8-sig'))
        desk.locator('details summary').filter(has_text='Export in another currency').click()
        desk.locator('[name=targetCurrency]').select_option('GBP')
        desk.locator('[name=rate]').fill('0.01')
        with p.expect_download() as report:
            command(desk,'Export CSV · GBP')
        data = report.value.path().read_text(encoding='utf-8-sig')
        self.assertIn('report_currency,manual_rate',data)
        self.assertIn('"GBP",0.01',data)
        self.assert_clean()

    def test_20_video_room_with_synthetic_media(self):
        self.login()
        self.page.set_viewport_size(dict(width=390,height=844))
        session=self.api("GET","/auth/me")
        pet=self.fixture()["animalId"]
        start=(datetime.now(ZoneInfo("UTC"))+timedelta(days=85)).replace(second=0,microsecond=0)
        video=self.api("POST","/work/video",{"fields":dict(
            patient=pet,branch=session["tenant"]["id"],provider=session["user"]["id"],
            name="Fictional call",start=start.isoformat(),end=(start+timedelta(minutes=15)).isoformat())})
        p=self.page
        p.goto(BASE+"/room.html#"+video["id"])
        p.locator("#start").click()
        expect(p.locator("#code")).to_be_visible(timeout=20000)
        code=p.locator("#code").input_value()
        self.assertEqual(len(code),101)
        guest=self.browser.new_context(viewport=dict(width=320,height=640))
        try:
            owner=guest.new_page()
            owner.goto(BASE+"/room.html")
            owner.locator("#code").fill(code)
            owner.locator("#start").click()
            for page in [p,owner]:
                expect(page.locator("#status")).to_have_text("Connected",timeout=35000)
                self.assertTrue(page.locator("#remote").evaluate("v=>v.srcObject.getVideoTracks().length===1"))
                page.locator("#mic").click()
                expect(page.locator("#mic")).to_have_text("Unmute")
            replay=owner.request.post(BASE+"/api/owner-call",data={"action":"offer","code":code})
            self.assertEqual(replay.status,404)
            p.locator("#end").click()
            self.assertTrue(p.locator("#self").evaluate("v=>!v.srcObject"))
        finally:
            guest.close()
        self.assert_clean()

    def test_21_attendance(self):
        self.login()
        p=self.page
        p.goto(BASE+"/desk?view=team")
        desk=p.locator("vet-desk")
        for label in ["Clock in","Clock out"]:
            desk.get_by_role("button",name=label,exact=True).click()
            dialog=p.get_by_role("dialog")
            dialog.locator("[name=note]").fill(self.prefix+" shift")
            dialog.locator("[type=submit]").click()
            expect(dialog).not_to_be_visible()
            expect(desk.locator(".list")).to_contain_text(self.prefix+" shift")
            p.goto(BASE+"/desk?view=team")
        self.assert_clean()

    def test_22_arabic_interface(self):
        from responsive import check_widths
        p = self.page
        p.goto(BASE + '/whiteboard')
        p.locator('.login-panel .language-action').click()
        expect(p.locator('html')).to_have_attribute('lang', 'ar')
        expect(p.locator('html')).to_have_attribute('dir', 'rtl')
        self.assertEqual(p.evaluate('({ ...localStorage })'), {'vet.language': 'ar'})
        check_widths(p, 'Arabic login')
        p.locator('[formcontrolname=tenantCode]').fill('demo')
        p.locator('[formcontrolname=email]').fill('admin@demo.vet')
        p.locator('[formcontrolname=password]').fill(PASSWORD)
        p.get_by_role('button', name='تسجيل الدخول', exact=True).click()
        expect(p.get_by_role('heading', name='لوحة التنويم', exact=True)).to_be_visible()
        expect(p.locator('option[value="stable"]').first).to_have_text('مستقرة')
        expect(p.get_by_role('button', name='Rocky', exact=True)).to_be_visible()
        check_widths(p, 'Arabic whiteboard')
        p.set_viewport_size({'width': 320, 'height': 640})
        p.locator('.mobile-toggle').click()
        sidebar = p.locator('.sidebar.expanded')
        expect(sidebar).to_be_in_viewport()
        expect(sidebar).to_contain_text('جميع الوحدات')
        search = sidebar.locator('.module-filter input')
        search.fill('المَوَاعِيد')
        expect(sidebar.locator('.menu-hit').first).to_be_visible()
        search.fill('appointments')
        expect(sidebar.locator('.menu-hit').first).to_be_visible()
        search.fill('')
        p.keyboard.press('Escape')
        p.locator('.add-global').click()
        expect(p.get_by_role('dialog')).to_contain_text('تسجيل مريض')
        check_widths(p, 'Arabic registration')
        p.keyboard.press('Escape')
        for route, selector in [('/masters/tariffs', '.master-title h1'),
                                ('/work/invoice', '.work-head h1'),
                                ('/desk?view=team', 'vet-desk h1'),
                                ('/modules?module=clients', '.page-content h1')]:
            p.goto(BASE + route)
            expect(p.locator('html')).to_have_attribute('dir', 'rtl')
            expect(p.locator(selector).first).to_have_text(re.compile('[ء-ي]'))
            check_widths(p, 'Arabic ' + route)
        p.get_by_role('button', name='+ إضافة سجل عميل', exact=True).click()
        dialog = p.get_by_role('dialog')
        field = dialog.locator('select[data-field=party_type]')
        expect(field.locator('option[value=Person]')).to_have_text('شخص')
        field.select_option(label='شخص')
        expect(field).to_have_value('Person')
        name = dialog.locator('[data-field=display_name]')
        name.fill('منى • Sam 123')
        check_widths(p, 'Arabic register')
        expect(name).to_have_value('منى • Sam 123')
        p.keyboard.press('Escape')
        p.goto(BASE + '/room.html')
        expect(p.locator('h1')).to_have_text('استشارة بالفيديو')
        p.locator('#language').click()
        expect(p.locator('html')).to_have_attribute('dir', 'ltr')
        p.goto(BASE + '/whiteboard')
        expect(p.get_by_role('heading', name='Inpatient whiteboard', exact=True)).to_be_visible()
        expect(p.locator('html')).to_have_attribute('lang', 'en')
        self.assert_clean()

    def test_19_screen_matrix(self):
        from responsive import check_widths as inspect_layout
        failures = []
        def check_widths(page, name):
            inspect_layout(page, name, failures)
        p = self.page
        p.goto(BASE+'/today')
        expect(p.locator('input[type=password]').first).to_be_visible()
        check_widths(p, 'login')
        for button, heading in [('Manage an appointment','Manage an appointment'),
                                ('Activate staff invitation','Activate staff access'),
                                ('Owner access · View a shared summary','Shared visit summary')]:
            p.get_by_role('button',name=button,exact=True).click()
            expect(p.get_by_role('heading',name=heading,exact=True)).to_be_visible()
            check_widths(p,heading)
            p.reload(wait_until='domcontentloaded')
        self.login(email='admin@demo.vet')
        p.locator('.skip-content').focus()
        p.keyboard.press('Enter')
        expect(p.locator('#clinic-content')).to_be_focused()
        p.set_viewport_size({'width':320,'height':640})
        opener=p.get_by_role('button',name='Toggle navigation',exact=True)
        opener.click()
        expect(p.locator('.mobile-sidebar-close')).to_be_focused()
        p.keyboard.press('Shift+Tab')
        expect(p.locator('.sidebar > a[href="/desk"]')).to_be_focused()
        p.keyboard.press('Escape')
        expect(opener).to_be_focused()
        p.get_by_role('button',name='Register patient',exact=True).first.click()
        expect(p.get_by_role('dialog')).to_be_visible()
        check_widths(p,'patient registration')
        p.keyboard.press('Escape')
        expect(p.get_by_role('dialog')).not_to_be_visible()
        p.keyboard.press('Control+k')
        expect(p.get_by_role('dialog')).to_be_visible()
        check_widths(p,'patient finder')
        p.keyboard.press('Escape')
        p.set_viewport_size({'width':1440,'height':960})
        p.goto(BASE+'/modules')
        expect(p.locator('.directory-heading').first).to_be_visible()
        check_widths(p,'directory')
        areas=set(p.locator('a.directory-heading').evaluate_all('links=>links.map(a=>a.getAttribute("href"))'))
        self.assertEqual(len(areas), 27)
        targets=set()
        for href in sorted(areas):
            p.goto(BASE+href,wait_until='domcontentloaded')
            expect(p.locator('.menu-page').first).to_be_visible()
            check_widths(p,href)
            targets.update(p.locator('a.menu-page:not(.register-link)').evaluate_all('links=>links.map(a=>a.getAttribute("href"))'))
        self.assertGreaterEqual(len([url for url in targets if url.startswith('/masters/')]),26)
        self.assertGreaterEqual(len([url for url in targets if url.startswith('/work/')]),50)
        p.goto(BASE+'/desk')
        expect(p.locator('vet-desk .list')).to_be_visible()
        views=p.locator('.section-picker option').evaluate_all('options=>options.map(o=>o.value)')
        self.assertIn('bank',views)
        targets.update('/desk?view='+v for v in views)
        patients = self.api('POST','/directory/search',{'q':'Rocky'})['items']
        self.assertTrue(patients)
        targets.add('/patient/'+patients[0]['id'])
        for href in sorted(targets):
            p.goto(BASE+href,wait_until='domcontentloaded')
            if href.startswith('/desk'):
                expect(p.locator('vet-desk .list, vet-desk .panel').first).to_be_visible()
            elif href.startswith('/work/'):
                expect(p.locator('.work-head h1')).to_be_visible()
            elif href.startswith('/masters/'):
                expect(p.locator('.master-title')).to_be_visible()
                add=p.locator('.page-content .heading-actions button.primary')
                add.click()
                expect(p.get_by_role('dialog')).to_be_visible()
                check_widths(p,href+' editor')
                p.keyboard.press('Escape')
            else:
                expect(p.locator('.page-content h1,.page-content h2').first).to_be_visible()
            check_widths(p,href)
        self.assertFalse(failures, str(failures[:25]))
        print('Responsive audit covered',len(areas),'module groups and',len(targets),'destinations plus all register forms',flush=True)
        self.assert_clean()

if __name__ == '__main__':
    suite=(unittest.defaultTestLoader.loadTestsFromNames(
        ['BrowserJourneys.'+name for name in sys.argv[1:]], module=sys.modules[__name__])
        if len(sys.argv)>1 else unittest.defaultTestLoader.loadTestsFromTestCase(BrowserJourneys))
    result=unittest.TextTestRunner(verbosity=2).run(suite)
    REPORT.update(testsRun=result.testsRun,successful=result.wasSuccessful(),failures=len(result.failures),errors=len(result.errors))
    (OUT/'browser-summary.json').write_text(json.dumps(REPORT,indent=2,ensure_ascii=False))
    raise SystemExit(0 if result.wasSuccessful() else 1)
