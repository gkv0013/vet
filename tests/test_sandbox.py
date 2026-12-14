"""Offline contracts. All addresses, credentials and replies are fixtures."""
import tempfile
import shutil
import subprocess
import sys
import unittest
from pathlib import Path

from bridge.claims import identity, https
from bridge.sandbox import API, CHECKOUT, checkout, process, whatsapp, email_check, sms_check
from scripts.archive import verify, digest

ENV = dict(TEST_TENANT="demo", VET_BRIDGE_KEY="fixture", STRIPE_TEST_KEY="sk_test_fixture",
           TEST_RETURN_URL="https://clinic.example/desk", META_TEST_PHONE_ID="1234",
           META_VERSION="v23.0", META_TEST_TOKEN="sample", META_TEST_APPROVED="yes", META_TEST_TO="12025550101")
JOB = dict(id="test-job", lease="test-lease", currency="GBP", amountMinor=725, testOnly=True)
SESSION = dict(id="cs_test_sample", client_reference_id=JOB["id"], currency="gbp", amount_total=725,
               livemode=False, status="open", payment_status="unpaid", url="https://checkout.stripe.com/c/test")


class SandboxTests(unittest.TestCase):
    def test_four_currencies_and_idempotency(self):
        for currency in ("INR", "GBP", "AED", "SAR"):
            def provider(url, token, body, **kwargs):
                self.assertEqual(url, CHECKOUT)
                self.assertEqual(kwargs["key"], JOB["id"])
                self.assertEqual(body["line_items[0][price_data][currency]"], currency.lower())
                self.assertNotIn("patient", str(body))
                return dict(SESSION, currency=currency.lower())
            self.assertEqual(checkout(dict(JOB, currency=currency), ENV, provider)["action"], "ready")

    def test_reconcile_test_session(self):
        def provider(url, _):
            self.assertEqual(url, CHECKOUT + "/" + SESSION["id"])
            return dict(SESSION, payment_status="paid")
        result = checkout(dict(JOB, reference=SESSION["id"]), ENV, provider)
        self.assertEqual(result["action"], "paid")
        self.assertIs(result["live"], False)
        expired = dict(SESSION, status="expired")
        self.assertEqual(checkout(JOB, ENV, lambda *a, **k: expired)["action"], "expired")

    def test_reject_mismatches(self):
        for bad in [dict(livemode=True), dict(amount_total=726), dict(client_reference_id="different"),
                    dict(id="live"), dict(currency="usd")]:
            with self.assertRaises(ValueError):
                checkout(JOB, ENV, lambda *a, **k: dict(SESSION, **bad))
        with self.assertRaises(ValueError):
            checkout(JOB, dict(ENV, STRIPE_TEST_KEY="disabled"), self.fail)

    def test_message_uses_fixed_number_and_template(self):
        def provider(url, token, payload):
            self.assertEqual(payload["to"], ENV["META_TEST_TO"])
            self.assertEqual(payload["template"]["name"], "hello_world")
            self.assertNotIn("clinical", str(payload))
            return {"messages": [{"id": "wamid.abc"}]}
        result = whatsapp(dict(JOB, body="clinical", to="other"), ENV, provider)
        self.assertEqual(result["action"], "accepted")
        with self.assertRaises(ValueError):
            whatsapp(JOB, dict(ENV, META_TEST_APPROVED="no"), self.fail)

    def test_isolated_email_and_sms(self):
        sid = "AC" + "a" * 32
        job = dict(JOB, body="private", recipient="owner@private.example")
        config = dict(ENV, SMS_TEST_ENABLED="yes", TWILIO_TEST_SID=sid, TWILIO_TEST_TOKEN="test",
                      EMAIL_TEST_ENABLED="yes", SENDGRID_TEST_KEY="SG.example")
        def provider(url, token, body, **options):
            self.assertNotIn("private", str(body))
            if options.get("validation"):
                self.assertEqual(url, "https://api.sendgrid.com/v3/mail/send")
                self.assertIs(body["mail_settings"]["sandbox_mode"]["enable"], True)
                self.assertEqual(body["personalizations"][0]["to"][0]["email"], "owner@example.invalid")
                return {"status":200}
            self.assertEqual(options["basic_user"], sid)
            self.assertEqual(body["From"], "+15005550006")
            self.assertEqual(body["To"], "+12025550101")
            return {"account_sid":sid, "sid":"SM"+"2"*32}
        for adapter in [email_check, sms_check]:
            self.assertEqual(adapter(job, config, provider)["action"], "accepted")
            with self.assertRaises(ValueError):
                adapter(dict(job,testOnly=False), config, provider)
            with self.assertRaises(ValueError):
                adapter(job, dict(config, SMS_TEST_ENABLED="",EMAIL_TEST_ENABLED=""), provider)
        with self.assertRaises(ValueError):
            email_check(job, config, lambda *args, **kw: {"status":202})
        with self.assertRaises(ValueError):
            sms_check(job, config, lambda *args, **kw: {"account_sid":"unrelated","sid":"SM"+"2"*32})

    def test_timeout_does_not_resend(self):
        events = []

        def service(url, token, body):
            if url == API:
                events.append(body["action"])
                return JOB
            events.append("send")
            raise TimeoutError()
        process("whatsapp", ENV, service)
        self.assertEqual(events, ["take", "send", "uncertain"])

    def test_verified_identity_requires_mfa_and_fixed_issuer(self):
        iss = https("https://accounts.example/")
        claims = dict(iss=iss, email_verified=True, amr=["pwd", "otp"], email="user@example.com", sub="subject")
        self.assertEqual(identity(claims, iss, "demo")["tenant"], "demo")
        for bad in (dict(email_verified=False), dict(amr=["pwd"]), dict(iss="other"), dict(amr="mfa"), dict(sub="")):
            with self.assertRaises(ValueError):
                identity(dict(claims, **bad), iss, "demo")
        with self.assertRaises(ValueError):
            https("http://example.com")

    def test_key_upgrade_preserves_existing_credentials(self):
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder)
            target = root / ".env"
            script = root / "scripts/configure_demo.py"
            script.parent.mkdir()
            shutil.copyfile(Path(__file__).resolve().parents[1] / "scripts/configure_demo.py", script)
            target.write_text("DEMO_PASSWORD=fixture\nVET_MFA_KEY=already_configured")
            def upgrade():
                subprocess.run([sys.executable, str(script), "--add-keys"], check=True, capture_output=True)
                return target.read_text()
            first = upgrade()
            self.assertEqual(first, upgrade())
            self.assertTrue(first.startswith("DEMO_PASSWORD=fixture\nVET_MFA_KEY=already_configured\n"))
            self.assertEqual(first.count("VET_BRIDGE_KEY="), 1)

    def test_archive_digest(self):
        with tempfile.TemporaryDirectory() as temp:
            archive = Path(temp) / "db.dump"
            archive.write_bytes(b"example")
            archive.with_suffix(".dump.sha256").write_text(digest(archive))
            self.assertEqual(verify(archive), digest(archive))
            archive.write_bytes(b"changed")
            with self.assertRaises(RuntimeError):
                verify(archive)
