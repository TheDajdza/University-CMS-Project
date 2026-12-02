#!/usr/bin/env bash
# Not actually part of the project, just something to play with
# Restores a logical backup into a database (default: university_cms_restore).
#
#   bash scripts/restore.sh <backup.dump.gpg> [target_database]
#
# Encrypted (.gpg) backups are checksum-verified, decrypted on the host and streamed
# into pg_restore; plaintext never touches the disk. The target database is dropped and
# recreated, and the database-level CONNECT privileges from sql/002_roles.sql are
# reapplied because pg_dump does not carry them.
# Legacy unencrypted .dump files are still accepted, with a warning.
source "$(dirname "$0")/lib.sh"

if [[ $# -lt 1 || $# -gt 2 ]]; then
  echo "Usage: $0 <backup.dump.gpg> [target_database]" >&2
  exit 2
fi
backup=$1
target=${2:-university_cms_restore}
[[ -f $backup ]] || { echo "No such file: $backup" >&2; exit 1; }
[[ $target =~ ^[a-z_][a-z0-9_]*$ ]] || { echo "Invalid database name: $target" >&2; exit 2; }

if [[ -f $backup.sha256 ]]; then
  (cd "$(dirname "$backup")" && sha256sum -c "$(basename "$backup").sha256")
fi

case $backup in
  *.gpg) reader=(gpg_decrypt "$backup") ;;
  *)     echo "WARNING: $backup is not encrypted" >&2; reader=(cat "$backup") ;;
esac

psql_su -d postgres -c "DROP DATABASE IF EXISTS \"$target\" WITH (FORCE)" \
                    -c "CREATE DATABASE \"$target\""
"${reader[@]}" | su_exec pg_restore -U postgres -d "$target" --exit-on-error
psql_su -d "$target" -c "REVOKE ALL ON DATABASE \"$target\" FROM PUBLIC" \
  -c "GRANT CONNECT ON DATABASE \"$target\" TO student_role, professor_role, admin_role, auditor_role"

echo "Restored $backup into $target"
psql_su -d "$target" -c "SELECT 'users' AS table_name, count(*) FROM users UNION ALL SELECT 'courses', count(*) FROM courses UNION ALL SELECT 'enrollments', count(*) FROM enrollments UNION ALL SELECT 'grades', count(*) FROM grades UNION ALL SELECT 'audit_log', count(*) FROM audit_log"
