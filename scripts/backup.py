#!/usr/bin/env python3
"""Create a private custom-format backup of the local Compose database."""
from datetime import datetime, timezone
import hashlib
from pathlib import Path
import subprocess
import sys

root = Path(__file__).resolve().parents[1]
directory = root / 'backups'
directory.mkdir(mode=0o700, exist_ok=True)
destination = directory / ('veterinary_' + datetime.now(timezone.utc).strftime('%Y%m%dT%H%M%SZ') + '.dump')
command = ['docker', 'compose', 'exec', '-T', 'database', 'sh', '-c',
           'exec pg_dump --exclude-table-data=public.room_invites --format=custom --username="$POSTGRES_USER" "$POSTGRES_DB"']
try:
    with destination.open('xb') as output:
        destination.chmod(0o600)
        result = subprocess.run(command, cwd=root, stdout=output, stderr=subprocess.PIPE, text=False)
    if result.returncode:
        destination.unlink(missing_ok=True)
        sys.exit('Backup failed. Confirm the local Compose database is running and inspect its logs.')
except (OSError, FileNotFoundError):
    destination.unlink(missing_ok=True)
    sys.exit('Could not run the backup. Docker Compose and a writable backup folder are required.')
digest = hashlib.sha256(destination.read_bytes()).hexdigest()
checksum = destination.with_suffix('.dump.sha256')
checksum.write_text(digest + '  ' + destination.name + '\n')
checksum.chmod(0o600)
print('Backup created:', destination)
print('Checksum:', checksum)
