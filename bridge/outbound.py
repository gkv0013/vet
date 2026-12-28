"""Opt-in, one-shot dispatch adapter. Never automatically resend a leased payload."""
import argparse
from contextlib import closing
from datetime import datetime, timezone
from email.message import EmailMessage
import json
import os
from pathlib import Path
import re
import smtplib
import sqlite3
import ssl
import sys
from urllib.parse import urlsplit
from urllib.request import HTTPRedirectHandler, ProxyHandler, Request, build_opener
from uuid import UUID, uuid4

CHANNELS = ("Booking", "Email", "SMS", "WhatsApp")
TIMEOUT = 15


class DispatchError(Exception):
    """No provider text or payload data may be written to logs."""


def require(ok):
    if not ok:
        raise DispatchError()


def endpoint(url, origin=False):
    parsed = urlsplit(url)
    require(parsed.scheme == "https" and parsed.hostname and parsed.username is None
            and not parsed.query and not parsed.fragment and (not origin or parsed.path in ("", "/"))
            and not re.search(r'[\x00-\x20\\?#]', url) and (parsed.port is None or parsed.port > 0))
    return url.rstrip("/") if origin else url


def bearer(value):
    require(len(value) >= 32 and re.fullmatch(r'[!-~]+', value))
    return value


class NoRedirect(HTTPRedirectHandler):
    def redirect_request(self, req, fp, code, msg, headers, newurl):
        return None


def post(url, secret, body, key=None):
    headers = {"Authorization": "Bearer " + secret, "Content-Type": "application/json",
               "Accept": "application/json"}
    if key:
        headers["Idempotency-Key"] = key
    request = Request(url, json.dumps(body).encode(), headers)
    with build_opener(ProxyHandler({}), NoRedirect()).open(request, timeout=TIMEOUT) as response:
        require(response.status == 200 and response.headers.get_content_type() == "application/json")
        raw = response.read(65537)
        require(len(raw) <= 65536)
        result = json.loads(raw)
        require(isinstance(result, dict))
        return result


def address(value):
    require(isinstance(value, str) and len(value) <= 254 and '..' not in value and
            re.fullmatch(r"[A-Za-z0-9_+%'-]+(?:\.[A-Za-z0-9_+%'-]+)*@[A-Za-z0-9-]+(?:\.[A-Za-z0-9-]+)+", value))
    return value


def config(channel, env):
    require(env.get("VET_OUTBOUND_ENABLED") == "yes")
    origin = endpoint(env["VET_DISPATCH_ORIGIN"], True)
    token = bearer(env["VET_DISPATCH_KEY"])
    tenant = str(UUID(env["VET_DISPATCH_TENANT"]))
    branch = str(UUID(env["VET_DISPATCH_BRANCH"]))
    root = Path(env.get("VET_OUTBOUND_DIR", Path(__file__).resolve().parents[1]))
    require(root.is_absolute() and root.is_dir())
    folder = root / ".local" / "dispatch"
    for directory in (folder.parent, folder):
        directory.mkdir(mode=0o700, exist_ok=True)
        require(directory.is_dir() and not directory.is_symlink())
    if os.name == "posix":
        require(folder.stat().st_uid == os.getuid() and not folder.stat().st_mode & 0o077)
    if channel in ("Booking", "Email"):
        if channel == "Booking":
            endpoint(env["VET_PUBLIC_ORIGIN"], True)
        address(env["VET_SMTP_FROM"])
        require(re.fullmatch(r"[A-Za-z0-9.-]+", env["VET_SMTP_HOST"]) and env["VET_SMTP_USERNAME"]
                and env["VET_SMTP_PASSWORD"] and 1 <= int(env.get("VET_SMTP_PORT", "587")) <= 65535)
    elif channel in ("SMS", "WhatsApp"):
        prefix = "VET_" + channel.upper()
        url = endpoint(env[prefix + "_URL"])
        require(urlsplit(url).hostname != urlsplit(origin).hostname and bearer(env[prefix + "_KEY"]) != token)
    else:
        require(channel == "reconcile")
    return origin + "/api/internal/dispatch", token, tenant, folder / f"dispatch-{tenant}-{branch}.sqlite3"


def email(job, booking, env, key, tenant):
    sender = address(env["VET_SMTP_FROM"])
    dest = address(job["recipient"])
    message = EmailMessage()
    message["From"] = sender
    message["To"] = dest
    message["Message-ID"] = f"<{key}@{sender.split('@')[1]}>"
    if booking:
        expires = datetime.fromisoformat(job["expires"].replace("Z", "+00:00"))
        require(re.fullmatch(re.escape(tenant) + r"\.[0-9a-f]{64}", job["code"]))
        if expires <= datetime.now(timezone.utc):
            return "failed", "expired-" + key
        url = endpoint(env["VET_PUBLIC_ORIGIN"], True) + "/today#clinic=" + job["code"]
        message["Subject"] = "Verify your appointment request"
        message.set_content(f"To review and confirm your request, open this private link before {expires.isoformat()}.\n"
                            f"{url}\n\nIf you did not request this booking, ignore this email. Do not forward the link.")
    else:
        require(isinstance(job["subject"], str) and isinstance(job["body"], str) and job["body"].strip())
        message["Subject"] = job["subject"]
        message.set_content(job["body"])

    # Refuse cleartext authentication, certificate failures and STARTTLS downgrade.
    host = env["VET_SMTP_HOST"]
    with smtplib.SMTP(host, int(env.get("VET_SMTP_PORT", "587")), timeout=TIMEOUT) as client:
        client.ehlo()
        client.starttls(context=ssl.create_default_context())
        client.ehlo()
        client.login(env["VET_SMTP_USERNAME"], env["VET_SMTP_PASSWORD"])
        try:
            require(client.send_message(message, from_addr=sender, to_addrs=[dest]) == {})
        except smtplib.SMTPRecipientsRefused as exc:
            if exc.recipients.get(dest, (0,))[0] >= 500:
                return "failed", "rejected-" + key
            raise
        except smtplib.SMTPDataError as exc:
            if exc.smtp_code >= 500:
                return "failed", "rejected-" + key
            raise
    return "delivered", "smtp-" + key


def mobile(job, channel, env, key):
    prefix = "VET_" + channel.upper()
    require(re.fullmatch(r"\+[1-9][0-9]{7,14}", job["recipient"])
            and isinstance(job["body"], str) and job["body"].strip())
    body = dict(id=key, channel=channel, recipient=job["recipient"], body=job["body"])
    result = post(env[prefix + "_URL"], env[prefix + "_KEY"], body, key)
    require(result.get("id") == key)
    return result["state"], result["reference"]


def acknowledge(db, endpoint_url, token, key, outcome, reference):
    require(outcome in ("delivered", "failed") and re.fullmatch(r"[A-Za-z0-9_./:-]{2,120}", reference))
    with db:
        db.execute("UPDATE journal SET outcome=?, reference=? WHERE key=? AND outcome IS NULL",
                   (outcome, reference, key))
        row = db.execute("SELECT id,lease,channel,outcome,reference FROM journal WHERE key=?", (key,)).fetchone()
        require(row and row[3:] == (outcome, reference))
    # Persist the definitive result before calling the private API. A lost
    # acknowledgement can only repeat the same result, never the original send.
    action = outcome
    if row[2] == "Booking":
        action = "bookingSent" if outcome == "delivered" else "bookingFailed"
    reply = post(endpoint_url, token, dict(action=action, id=row[0], lease=row[1], reference=reference))
    require(reply == {"state": action, "reference": reference})
    with db:
        db.execute("UPDATE journal SET acknowledged=1 WHERE key=?", (key,))
    return action


def run(channel, env, evidence=None):
    url, token, tenant, file = config(channel, env)
    require(not file.is_symlink())
    file.touch(mode=0o600, exist_ok=True)
    if os.name == "posix":
        require(file.stat().st_uid == os.getuid() and not file.stat().st_mode & 0o077)
    with closing(sqlite3.connect(file, timeout=5)) as db:
        db.execute("""CREATE TABLE IF NOT EXISTS journal (
          key TEXT PRIMARY KEY, id TEXT NOT NULL, lease TEXT UNIQUE NOT NULL, channel TEXT NOT NULL,
          outcome TEXT, reference TEXT, acknowledged INTEGER NOT NULL DEFAULT 0, created TEXT DEFAULT CURRENT_TIMESTAMP)""")
        if channel == "reconcile":
            return acknowledge(db, url, token, str(UUID(evidence["id"])), evidence["state"], evidence["reference"])
        booking = channel == "Booking"
        job = post(url, token, {"action": "takeBooking"} if booking else {"action": "take", "channel": channel})
        if job.get("state") == "empty":
            return "empty"
        require(job.get("state") == "taken")
        key = str(uuid4())
        with db:
            db.execute("INSERT INTO journal(key,id,lease,channel) VALUES(?,?,?,?)",
                       (key, str(UUID(job["id"])), str(UUID(job["lease"])), channel))
        require(booking or job["channel"] == channel)
        if channel in ("Email", "Booking"):
            state, ref = email(job, booking, env, key, tenant)
        else:
            state, ref = mobile(job, channel, env, key)
        return acknowledge(db, url, token, key, state, ref)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("channel", choices=CHANNELS + ("reconcile",))
    channel = parser.parse_args().channel
    try:
        evidence = json.loads(sys.stdin.read(2048)) if channel == "reconcile" else None
        print(run(channel, os.environ, evidence))
        return 0
    except Exception:
        # SMTP and HTTP exceptions may contain credentials, addresses or message bodies.
        print("Dispatch incomplete. Check configuration and private journal before reconciliation.", file=sys.stderr)
        return 1


if __name__ == "__main__":
    sys.exit(main())
