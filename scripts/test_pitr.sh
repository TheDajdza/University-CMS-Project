#!/usr/bin/env bash
# Point-in-time recovery (PITR) test from the encrypted base backup and WAL archive.
#
#   bash scripts/test_pitr.sh
#
# Scenario: after the weekly base backup, prof1 legitimately changes a grade. Then
# prof1's account is compromised and every grade in DBS101 is set to 0. We recover a
# separate cluster to the named restore point taken just before the incident and check
# that it contains the legitimate change but not the tampering.
# Note: the incident remains in the live demo database afterwards; reinitialise it with
#   docker compose down -v && docker compose up -d
source "$(dirname "$0")/lib.sh"
require_secrets

IMAGE=university-cms-postgres:16
NAME=university_cms_pitr
VOLUME=university_cms_pitr_data
P1=(prof1 prof1_password)

cleanup() { docker rm -f "$NAME" >/dev/null 2>&1 || true; docker volume rm -f "$VOLUME" >/dev/null 2>&1 || true; }
trap cleanup EXIT
cleanup

grades_101() { sql_su "SELECT student_id, grade_value FROM grades WHERE course_id = 101 ORDER BY student_id;" "${1:-$DB_NAME}"; }

echo "# Point-in-time recovery test - $(date -u '+%Y-%m-%d %H:%M:%S UTC')"
echo

echo '== 1. Weekly base backup (encrypted) =='
bash scripts/base_backup.sh
base=$(ls -1t backups/base/*.tar.gz.gpg | head -n1)
echo

echo '== 2. Legitimate change after the backup: prof1 sets student 7 in DBS101 to 15.00 =='
sql_as "${P1[@]}" "UPDATE grades SET grade_value = 15.00 WHERE student_id = 7 AND course_id = 101 RETURNING student_id, course_id, grade_value;"
echo '== 3. Named restore point =='
sql_su "SELECT pg_create_restore_point('before_incident');"
echo '== 4. Incident: compromised prof1 account zeroes every DBS101 grade =='
sql_as "${P1[@]}" "UPDATE grades SET grade_value = 0 WHERE course_id = 101 RETURNING student_id, grade_value;"
echo 'Live database after the incident:'
grades_101
echo

echo '== 5. Close the current WAL segment and wait for it to be archived =='
seg=$(sql_su "SELECT pg_walfile_name(pg_switch_wal());" | sed -n 3p | tr -d ' \r')
wd=$(wal_dir)
for _ in $(seq 1 30); do [[ -f $wd/$seg.gpg ]] && break; sleep 1; done
ls -l "$wd/$seg.gpg"
echo

echo "== 6. Recover a separate cluster from $base + WAL archive to 'before_incident' =="
gpg_decrypt "$base" | docker run --rm -i -v "$VOLUME:/var/lib/postgresql/data" --entrypoint sh "$IMAGE" -c '
  set -e
  d=/var/lib/postgresql/data
  tar -xzf - -C "$d"
  touch "$d/recovery.signal"
  chown -R postgres:postgres "$d"
  chmod 700 "$d"'
docker run -d --name "$NAME" \
  -v "$VOLUME:/var/lib/postgresql/data" \
  -v "$(host_path backups):/backups:ro" \
  -v "$(host_path secrets/backup_passphrase):/run/secrets/backup_passphrase:ro" \
  -v "$(host_path secrets/postgres_password):/run/secrets/postgres_password:ro" \
  -v "$(host_path secrets/pgcrypto_pii_key):/run/secrets/pgcrypto_pii_key:ro" \
  -v "$(host_path secrets/pgcrypto_audit_key):/run/secrets/pgcrypto_audit_key:ro" \
  --entrypoint docker-entrypoint.sh "$IMAGE" postgres \
  -c hba_file=/etc/postgresql/pg_hba.conf \
  -c archive_mode=off \
  -c 'restore_command=/usr/local/bin/restore_wal.sh %f %p' \
  -c recovery_target_name=before_incident \
  -c recovery_target_action=promote >/dev/null

pitr_sql() {
  docker exec -i "$NAME" sh -c 'PGPASSWORD="$(cat /run/secrets/postgres_password)" psql -X -v ON_ERROR_STOP=1 -U postgres -d university_cms "$@"' sh "$@"
}
for _ in $(seq 1 60); do
  [[ $(pitr_sql -Atc 'SELECT pg_is_in_recovery()' 2>/dev/null | tr -d '\r') == f ]] && break
  sleep 2
done
docker logs "$NAME" 2>&1 | grep -E 'starting point-in-time recovery|restored log file|recovery stopping|archive recovery complete|database system is ready' | sed 's/^/  /'
echo

echo '== 7. Verification =='
check 'recovered cluster has finished recovery and is writable' ok '^f$' \
  pitr_sql -Atc 'SELECT pg_is_in_recovery()'
check 'legitimate post-backup change was replayed from the WAL archive (student 7 = 15.00)' ok '^15\.00$' \
  pitr_sql -Atc 'SELECT grade_value FROM grades WHERE student_id = 7 AND course_id = 101'
check 'tampering is absent: no zero grades in DBS101' ok '^0$' \
  pitr_sql -Atc 'SELECT count(*) FROM grades WHERE course_id = 101 AND grade_value = 0'
check 'other DBS101 grades are back to their pre-incident values' ok '^6\|17\.25,8\|18\.25$' \
  pitr_sql -Atc "SELECT string_agg(student_id || '|' || grade_value, ',' ORDER BY student_id) FROM grades WHERE course_id = 101 AND student_id <> 7"
check 'recovered audit log contains the legitimate change but not the incident' ok '^1\|0$' \
  pitr_sql -Atc "SELECT count(*) FILTER (WHERE crypto.decrypt_audit(record_key)::json->>'grade_value' = '15.00'),
                        count(*) FILTER (WHERE crypto.decrypt_audit(record_key)::json->>'grade_value' = '0.00')
                 FROM audit_log WHERE table_name = 'grades' AND action = 'UPDATE' AND db_username = 'prof1'"
check 'row-level security is intact in the recovered cluster' ok '^t$' \
  pitr_sql -Atc "SELECT bool_and(relrowsecurity AND relforcerowsecurity) FROM pg_class WHERE relname IN ('users','courses','enrollments','grades','audit_log')"

summary
