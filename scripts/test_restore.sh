#!/usr/bin/env bash
# Full backup-and-recovery drill with verification.
#
#   bash scripts/test_restore.sh                # non-destructive: restore into university_cms_restore
#   bash scripts/test_restore.sh --destructive  # disaster drill: DROP the live demo database,
#                                               # restore it from the encrypted backup, retest
#
# A fingerprint of the database (row counts, content hashes of every table, decrypted
# phone numbers, RLS flags, policies, grants and triggers) is taken before the backup
# and compared with the restored database. The destructive mode is meant for the
# disposable demonstration database only.
source "$(dirname "$0")/lib.sh"
require_secrets

mode=${1:-}
if [[ -n $mode && $mode != --destructive ]]; then
  echo "Usage: $0 [--destructive]" >&2
  exit 2
fi

fingerprint() {  # <database>
  sql_su "
    SELECT 'rows.users',       count(*)::text FROM users
    UNION ALL SELECT 'rows.courses',     count(*)::text FROM courses
    UNION ALL SELECT 'rows.enrollments', count(*)::text FROM enrollments
    UNION ALL SELECT 'rows.grades',      count(*)::text FROM grades
    UNION ALL SELECT 'rows.audit_log',   count(*)::text FROM audit_log
    UNION ALL SELECT 'md5.users',       md5(string_agg(u::text, '|' ORDER BY user_id)) FROM users u
    UNION ALL SELECT 'md5.courses',     md5(string_agg(c::text, '|' ORDER BY course_id)) FROM courses c
    UNION ALL SELECT 'md5.enrollments', md5(string_agg(e::text, '|' ORDER BY student_id, course_id)) FROM enrollments e
    UNION ALL SELECT 'md5.grades',      md5(string_agg(g::text, '|' ORDER BY student_id, course_id)) FROM grades g
    UNION ALL SELECT 'md5.audit_log',   md5(string_agg(a::text, '|' ORDER BY log_id)) FROM audit_log a
    UNION ALL SELECT 'md5.decrypted_phones', md5(string_agg(user_id || '=' || crypto.decrypt_pii(phone), '|' ORDER BY user_id)) FROM users
    UNION ALL SELECT 'rls.enabled_forced', string_agg(relname || ':' || relrowsecurity || '/' || relforcerowsecurity, ',' ORDER BY relname)
              FROM pg_class WHERE relname IN ('users','courses','enrollments','grades','audit_log')
    UNION ALL SELECT 'policies', count(*) || ' ' || md5(string_agg(tablename || policyname || coalesce(qual,'') || coalesce(with_check,''), '|' ORDER BY tablename, policyname)) FROM pg_policies
    UNION ALL SELECT 'table_grants', md5(string_agg(grantee || privilege_type || table_name, '|' ORDER BY grantee, table_name, privilege_type))
              FROM information_schema.role_table_grants WHERE table_schema = 'public' AND grantee <> 'postgres'
    UNION ALL SELECT 'triggers', string_agg(tgname, ',' ORDER BY tgname) FROM pg_trigger WHERE NOT tgisinternal
    UNION ALL SELECT 'database_connect_acl', array_to_string(array(SELECT unnest(datacl)::text ORDER BY 1), ',') FROM pg_database WHERE datname = current_database()
    ORDER BY 1;" "$1"
}

echo "# Backup and recovery drill - $(date -u '+%Y-%m-%d %H:%M:%S UTC') ${mode:-(non-destructive)}"
echo

echo '== 1. Fingerprint of the source database =='
before=$(fingerprint "$DB_NAME")
printf '%s\n\n' "$before"

echo '== 2. Encrypted logical backup =='
bash scripts/backup.sh
dump=$(ls -1t backups/logical/*.dump.gpg | head -n1)
echo

if [[ $mode == --destructive ]]; then
  target=$DB_NAME
  echo "== 3. Simulated disaster: DROP DATABASE $target =="
  psql_su -d postgres -c "DROP DATABASE \"$target\" WITH (FORCE)"
  check 'database is really gone' denied "database \"$target\" does not exist" \
    sql_as student1 student1_password 'SELECT 1;'
else
  target=university_cms_restore
  echo "== 3. Restore target: $target (source database untouched) =="
fi
echo

echo "== 4. Restore from $dump =="
start=$(date +%s)
bash scripts/restore.sh "$dump" "$target"
echo "Restore took $(( $(date +%s) - start )) s"
echo

echo '== 5. Fingerprint of the restored database =='
after=$(fingerprint "$target")
printf '%s\n\n' "$after"

check 'restored fingerprint is identical to the source (data, policies, grants, triggers)' ok '^identical$' \
  bash -c "diff <(printf '%s\n' \"\$1\") <(printf '%s\n' \"\$2\") && echo identical" _ "$before" "$after"
check 'student1 can log in over TLS to the restored database' ok '\(3 rows\)' \
  sql_as_db student1 student1_password "$target" "SELECT course_id, grade_value FROM grades;"
check 'RLS still isolates students after restore' ok '\(0 rows\)' \
  sql_as_db student1 student1_password "$target" "SELECT * FROM grades WHERE student_id <> current_app_user_id();"
check 'admin1 still has no grade access after restore' denied 'permission denied' \
  sql_as_db admin1 admin1_password "$target" "SELECT * FROM grades;"
check 'encrypted columns still decrypt after restore (keys are outside the dump)' ok '\+352' \
  sql_as_db student1 student1_password "$target" "SELECT crypto.decrypt_pii(phone) FROM users;"

if [[ $mode == --destructive ]]; then
  echo '== 6. Full access-control suite against the recovered database =='
  if bash scripts/test_access_control.sh > /tmp/access_after_restore.txt 2>&1; then
    _record pass "access-control suite passes after recovery ($(tail -n1 /tmp/access_after_restore.txt))"
  else
    cat /tmp/access_after_restore.txt
    _record fail 'access-control suite after recovery'
  fi
fi

summary
