#!/usr/bin/env bash
# Yearly full backup of the whole PostgreSQL cluster.
#
#   bash scripts/backup/yearly_backup.sh   ->  backups/yearly/year_<year>.tar.gz
#
# Produces a compressed tar of the entire cluster and never deletes it: this is the
# long-term archive. It also writes a sidecar file with the first WAL segment at
# backup time, which is where the WAL tracking (wal_backup.sh) starts from.
set -euo pipefail
cd "$(dirname "$0")/../.."

[[ -s secrets/postgres_password ]] || { echo "Missing secrets/postgres_password" >&2; exit 1; }

mkdir -p backups/yearly
name="year_$(date +%Y)"

docker compose exec -T -e PGPASSWORD="$(cat secrets/postgres_password)" postgres \
  pg_basebackup -U postgres -D - -Ft -z -X fetch -c fast > "backups/yearly/$name.tar.gz"

docker compose exec -T -e PGPASSWORD="$(cat secrets/postgres_password)" postgres \
  psql -U postgres -X -At -d postgres -c "SELECT pg_walfile_name(pg_current_wal_lsn())" \
  > "backups/yearly/$name.startwal"

echo "Yearly full backup: backups/yearly/$name.tar.gz"
