#!/usr/bin/env bash
set -euo pipefail
if [[ $# -ne 1 ]]; then
  echo "Usage: $0 <backup.dump>" >&2
  exit 2
fi
backup=$1
base=$(basename "$backup")
cp "$backup" "backups/$base"
docker compose exec -T postgres dropdb --if-exists -U postgres university_cms_restore
docker compose exec -T postgres createdb -U postgres university_cms_restore
docker compose exec -T postgres pg_restore -U postgres -d university_cms_restore --clean --if-exists "/backups/$base"
