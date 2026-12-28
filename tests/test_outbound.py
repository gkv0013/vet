"""Exercise private dispatch with no network access."""
from contextlib import redirect_stderr
from datetime import datetime, timedelta, timezone
import io
import os
from pathlib import Path
import smtplib
import ssl
import sys
import tempfile
import unittest
from unittest.mock import patch
from uuid import uuid4

from bridge import outbound as out


class DispatchTests(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.env = dict(
            VET_OUTBOUND_ENABLED="yes", VET_OUTBOUND_DIR=folder.name,
            VET_DISPATCH_ORIGIN="https://private.example", VET_DISPATCH_KEY="d"*32,
            VET_DISPATCH_TENANT=str(uuid4()), VET_DISPATCH_BRANCH=str(uuid4()),
            VET_PUBLIC_ORIGIN="https://public.example/", VET_SMTP_FROM="desk@example.invalid",
            VET_SMTP_HOST="smtp.example", VET_SMTP_USERNAME="mailer", VET_SMTP_PASSWORD="private",
            VET_SMS_URL="https://gateway.example/send", VET_SMS_KEY="s"*32,
            VET_WHATSAPP_URL="https://chat.example/send", VET_WHATSAPP_KEY="w"*32)
        self.job = dict(state="taken", id=str(uuid4()), lease=str(uuid4()), channel="Email",
                        recipient="owner@example.invalid", subject="Appointment", body="Test message",
                        code=self.env["VET_DISPATCH_TENANT"]+"."+"a"*64,
                        expires=(datetime.now(timezone.utc)+timedelta(minutes=5)).isoformat())
        post = patch.object(out, "post", side_effect=self.reply)
        smtp = patch.object(smtplib, "SMTP")
        self.addCleanup(post.stop)
        self.addCleanup(smtp.stop)
        self.post = post.start()
        self.smtp = smtp.start()
        self.client = self.smtp.return_value.__enter__.return_value
        self.client.send_message.return_value = {}
        self.status = "delivered"

    def reply(self, url, token, body, key=None):
        if key:
            self.key = key
            return dict(id=key, state=self.status, reference="mobile-12")
        self.assertEqual(url, "https://private.example/api/internal/dispatch")
        self.assertEqual(token, self.env["VET_DISPATCH_KEY"])
        if body["action"].startswith("take"):
            return self.job
        self.assertEqual(body["lease"], self.job["lease"])
        self.assertEqual(body["id"], self.job["id"])
        return dict(state=body["action"], reference=body["reference"])

    def test_booking_link_tls_and_private_journal(self):
        self.assertEqual(out.run("Booking", self.env), "bookingSent")
        self.assertEqual(self.post.call_args_list[0].args[2], {"action": "takeBooking"})
        self.assertEqual([m[0] for m in self.client.method_calls],
                         ["ehlo", "starttls", "ehlo", "login", "send_message"])
        tls = self.client.starttls.call_args.kwargs["context"]
        self.assertTrue(tls.check_hostname)
        self.assertEqual(tls.verify_mode, ssl.CERT_REQUIRED)
        msg = self.client.send_message.call_args.args[0]
        self.assertEqual(msg["To"], self.job["recipient"])
        self.assertIn("https://public.example/today#clinic="+self.job["code"], msg.get_content())
        journal = next(Path(self.env["VET_OUTBOUND_DIR"]).rglob("*.sqlite3")).read_bytes()
        for field in ("recipient", "body", "code"):
            self.assertNotIn(self.job[field].encode(), journal)

    def test_expired_booking_never_sends(self):
        self.job["expires"] = "2000-01-01T00:00:00Z"
        self.assertEqual(out.run("Booking", self.env), "bookingFailed")
        self.smtp.assert_not_called()

    def test_untrusted_booking_code_never_sends(self):
        self.job["code"] = str(uuid4())+"."+"a"*64
        with self.assertRaises(out.DispatchError):
            out.run("Booking", self.env)
        self.smtp.assert_not_called()

    def test_email_rejected_by_relay(self):
        self.client.send_message.side_effect = smtplib.SMTPDataError(550, b"rejected")
        self.assertEqual(out.run("Email", self.env), "failed")
        self.assertEqual(self.client.send_message.call_args.args[0].get_content().strip(), self.job["body"])

    def test_tls_downgrade_stops_before_auth(self):
        self.client.starttls.side_effect = smtplib.SMTPNotSupportedError()
        with self.assertRaises(smtplib.SMTPNotSupportedError):
            out.run("Email", self.env)
        self.client.login.assert_not_called()
        self.assertEqual(self.post.call_count, 1)

    def test_lost_send_response_cannot_replay_lease(self):
        self.client.send_message.side_effect = TimeoutError()
        with self.assertRaises(TimeoutError):
            out.run("Email", self.env)
        self.assertEqual(self.post.call_count, 1)
        with self.assertRaises(out.sqlite3.IntegrityError):
            out.run("Email", self.env)
        self.client.send_message.assert_called_once()

    def test_whatsapp_scoped_credentials_and_minimal_payload(self):
        self.job.update(channel="WhatsApp", recipient="+12025550102")
        self.assertEqual(out.run("WhatsApp", self.env), "delivered")
        self.assertEqual(self.post.call_args_list[1].args, (
            self.env["VET_WHATSAPP_URL"], self.env["VET_WHATSAPP_KEY"],
            dict(channel="WhatsApp", id=self.key, recipient="+12025550102", body=self.job["body"]), self.key))
        self.smtp.assert_not_called()

    def test_ack_timeout_only_retries_result(self):
        self.post.side_effect = [self.job, TimeoutError()]
        with self.assertRaises(TimeoutError):
            out.run("Booking", self.env)
        ack = self.post.call_args.args[2]
        key = ack["reference"].removeprefix("smtp-")
        self.post.side_effect = self.reply
        evidence = dict(id=key, state="delivered", reference=ack["reference"])
        self.assertEqual(out.run("reconcile", self.env, evidence), "bookingSent")
        self.assertEqual(self.post.call_args.args[2], ack)
        self.assertEqual(self.post.call_count, 3)
        self.client.send_message.assert_called_once()

    def test_mismatched_mobile_confirmation_is_unresolved(self):
        self.job.update(channel="SMS", recipient="+12025550102")
        self.post.side_effect = [self.job, dict(id=str(uuid4()), state="delivered", reference="bad-id")]
        with self.assertRaises(out.DispatchError):
            out.run("SMS", self.env)
        self.assertEqual(self.post.call_count, 2)

    def test_queued_sms_needs_evidence_and_never_resends(self):
        self.job.update(channel="SMS", recipient="+12025550102")
        self.status = "queued"
        with self.assertRaises(out.DispatchError):
            out.run("SMS", self.env)
        self.assertEqual(self.post.call_count, 2)
        evidence = dict(id=self.key, state="delivered", reference="confirmed-7")
        self.assertEqual(out.run("reconcile", self.env, evidence), "delivered")
        evidence["state"] = "failed"
        with self.assertRaises(out.DispatchError):
            out.run("reconcile", self.env, evidence)
        self.assertEqual(self.post.call_count, 3)

    def test_invalid_config_fails_before_take(self):
        for name, value in (("VET_OUTBOUND_ENABLED", "no"), ("VET_SMS_URL", "http://bad.example"),
                            ("VET_SMS_KEY", self.env["VET_DISPATCH_KEY"]),
                            ("VET_SMS_URL", "https://private.example/sms")):
            with self.subTest(name=name), self.assertRaises(out.DispatchError):
                out.run("SMS", {**self.env, name: value})
        self.post.assert_not_called()

    def test_empty_queue(self):
        self.job = {"state": "empty"}
        self.assertEqual(out.run("Booking", self.env), "empty")
        self.smtp.assert_not_called()

    def test_cli_redacts_errors(self):
        self.post.side_effect = TimeoutError("secret provider response")
        with patch.object(sys, "argv", ["outbound", "SMS"]), patch.dict(os.environ, self.env), \
                redirect_stderr(io.StringIO()) as log:
            self.assertEqual(out.main(), 1)
        self.assertNotIn("secret", log.getvalue())
