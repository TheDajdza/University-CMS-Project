#!/usr/bin/env bash
# Weekly full backup of the whole PostgreSQL cluster.
#
#   bash scripts/backup/weekly_backup.sh   ->  backups/weekly/week_<date>.tar.gz
#
# Same full backup as the yearly one, but only the newest 4 are kept. Each backup
# writes a sidecar file with its first WAL segment, which the daily differential
# (daily_backup.sh) uses as its reference point.
set -euo pipefail
cd "$(dirname "$0")/../.."

[[ -s secrets/postgres_password ]] || { echo "Missing secrets/postgres_password" >&2; exit 1; }

mkdir -p backups/weekly
name="week_$(date +%Y%m%d)"

docker compose exec -T -e PGPASSWORD="$(cat secrets/postgres_password)" postgres \
  pg_basebackup -U postgres -D - -Ft -z -X fetch -c fast > "backups/weekly/$name.tar.gz"

docker compose exec -T -e PGPASSWORD="$(cat secrets/postgres_password)" postgres \
  psql -U postgres -X -At -d postgres -c "SELECT pg_walfile_name(pg_current_wal_lsn())" \
  > "backups/weekly/$name.startwal"

echo "Weekly full backup: backups/weekly/$name.tar.gz"

# Keep only the newest 4 weekly backups.
ls -1t backups/weekly/week_*.tar.gz | tail -n +5 | while read -r old; do
  rm -f "$old" "${old%.tar.gz}.startwal"
  echo "Removed old weekly backup: $old"
done
