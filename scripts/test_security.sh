#!/usr/bin/env bash
# Security test suite: transport encryption, authentication, privilege-escalation and
# policy-bypass attempts, SQL injection, column encryption, key handling and encrypted
# backups. Each check states its expected result; exits non-zero if any check fails.
#
#   bash scripts/test_security.sh
source "$(dirname "$0")/lib.sh"
require_secrets

S1=(student1 student1_password)
P1=(prof1 prof1_password)
A1=(admin1 admin1_password)
AU=(auditor1 auditor1_password)

# Raw connection with an arbitrary libpq connection string (for negative TLS/auth tests).
connect_raw() {  # <password> <conninfo> <sql>
  compose exec -T -e PGPASSWORD="$1" "$SERVICE" psql -X -v ON_ERROR_STOP=1 "$2" -c "$3"
}
TLS="host=localhost dbname=$DB_NAME sslrootcert=$CA_IN_CONTAINER"

echo "# Security tests - $(date -u '+%Y-%m-%d %H:%M:%S UTC')"
echo

echo '########## 1. Encryption in transit (TLS) ##########'
check 'server has TLS enabled, TLS 1.3 minimum, SCRAM password hashing' ok 'on.*TLSv1\.3.*scram-sha-256' \
  sql_su "SELECT current_setting('ssl') AS ssl, current_setting('ssl_min_protocol_version') AS min_tls, current_setting('password_encryption') AS pw;"

check 'student1 session is TLS 1.3 with an AEAD cipher' ok '\| t +\| TLSv1\.3 +\| TLS_AES_256_GCM_SHA384' \
  sql_as "${S1[@]}" "SELECT pid = pg_backend_pid() AS me, ssl, version, cipher FROM pg_stat_ssl WHERE pid = pg_backend_pid();"

check 'plaintext TCP connection is rejected (sslmode=disable)' denied 'rejects connection .* no encryption' \
  connect_raw student1_password "$TLS user=student1 sslmode=disable" 'SELECT 1'

container_ip=$(compose exec -T "$SERVICE" hostname -i | tr -d '\r' | awk '{print $1}')
check "client refuses a certificate that does not match the host name ($container_ip)" denied 'does not match host name' \
  connect_raw student1_password "host=$container_ip dbname=$DB_NAME user=student1 sslmode=verify-full sslrootcert=$CA_IN_CONTAINER" 'SELECT 1'

check 'superuser login over the network is rejected, even with TLS' denied 'rejects connection .*user "postgres"' \
  connect_raw "$(cat secrets/postgres_password)" "$TLS user=postgres sslmode=verify-full" 'SELECT 1'

check 'port is published on the host loopback interface only' ok '^127\.0\.0\.1:5432' \
  compose port "$SERVICE" 5432

check 'server certificate is signed by the project CA and valid for localhost' ok 'tls/server.crt: OK' \
  openssl verify -CAfile tls/ca.crt tls/server.crt

echo '########## 2. Authentication ##########'
check 'wrong password is rejected' denied 'password authentication failed for user "student1"' \
  connect_raw wrong-password "$TLS user=student1 sslmode=verify-full" 'SELECT 1'

check 'unknown user is rejected' denied 'password authentication failed for user "mallory"' \
  connect_raw whatever "$TLS user=mallory sslmode=verify-full" 'SELECT 1'

check 'group role student_role cannot log in' denied 'password authentication failed|not permitted to log in' \
  connect_raw guessed-password "$TLS user=student_role sslmode=verify-full" 'SELECT 1'

check 'every login role has a SCRAM-SHA-256 verifier (no MD5 or plaintext)' ok '\(0 rows\)' \
  sql_su "SELECT rolname FROM pg_authid WHERE rolcanlogin AND (rolpassword IS NULL OR rolpassword NOT LIKE 'SCRAM-SHA-256\$%');"

check 'failed logins are written to the server log' ok 'password authentication failed for user "mallory"' \
  bash -c "docker compose logs --since 5m $SERVICE 2>&1 | grep -E 'FATAL: +password authentication failed' | tail -n 3"

echo '########## 3. Privilege escalation and policy bypass ##########'
check 'student1 cannot SET ROLE admin_role' denied 'permission denied to set role' \
  sql_as "${S1[@]}" "SET ROLE admin_role;"
check 'student1 cannot impersonate prof1 (SET SESSION AUTHORIZATION)' denied 'permission denied to set session authorization' \
  sql_as "${S1[@]}" "SET SESSION AUTHORIZATION prof1;"
check 'student1 cannot disable row-level security' denied 'must be owner' \
  sql_as "${S1[@]}" "ALTER TABLE grades DISABLE ROW LEVEL SECURITY;"
check 'student1 cannot drop a policy' denied 'must be owner' \
  sql_as "${S1[@]}" "DROP POLICY grades_student_select ON grades;"
check 'student1 cannot create objects in schema public' denied 'permission denied for schema public' \
  sql_as "${S1[@]}" "CREATE TABLE public.shadow(x int);"
check 'student1 cannot TRUNCATE enrollments' denied 'permission denied' \
  sql_as "${S1[@]}" "TRUNCATE enrollments;"
check 'student1 cannot read password verifiers (pg_authid)' denied 'permission denied' \
  sql_as "${S1[@]}" "SELECT rolname, rolpassword FROM pg_authid;"
check 'student1 cannot change its login mapping (db_username)' denied 'permission denied' \
  sql_as "${S1[@]}" "UPDATE users SET db_username='student2' WHERE db_username='student1';"
check 'prof1 cannot delete grades' denied 'permission denied' \
  sql_as "${P1[@]}" "DELETE FROM grades WHERE course_id=101;"
check 'prof1 cannot attribute a grade to another professor' denied 'permission denied for table grades' \
  sql_as "${P1[@]}" "UPDATE grades SET graded_by=4 WHERE student_id=6 AND course_id=101;"
check 'prof1 cannot enter a new grade under another professor' denied 'row-level security' \
  sql_as "${P1[@]}" "INSERT INTO grades(student_id,course_id,grade_value,graded_by) VALUES (9,101,10,4);"
check 'prof1 cannot move a grade into prof2 course' denied 'permission denied for table grades' \
  sql_as "${P1[@]}" "UPDATE grades SET course_id=104 WHERE student_id=6 AND course_id=101;"
check 'grade range is enforced (25 > 20)' denied 'violates check constraint' \
  sql_as "${P1[@]}" "UPDATE grades SET grade_value=25 WHERE student_id=6 AND course_id=101;"
check 'admin1 cannot drop the grades table' denied 'must be owner' \
  sql_as "${A1[@]}" "DROP TABLE grades;"
check 'admin1 cannot read grades through the audit log' denied 'permission denied' \
  sql_as "${A1[@]}" "SELECT record_key FROM audit_log WHERE table_name='grades';"
check 'auditor1 cannot forge an audit entry' denied 'permission denied' \
  sql_as "${AU[@]}" "INSERT INTO audit_log(db_username, action, table_name) VALUES ('prof2','UPDATE','grades');"
check 'auditor1 cannot delete audit entries' denied 'permission denied' \
  sql_as "${AU[@]}" "DELETE FROM audit_log;"
check 'every SECURITY DEFINER function pins its search_path' ok '\(0 rows\)' \
  sql_su "SELECT p.oid::regprocedure FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
          WHERE p.prosecdef AND n.nspname IN ('public','crypto')
            AND NOT EXISTS (SELECT 1 FROM unnest(coalesce(p.proconfig, '{}')) c WHERE c LIKE 'search_path=%');"

echo '########## 4. SQL injection ##########'
# The project has no application layer yet, so these simulate what an injected
# string would execute with a student's database identity.
check 'tautology injection (OR 1=1) still returns only the caller'"'"'s own rows' ok '^ +1$' \
  sql_as "${S1[@]}" "SELECT count(DISTINCT student_id) FROM grades WHERE course_id = 101 OR 1=1;"
check 'UNION injection into the audit log is denied' denied 'permission denied' \
  sql_as "${S1[@]}" "SELECT title FROM courses WHERE course_code = 'x' UNION SELECT record_key FROM audit_log;"
check 'stacked-query injection cannot modify grades' denied 'permission denied' \
  sql_as "${S1[@]}" "SELECT title FROM courses WHERE course_code = 'x'; UPDATE grades SET grade_value = 20;"
check 'parameterised query treats the payload as data (0 rows)' ok '\(0 rows\)' \
  sql_as "${S1[@]}" "PREPARE find_course(text) AS SELECT course_id, title FROM courses WHERE course_code = \$1;
                     EXECUTE find_course('DBS101'' OR ''1''=''1');"
check 'parameterised query returns the legitimate match' ok '\(1 row\)' \
  sql_as "${S1[@]}" "PREPARE find_course(text) AS SELECT course_id, title FROM courses WHERE course_code = \$1;
                     EXECUTE find_course('DBS101');"

echo '########## 5. Column encryption and key handling ##########'
check 'all stored phone numbers are ciphertext' ok '^ +0$' \
  sql_su "SELECT count(*) FROM users WHERE phone IS NOT NULL AND NOT crypto.is_encrypted(phone);"
check 'all audit snapshots are ciphertext' ok '^ +0$' \
  sql_su "SELECT count(*) FROM audit_log WHERE record_key IS NOT NULL AND NOT crypto.is_encrypted(record_key);"
check 'raw stored value is an OpenPGP message' ok 'BEGIN PGP MESSAGE' \
  sql_as "${S1[@]}" "SELECT phone FROM users;"
check 'student1 decrypts its own phone' ok '\+352' \
  sql_as "${S1[@]}" "SELECT crypto.decrypt_pii(phone) FROM users;"
check 'auditor1 decrypts an audit snapshot' ok '"grade_value"' \
  sql_as "${AU[@]}" "SELECT crypto.decrypt_audit(record_key) FROM audit_log WHERE table_name='grades' ORDER BY log_id DESC LIMIT 1;"
check 'student1 cannot decrypt audit snapshots' denied 'permission denied for function decrypt_audit' \
  sql_as "${S1[@]}" "SELECT crypto.decrypt_audit('x');"
check 'auditor1 cannot decrypt personal data' denied 'permission denied for function decrypt_pii' \
  sql_as "${AU[@]}" "SELECT crypto.decrypt_pii('x');"
check 'student1 cannot call the key reader' denied 'permission denied for function read_key' \
  sql_as "${S1[@]}" "SELECT crypto.read_key('pgcrypto_pii_key');"
check 'student1 cannot read key files from the server' denied 'permission denied for function pg_read_file' \
  sql_as "${S1[@]}" "SELECT pg_read_file('/run/secrets/pgcrypto_pii_key');"
check 'the wrong key cannot decrypt (integrity of ciphertext)' denied 'Wrong key or corrupt data' \
  sql_su "SELECT pgp_sym_decrypt(dearmor(phone), 'not-the-key') FROM users LIMIT 1;"
check 'audit entries record the authenticated login, not the function owner' ok 'prof1' \
  sql_as "${AU[@]}" "SELECT db_username FROM audit_log WHERE table_name='grades' AND action='UPDATE' ORDER BY log_id DESC LIMIT 1;"

dump_text() { su_exec pg_dump -U postgres -d "$DB_NAME" --data-only -t users -t audit_log; }
check 'a plain pg_dump contains no plaintext phone numbers' ok '^0$' \
  bash -c "$(declare -f compose su_exec dump_text); SERVICE=$SERVICE DB_NAME=$DB_NAME; dump_text | grep -c '+352' || true"
check 'neither encryption key is stored in the database or its dumps' ok '^0$' \
  bash -c "$(declare -f compose su_exec); SERVICE=$SERVICE; su_exec pg_dump -U postgres -d $DB_NAME | grep -c -F -f secrets/pgcrypto_pii_key -f secrets/pgcrypto_audit_key || true"

echo '########## 6. Encrypted backups and WAL archive ##########'
latest() { ls -1t $1 2>/dev/null | head -n1 || true; }
bash scripts/backup.sh >/dev/null
dump=$(latest 'backups/logical/*.dump.gpg')
check 'logical backup on disk is not a readable pg_dump archive' ok '^not-pgdmp$' \
  bash -c "[[ \$(head -c 5 '$dump') == PGDMP ]] && echo pgdmp || echo not-pgdmp"
check 'logical backup is an OpenPGP AES-256 message' ok 'AES256' \
  bash -c "gpg --batch --list-packets --pinentry-mode loopback --passphrase-file secrets/backup_passphrase '$dump' 2>&1 | head -5"
check 'logical backup decrypts to a valid pg_dump archive' ok '^PGDMP$' \
  bash -c "$(declare -f gpg_decrypt); BACKUP_PASSPHRASE_FILE=$BACKUP_PASSPHRASE_FILE; gpg_decrypt '$dump' | head -c 5; echo"
check 'logical backup cannot be decrypted with a wrong passphrase' denied 'decryption failed|Bad session key' \
  bash -c "echo wrong > \"\${TMPDIR:-/tmp}/wrongpass\"; gpg --batch --pinentry-mode loopback --no-symkey-cache --passphrase-file \"\${TMPDIR:-/tmp}/wrongpass\" --decrypt '$dump' >/dev/null"
check 'logical backup checksum verifies' ok ': OK' \
  bash -c "cd backups/logical && sha256sum -c '$(basename "$dump").sha256'"

sql_su "SELECT pg_switch_wal();" >/dev/null
sleep 3
check 'WAL archiving succeeds with no failures' ok '\| +0 +\|' \
  sql_su "SELECT archived_count, failed_count, last_archived_wal FROM pg_stat_archiver;"
wal=$(latest "$(wal_dir)/0*.gpg")
check 'archived WAL segment is encrypted' ok 'AES256' \
  bash -c "gpg --batch --list-packets --pinentry-mode loopback --passphrase-file secrets/backup_passphrase '$wal' 2>&1 | head -5"

summary
