#!/usr/bin/env bash
# Daily differential backup: everything that changed since the newest full backup.
#
#   bash scripts/backup/daily_backup.sh   ->  backups/daily/diff_<date>.tar
#
# PostgreSQL 16 has no incremental base backups, so the differential is built from
# the WAL archive: it bundles every archived WAL segment newer than the first
# segment of the newest full backup (weekly or yearly). Each bundle is cumulative
# (since the last full, not the last differential) and only the newest 7 are kept.
# Restoring a day's state = unpack the newest full backup, then replay its WAL.
set -euo pipefail
cd "$(dirname "$0")/../.."

[[ -s secrets/postgres_password ]] || { echo "Missing secrets/postgres_password" >&2; exit 1; }

PSQL() {
  docker compose exec -T -e PGPASSWORD="$(cat secrets/postgres_password)" postgres \
    psql -U postgres -X -At "$@"
}

mkdir -p backups/daily

# Reference point: first WAL segment of the newest full backup still on disk.
ref=$(cat backups/weekly/*.startwal backups/yearly/*.startwal 2>/dev/null | sort | tail -n1)
[[ -n "$ref" ]] || { echo "No full backup found - run yearly_backup.sh or weekly_backup.sh first" >&2; exit 1; }

sysid=$(PSQL -d postgres -c "SELECT system_identifier FROM pg_control_system()")
wdir="/backups/wal/$sysid"

# The archive is only readable inside the container, so list and tar it there.
segs=$(docker compose exec -T -e WDIR="$wdir" postgres \
  sh -c 'cd "$WDIR" && { ls *.gpg 2>/dev/null || true; }' | sed 's/\.gpg$//' | sort -u)
bundle=$(printf '%s\n' "$segs" | awk -v r="$ref" '$1 >= r')

if [[ -z "$bundle" ]]; then
  echo "No changes archived since the last full backup - nothing to do"
  exit 0
fi

out="backups/daily/diff_$(date +%Y%m%d).tar"
printf '%s.gpg\n' $bundle | docker compose exec -T -e WDIR="$wdir" postgres \
  sh -c 'cd "$WDIR" && tar -cf - -T -' > "$out"
echo "Daily differential backup: $out ($(wc -w <<< "$bundle") WAL segment(s) since $ref)"

# Keep only the newest 7 daily bundles.
ls -1t backups/daily/diff_*.tar | tail -n +8 | while read -r old; do
  rm -f "$old"
  echo "Removed old differential backup: $old"
done
