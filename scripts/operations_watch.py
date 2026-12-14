"""Supervise the opt-in Compose backup and Prometheus profiles from the host."""
import argparse
import json
import os
import re
import subprocess
import sys
import time
from datetime import datetime, timezone
from pathlib import Path
from urllib import parse, request

from archive import verify

ROOT = Path(__file__).resolve().parents[1]
KNOWN = {"VeterinaryApiUnavailable", "VeterinaryServerErrors", "VeterinaryPoolBusy",
         "VeterinaryDeadlocks", "VeterinarySlowRequests"}


class NoRedirect(request.HTTPRedirectHandler):
    def redirect_request(self, *args):
        return None


def active_alerts(payload):
    if payload.get("status") != "success":
        raise ValueError("Prometheus unavailable")
    return {item["labels"]["alertname"] for item in payload["data"]["alerts"]
            if item.get("state") == "firing" and item["labels"]["alertname"] in KNOWN}


def archive_latest(directory, max_age, now, run=subprocess.run):
    candidates = [p for p in directory.glob("veterinary_*.dump")
                  if re.fullmatch(r"veterinary_\d{8}T\d{6}Z\.dump", p.name)
                  and p.is_file() and not p.is_symlink()]
    if not candidates:
        return "BackupMissing"
    dump = max(candidates)
    if not 0 <= now - dump.stat().st_mtime <= max_age:
        return "BackupStale"
    checksum = dump.with_suffix(".dump.sha256")
    if checksum.is_symlink() or not checksum.is_file():
        return "BackupIncomplete"
    receipt = directory / ".archived"
    stamp = f"{dump.name}:{dump.stat().st_size}:{dump.stat().st_mtime_ns}:{checksum.stat().st_mtime_ns}"
    if receipt.exists() and receipt.read_text() == stamp:
        return None
    verify(dump)
    if not os.getenv("RESTIC_REPOSITORY") or not os.getenv("RESTIC_PASSWORD_FILE"):
        return "ArchiveUnconfigured"
    run([sys.executable, str(ROOT / "scripts" / "archive.py"), str(dump)],
        check=True, timeout=3600, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    temp = directory / ".archived.tmp"
    temp.write_text(stamp)
    temp.replace(receipt)
    return None


def notify(endpoint, previous, active, send):
    if previous is not None and active == previous:
        return
    event = {"at": datetime.now(timezone.utc).isoformat(),
             "firing": sorted(active), "resolved": sorted((previous or set()) - active)}
    print(json.dumps(event), flush=True)
    if endpoint and (active or previous):
        url = parse.urlsplit(endpoint)
        if url.scheme != "https" or not url.hostname or url.username or url.password:
            raise ValueError("Expected an HTTPS webhook")
        req = request.Request(endpoint, data=json.dumps(event).encode(),
                              headers={"Content-Type": "application/json"}, method="POST")
        with send(req, timeout=8) as response:
            if not 200 <= response.status < 300:
                raise OSError("Delivery failed")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--once", action="store_true")
    parser.add_argument("--interval", type=int, default=60)
    parser.add_argument("--max-age", type=int, default=87300)
    args = parser.parse_args()
    if args.interval < 15 or args.max_age < 300:
        parser.error("Choose an interval of at least 15 seconds and backup age of at least 300 seconds")
    previous = None
    endpoint = os.environ.get("VET_ALERT_WEBHOOK")
    send = request.build_opener(NoRedirect).open
    while True:
        active = set()
        try:
            with send("http://127.0.0.1:9090/api/v1/alerts", timeout=5) as response:
                active.update(active_alerts(json.load(response)))
        except (OSError, ValueError, KeyError, TypeError):
            active.add("MonitorUnavailable")
        try:
            issue = archive_latest(ROOT / "backups", args.max_age, time.time())
            if issue:
                active.add(issue)
        except (OSError, IndexError, ValueError, RuntimeError, subprocess.SubprocessError):
            active.add("ArchiveVerificationFailed")
        try:
            notify(endpoint, previous, active, send)
            previous = active
        except (ValueError, OSError):
            print('{"error":"DeliveryFailed"}', file=sys.stderr, flush=True)
            if args.once:
                return 2
        if args.once:
            return int(bool(active))
        time.sleep(args.interval)


if __name__ == "__main__":
    sys.exit(main())
