#!/usr/bin/env bash
set -euo pipefail
mkdir -p backups
stamp=$(date -u +%Y%m%dT%H%M%SZ)
out="backups/university_cms_${stamp}.dump"
docker compose exec -T postgres pg_dump -U postgres -d university_cms -Fc -f "/backups/$(basename "$out")"
ls -l "$out"
