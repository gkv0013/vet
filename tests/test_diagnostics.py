"""Use mocked transports only, including for metadata queries."""
from contextlib import redirect_stderr, redirect_stdout
from email.message import Message
import io
import json
import os
import sys
import unittest
from unittest.mock import patch
from urllib.parse import parse_qs, urlsplit
from uuid import uuid4

from bridge import diagnostics as diag
from bridge.outbound import DispatchError, NoRedirect


class DiagnosticsTests(unittest.TestCase):
    def setUp(self):
        self.env = dict(VET_DIAGNOSTICS_ENABLED="yes", VET_DIAGNOSTICS_ORIGIN="https://api.example",
                        VET_DIAGNOSTICS_KEY="d"*32, VET_QIDO_URL="https://archive.example/dicom/studies",
                        VET_QIDO_KEY="q"*32)
        self.row = dict(id=str(uuid4()), patient=str(uuid4()), accession="A & B", version=3)
        self.study = {"00100020": {"vr": "LO", "Value": [self.row["patient"]]},
                      "00080050": {"vr": "SH", "Value": [self.row["accession"]]},
                      "0020000D": {"vr": "UI", "Value": ["1.2.840.2222.9"]}}
        self.request = dict(id=str(uuid4()), version=1, resource=dict(
            resourceType="ServiceRequest", id=str(uuid4()), status="active", intent="order",
            code={"text": "Fictional"}, subject={"reference": "Patient/"+self.row["patient"]},
            authoredOn="2026-01-01T12:00:00Z"))
        self.request["resource"]["identifier"] = [
            {"system": "urn:ietf:rfc:3986", "value": "urn:uuid:"+self.request["id"]}]
        self.report = dict(id=self.request["id"], version=1, priority="Urgent", resource=dict(
            resourceType="DiagnosticReport", id="lab.1", status="final", conclusion="Fictional",
            subject=self.request["resource"]["subject"],
            basedOn=[{"reference": "ServiceRequest/"+self.request["resource"]["id"]}]))
        api = patch.object(diag, "post", side_effect=self.reply)
        archive = patch.object(diag, "build_opener")
        self.addCleanup(api.stop)
        self.addCleanup(archive.stop)
        self.post = api.start()
        self.opener = archive.start()
        self.get = self.opener.return_value.open
        self.response = self.get.return_value.__enter__.return_value
        self.response.status = 200
        self.response.headers = Message()
        self.response.headers["Content-Type"] = "application/dicom+json"
        self.response.read.return_value = json.dumps([self.study]).encode()

    def reply(self, url, key, data):
        self.assertEqual(url, "https://api.example/api/internal/diagnostics")
        self.assertEqual(key, self.env["VET_DIAGNOSTICS_KEY"])
        if data["action"] == "studies":
            return {"items": [self.row]}
        if data["action"] == "orders":
            return {"items": [self.request]}
        return {"state": "review", "id": str(uuid4())}

    def invoke(self, *args, stdin="", expected=0):
        with patch.dict(os.environ, self.env, clear=True), patch.object(sys, "argv", ["diagnostics", *args]), \
                patch.object(sys, "stdin", io.StringIO(stdin)), redirect_stderr(io.StringIO()) as err, \
                redirect_stdout(io.StringIO()) as out:
            self.assertEqual(diag.main(), expected)
        for value in (self.env["VET_QIDO_KEY"], self.row["patient"], self.row["accession"], "Fictional"):
            self.assertNotIn(value, err.getvalue())
        return out.getvalue()

    def test_counts_only_by_default(self):
        self.assertEqual(self.invoke("orders"), "orders=1\n")
        self.assertEqual(self.invoke("studies"), "studies=1\n")
        self.get.assert_not_called()
        self.assertEqual(self.post.call_count, 2)

    def test_explicit_order_export(self):
        self.assertEqual(json.loads(self.invoke("orders", "--export")), self.request)
        self.get.assert_not_called()

    def test_cursor_and_order_check(self):
        rows = [dict(id=k, version=1) for k in sorted(str(uuid4()) for _ in range(40))]
        self.post.side_effect = [{"items": rows}, {"items": []}]
        self.assertEqual(self.invoke("orders"), "orders=40\n")
        self.assertEqual(self.post.call_args.args[2], {"action": "orders", "id": rows[-1]["id"]})
        self.post.side_effect = [{"items": rows}, {"items": rows[:1]}]
        self.assertEqual(self.invoke("orders", expected=1), "")

    def test_report_queued_for_review(self):
        self.assertEqual(self.invoke("report", stdin=json.dumps(self.report)), "review\n")
        self.assertEqual(self.post.call_args.args[2], dict(action="report", **self.report))
        self.get.assert_not_called()

    def test_utf8_report_preserves_conclusion_across_windows_console_encodings(self):
        self.report["resource"]["conclusion"] = "نتيجة تجريبية"
        raw = json.dumps(self.report, ensure_ascii=False).encode("utf-8")
        with io.TextIOWrapper(io.BytesIO(raw), encoding="cp1252") as stream:
            self.assertEqual(diag.report(stream)["resource"]["conclusion"], "نتيجة تجريبية")

    def test_invalid_report_never_posts(self):
        for invalid in (dict(self.report, actor=str(uuid4())), dict(self.report, priority="Unknown"),
                        dict(self.report, resource=dict(self.report["resource"], status="draft")),
                        dict(self.report, resource=dict(self.report["resource"], basedOn=[])),
                        dict(self.report, resource=dict(self.report["resource"], presentedForm=["binary"]))):
            self.assertEqual(self.invoke("report", stdin=json.dumps(invalid), expected=1), "")
        self.post.assert_not_called()

    def test_exact_tags_qido_and_restricted_submission(self):
        self.assertEqual(self.invoke("studies", "--sync"), "studies=1\nreview=1\n")
        req = self.get.call_args.args[0]
        self.assertIsInstance(self.opener.call_args.args[1], NoRedirect)
        self.assertEqual(req.get_method(), "GET")
        self.assertEqual(req.get_header("Authorization"), "Bearer "+self.env["VET_QIDO_KEY"])
        self.assertEqual(req.get_header("Accept"), "application/dicom+json")
        self.assertEqual(req.full_url.split("?")[0], self.env["VET_QIDO_URL"])
        self.assertEqual(parse_qs(urlsplit(req.full_url).query),
                         {"00100020": [self.row["patient"]], "00080050": [self.row["accession"]],
                          "includefield": ["0020000D"], "limit": ["2"]})
        self.assertEqual(self.post.call_args.args[2], dict(action="study", uid="1.2.840.2222.9", **self.row))

    def test_missing_match_does_not_submit(self):
        self.response.read.return_value = b"[]"
        self.assertEqual(self.invoke("studies", "--sync"), "studies=1\nreview=0\n")
        self.response.status = 204
        self.assertEqual(self.invoke("studies", "--sync"), "studies=1\nreview=0\n")
        self.assertEqual(self.post.call_count, 2)

    def test_ambiguity_mismatch_and_malformed_uid_stop(self):
        for raw in ([self.study, self.study],
                    [{**self.study, "00080050": {"vr": "SH", "Value": ["wrong"]}}],
                    [{**self.study, "00100020": {"vr": "LO", "Value": [str(uuid4())]}}],
                    [{**self.study, "0020000D": {"vr": "UI", "Value": ["1.2", "1.3"]}}],
                    [{**self.study, "0020000D": {"vr": "UI", "Value": ["1.40.08"]}}]):
            self.response.read.return_value = json.dumps(raw).encode()
            self.assertEqual(self.invoke("studies", "--sync", expected=1), "")
        self.assertTrue(all(call.args[2] == {"action": "studies"} for call in self.post.call_args_list))

    def test_reject_binary_or_incomplete_response(self):
        self.response.headers.replace_header("Content-Type", "application/dicom")
        self.invoke("studies", "--sync", expected=1)
        self.response.headers.replace_header("Content-Type", "application/dicom+json")
        self.response.headers["Warning"] = "truncated"
        self.invoke("studies", "--sync", expected=1)
        self.response.read.assert_not_called()

    def test_query_errors_redacted(self):
        self.get.side_effect = TimeoutError(self.row["patient"]+" "+self.row["accession"])
        self.assertEqual(self.invoke("studies", "--sync", expected=1), "")
        self.post.assert_called_once()

    def test_wildcard_rejected_before_query(self):
        for accession in ("?", "A*", "a\\b"):
            with self.assertRaises(DispatchError):
                diag.qido(self.env["VET_QIDO_URL"], "q"*32, dict(self.row, accession=accession))
        self.get.assert_not_called()

    def test_untrusted_archive_or_shared_key_stops(self):
        for url in ("http://archive.example/studies", "https://agent@archive.example/studies",
                    "https://api.example/studies", "https://archive.example/studies?name=extra"):
            self.env["VET_QIDO_URL"] = url
            self.invoke("studies", "--sync", expected=1)
        self.env.update(VET_QIDO_KEY=self.env["VET_DIAGNOSTICS_KEY"], VET_QIDO_URL="https://archive.example/studies")
        self.invoke("studies", "--sync", expected=1)
        self.env["VET_DIAGNOSTICS_ENABLED"] = "no"
        self.invoke("orders", expected=1)
        self.post.assert_not_called()
        self.get.assert_not_called()
