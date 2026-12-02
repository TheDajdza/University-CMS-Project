#!/usr/bin/env bash
# WAL tracking of every change made since the yearly full backup.
#
#   bash scripts/backup/wal_backup.sh
#
# The cluster already archives every completed WAL segment continuously
# (archive_command, archive_timeout=300). This script forces the current segment to
# be archived so everything up to now is on disk, then reports how many archived
# segments cover the period since the yearly backup. Those segments are never
# deleted, so the yearly archive stays recoverable up to the present.
set -euo pipefail
cd "$(dirname "$0")/../.."

[[ -s secrets/postgres_password ]] || { echo "Missing secrets/postgres_password" >&2; exit 1; }

PSQL() {
  docker compose exec -T -e PGPASSWORD="$(cat secrets/postgres_password)" postgres \
    psql -U postgres -X -At "$@"
}

start=$(head -n1 backups/yearly/*.startwal 2>/dev/null || true)
[[ -n "$start" ]] || { echo "No yearly backup found - run yearly_backup.sh first" >&2; exit 1; }

sysid=$(PSQL -d postgres -c "SELECT system_identifier FROM pg_control_system()")

# Archive everything produced up to this moment.
PSQL -d postgres -c "SELECT pg_switch_wal()" >/dev/null

# The archive is only readable inside the container, so list it there.
segs=$(docker compose exec -T -e WDIR="/backups/wal/$sysid" postgres \
  sh -c 'cd "$WDIR" && { ls *.gpg 2>/dev/null || true; }' | sed 's/\.gpg$//' | sort -u)
count=$(printf '%s\n' "$segs" | awk -v s="$start" '$1 >= s' | wc -l)

echo "WAL archive: backups/wal/$sysid"
echo "Yearly backup starts at WAL segment $start"
echo "$count archived segment(s) track the changes since the yearly backup"
