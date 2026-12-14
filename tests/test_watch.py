import hashlib
import os
import sys
import tempfile
import unittest
from pathlib import Path
from unittest.mock import Mock, patch

sys.path.insert(0,str(Path(__file__).resolve().parents[1] / "scripts"))
from operations_watch import active_alerts, archive_latest, notify


class WatchTest(unittest.TestCase):
    @patch.dict(os.environ, RESTIC_REPOSITORY="test", RESTIC_PASSWORD_FILE="fixture")
    def test_verify_before_archiving(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            run = Mock()
            self.assertEqual(archive_latest(root, 10, 0, run), "BackupMissing")
            dump = root / "veterinary_20261214T080000Z.dump"
            dump.write_bytes(b"test")
            now = dump.stat().st_mtime
            self.assertEqual(archive_latest(root, 10, now+11, run), "BackupStale")
            self.assertEqual(archive_latest(root, 10, now, run), "BackupIncomplete")
            dump.with_suffix(".dump.sha256").write_text(hashlib.sha256(b"test").hexdigest())
            self.assertIsNone(archive_latest(root, 10, now, run))
            self.assertIsNone(archive_latest(root, 10, now, run))
            self.assertEqual(run.call_count, 1)
            dump.write_bytes(b"changed")
            with self.assertRaises(RuntimeError):
                archive_latest(root, 10, dump.stat().st_mtime, run)

    def test_redaction_and_status(self):
        labels = {"alertname":"VeterinaryPoolBusy","secret":"fictional"}
        data = {"status":"success","data":{"alerts":[{"labels":labels,"state":"firing"},
            {"labels":{"alertname":"unrecognised"},"state":"firing"}]}}
        active = active_alerts(data)
        self.assertEqual(active, {"VeterinaryPoolBusy"})
        send = Mock()
        notify("https://test.invalid",active,active,send)
        send.assert_not_called()
        with self.assertRaises(ValueError):
            notify("http://invalid",set(),active,send)
        send.assert_not_called()
        with patch("builtins.print") as printed:
            notify(None, active, set(),send)
            self.assertNotIn("fictional",str(printed.call_args))
            self.assertIn("VeterinaryPoolBusy",str(printed.call_args))
            self.assertIn("resolved",str(printed.call_args))
