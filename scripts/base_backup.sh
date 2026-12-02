#!/usr/bin/env bash
# Weekly physical base backup for point-in-time recovery (PITR).
#
#   bash scripts/base_backup.sh       -> backups/base/base_<UTC>.tar.gz.gpg
#
# pg_basebackup streams a tar of the whole cluster (with the WAL needed to make it
# consistent) into GnuPG. Combined with the encrypted WAL archive in backups/wal/<system id>/
# (written continuously by docker/archive_wal.sh), the cluster can be recovered to any
# moment after the backup. The newest BASE_BACKUP_KEEP (default 4) base backups are
# kept; WAL segments older than the oldest kept base backup are removed.
source "$(dirname "$0")/lib.sh"
require_secrets

KEEP=${BASE_BACKUP_KEEP:-4}
dir=backups/base
mkdir -p "$dir"
name="base_$(stamp)"
out="$dir/$name.tar.gz.gpg"

# WAL segments before this one are not needed by this backup (used for pruning).
start_wal=$(psql_su -d postgres -Atc "SELECT pg_walfile_name(pg_current_wal_lsn())" | tr -d '\r')
wal_archive=$(wal_dir)

su_exec pg_basebackup -U postgres -D - -Ft -z -X fetch -c fast | gpg_encrypt "$out.tmp"
mv "$out.tmp" "$out"
# Sidecar: "<WAL archive folder> <first WAL segment>" of the cluster this backup belongs to.
printf '%s %s\n' "$wal_archive" "$start_wal" > "$dir/$name.startwal"
(cd "$dir" && sha256sum "$name.tar.gz.gpg" > "$name.tar.gz.gpg.sha256")
echo "Encrypted base backup: $out ($(wc -c < "$out") bytes), first WAL $start_wal"

# Retention: keep the newest $KEEP base backups.
mapfile -t all < <(ls -1 "$dir"/base_*.tar.gz.gpg 2>/dev/null | sort)
if (( ${#all[@]} > KEEP )); then
  for old in "${all[@]:0:${#all[@]}-KEEP}"; do
    rm -f "$old" "$old.sha256" "${old%.tar.gz.gpg}.startwal"
    echo "Expired: $old"
  done
fi

# Prune this cluster's archived WAL that predates its oldest base backup still kept.
oldest_wal=$(cat "$dir"/base_*.startwal 2>/dev/null | tr -d '\r' | awk -v d="$wal_archive" '$1 == d {print $2}' | sort | head -n1)
if [[ -n $oldest_wal ]]; then
  su_exec pg_archivecleanup -x .gpg "/$wal_archive" "$oldest_wal"
  echo "WAL archive $wal_archive pruned before $oldest_wal"
fi
