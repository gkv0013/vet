#!/usr/bin/env python3
"""Generate local demo secrets without overwriting existing configuration."""
from pathlib import Path
import argparse
import secrets
import sys

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument('--quiet', action='store_true', help='Do not display generated demo credentials (for CI).')
parser.add_argument('--add-keys', action='store_true', help='Append only missing MFA and sandbox keys on an existing demo.')
args = parser.parse_args()
root = Path(__file__).resolve().parents[1]
target = root / '.env'
if target.exists() and args.add_keys:
    current = target.read_text(encoding="utf-8-sig")
    configured = {line.partition("=")[0].strip().removeprefix("export ").strip() for line in current.splitlines()}
    missing = [k for k in ("VET_MFA_KEY", "VET_BRIDGE_KEY") if k not in configured]
    if missing:
        with target.open("a", encoding="utf-8") as output:
            output.write("\n" + "".join(f"{key}={secrets.token_hex(32)}\n" for key in missing))
    print(f"Added {len(missing)} missing keys. Existing values were preserved.")
    sys.exit(0)
if target.exists():
    print('.env already exists; it was not changed.')
    print('Use the existing DEMO_PASSWORD to sign in, or intentionally remove .env before regenerating an unused installation.')
    sys.exit(0)

demo_password = secrets.token_urlsafe(18)
values = {
    'POSTGRES_DB': 'veterinary',
    'POSTGRES_USER': 'vet_migrator',
    'POSTGRES_PASSWORD': secrets.token_urlsafe(28),
    'VET_DB_PASSWORD': secrets.token_urlsafe(28),
    'DEMO_PASSWORD': demo_password,
    'VET_MFA_KEY': secrets.token_hex(32),
    'VET_BRIDGE_KEY': secrets.token_hex(32),
    'DEMO_MODE': 'true',
    'COOKIE_SECURE': 'false',
    'WEB_PORT': '8080',
    'RUST_LOG': 'info',
}
target.write_text('\n'.join(f'{key}={value}' for key, value in values.items()) + '\n')
try:
    target.chmod(0o600)
except OSError:
    pass
print('Local demo configuration created. Keep .env private.')
if args.quiet:
    sys.exit(0)
print('Tenant: demo')
print('Doctor: doctor@demo.vet')
print('Nurse: nurse@demo.vet')
print('Administrator: admin@demo.vet')
print('Demo password:', demo_password)
print('Run: docker compose up --build')
print('Open: http://localhost:8080')

