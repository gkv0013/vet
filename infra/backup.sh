#!/bin/sh
# Run under the opt-in backup profile or once in the isolated recovery drill.
set -eu
umask 077
directory=${BACKUP_DIR:-/backups}
cd "$directory"
interval=${BACKUP_INTERVAL_SECONDS:-86400}
case "$interval" in ''|*[!0-9]*) exit 2;; esac
[ "$interval" -ge 300 ] || exit 2
while :; do
    name="veterinary_$(date -u +%Y%m%dT%H%M%SZ).dump"
    tmp=$(mktemp "./$name.partial.XXXXXX")
    trap 'rm -f "$tmp"' EXIT
    pg_dump --exclude-table-data=public.room_invites --format=custom --no-password --file="$tmp" --lock-wait-timeout=10s "$PGDATABASE"
    pg_restore --list "$tmp" >/dev/null
    # Fail on conflicting names without overwriting an existing archive.
    [ ! -e "$name" ]
    mv "$tmp" "$name"
    sha256sum "$name" > "$name.sha256"
    sha256sum --check "$name.sha256"
    touch .verified
    echo "Backup verified at $(date -u +%FT%TZ)"
    [ "${1:-}" = "--once" ] && exit 0
    sleep "$interval"
done
