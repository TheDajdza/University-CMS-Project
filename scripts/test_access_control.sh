#!/usr/bin/env bash
set -euo pipefail

COMPOSE_SERVICE=postgres
if docker compose version >/dev/null 2>&1; then
  exec_psql() {
    PGPASSWORD="$2" docker compose exec -T "$COMPOSE_SERVICE" psql -v ON_ERROR_STOP=1 -U "$1" -d university_cms
  }
elif command -v docker-compose >/dev/null 2>&1; then
  exec_psql() {
    PGPASSWORD="$2" docker-compose exec -T "$COMPOSE_SERVICE" psql -v ON_ERROR_STOP=1 -U "$1" -d university_cms
  }
else
  CONTAINER="${POSTGRES_CONTAINER:-}"
  if [[ -z "$CONTAINER" ]]; then
    CONTAINER=$(docker ps --filter "ancestor=postgres:16-alpine" --format '{{.Names}}' | head -n1)
  fi
  [[ -n "$CONTAINER" ]] || { echo 'No PostgreSQL container found' >&2; exit 1; }
  exec_psql() {
    docker exec -i -e PGPASSWORD="$2" "$CONTAINER" psql -v ON_ERROR_STOP=1 -U "$1" -d university_cms
  }
fi

run_as() {
  local role=$1 password=$2 sql=$3
  printf '%s\n' "$sql" | exec_psql "$role" "$password"
}

expect_zero_or_error() {
  local name=$1 role=$2 password=$3 sql=$4 expected_error=${5:-}
  echo "== $name =="
  set +e
  output=$(run_as "$role" "$password" "$sql" 2>&1)
  status=$?
  set -e
  printf '%s\n' "$output"
  if [[ -n "$expected_error" && ( $status -eq 0 || $output != *"$expected_error"* ) ]]; then
    echo "FAIL: $name did not produce the expected permission error" >&2
    exit 1
  fi
  if [[ $status -eq 0 ]]; then
    if [[ $(printf '%s\n' "$output" | grep -Ec '^[[:space:]]*[0-9]+[[:space:]]|UPDATE [1-9]|INSERT [1-9]|DELETE [1-9]' || true) -eq 0 ]]; then
      echo "PASS: $name"
    else
      echo "FAIL: $name unexpectedly returned or changed data" >&2
      exit 1
    fi
  else
    echo "PASS: $name denied"
  fi
}

tuples_only=$'\\set QUIET on\n\\pset format unaligned\n\\pset tuples_only on\n'

echo '== student1 reads own grades =='
run_as student1 student1_password "SELECT student_id, course_id, grade_value FROM grades ORDER BY student_id, course_id;"

expect_zero_or_error 'student1 cannot read student2 grades' student1 student1_password \
  "SELECT student_id, course_id, grade_value FROM grades WHERE student_id=7;"

expect_zero_or_error 'student1 cannot read student2 identity' student1 student1_password \
  "SELECT user_id, full_name FROM users WHERE user_id=7;"

expect_zero_or_error 'student1 cannot update another student identity' student1 student1_password \
  "UPDATE users SET full_name='Tampered' WHERE user_id=7 RETURNING user_id;"

echo '== student1 updates own contact fields =='
run_as student1 student1_password "UPDATE users SET phone='+352 600 111' WHERE db_username='student1' RETURNING user_id, phone;"

expect_zero_or_error 'student1 cannot update own role' student1 student1_password \
  "UPDATE users SET role='admin' WHERE db_username='student1' RETURNING user_id, role;"

echo '== student1 may insert its own enrollment =='
run_as student1 student1_password "INSERT INTO enrollments(student_id,course_id,status) VALUES (current_app_user_id(),102,'active') ON CONFLICT DO NOTHING RETURNING *;"

expect_zero_or_error 'student1 cannot insert another student enrollment' student1 student1_password \
  "INSERT INTO enrollments(student_id,course_id,status) VALUES (7,102,'active') ON CONFLICT DO NOTHING RETURNING *;"

echo '== student1 deletes only own ungraded enrollment =='
run_as student1 student1_password "DELETE FROM enrollments WHERE student_id=current_app_user_id() AND course_id=102 RETURNING student_id,course_id;"

expect_zero_or_error 'student1 cannot delete graded own enrollment' student1 student1_password \
  "DELETE FROM enrollments WHERE student_id=current_app_user_id() AND course_id=101 RETURNING *;"

echo '== prof1 updates assigned course grade and PostgreSQL refreshes its timestamp =='
grade_update=$(run_as prof1 prof1_password "${tuples_only}UPDATE grades SET grade_value=17.25 WHERE student_id=6 AND course_id=101 RETURNING student_id,course_id,grade_value,graded_at=now();")
if [[ "$grade_update" != '6|101|17.25|t' ]]; then
  printf 'FAIL: expected the updated grade and refreshed timestamp, got %q\n' "$grade_update" >&2
  exit 1
fi
echo 'PASS: prof1 updated grade_value to 17.25 and graded_at matched now()'

expect_zero_or_error 'prof1 cannot change a grade student' prof1 prof1_password \
  "UPDATE grades SET student_id=9 WHERE student_id=6 AND course_id=101;" 'permission denied for table grades'

expect_zero_or_error 'prof1 cannot set graded_at directly' prof1 prof1_password \
  "UPDATE grades SET graded_at='2020-01-01' WHERE student_id=7 AND course_id=101;" 'permission denied for table grades'

expect_zero_or_error 'prof1 cannot update another professor course' prof1 prof1_password \
  "UPDATE grades SET grade_value=1 WHERE student_id=6 AND course_id=103 RETURNING *;"

echo '== professor directory exposes assigned-course students only =='
run_as prof1 prof1_password "SELECT user_id,full_name FROM student_directory ORDER BY user_id;"

expect_zero_or_error 'prof1 cannot insert grade for unassigned course' prof1 prof1_password \
  "INSERT INTO grades(student_id,course_id,grade_value,graded_by) VALUES (6,103,10,3) RETURNING *;"

expect_zero_or_error 'admin1 cannot read grades' admin1 admin1_password \
  "SELECT * FROM grades;"

expect_zero_or_error 'admin1 cannot insert grades' admin1 admin1_password \
  "INSERT INTO grades(student_id,course_id,grade_value,graded_by) VALUES (6,101,10,3) RETURNING *;"

expect_zero_or_error 'admin1 cannot truncate enrollments' admin1 admin1_password \
  "TRUNCATE enrollments;" 'permission denied for table enrollments'

echo '== auditor1 reads audit log =='
run_as auditor1 auditor1_password "SELECT log_id,db_username,action,table_name FROM audit_log ORDER BY log_id LIMIT 10;"

echo '== auditor1 sees prof1 as the latest grade updater =='
audit_actor=$(run_as auditor1 auditor1_password "${tuples_only}SELECT db_username FROM audit_log WHERE table_name='grades' AND action='UPDATE' ORDER BY log_id DESC LIMIT 1;")
if [[ "$audit_actor" != 'prof1' ]]; then
  printf 'FAIL: expected one row containing prof1, got %q\n' "$audit_actor" >&2
  exit 1
fi
printf 'PASS: latest grades UPDATE logged as %s\n' "$audit_actor"

echo '== auditor1 updates only reviewed flag =='
run_as auditor1 auditor1_password "UPDATE audit_log SET reviewed=true WHERE log_id=(SELECT min(log_id) FROM audit_log) RETURNING log_id,reviewed;"

expect_zero_or_error 'student1 cannot read audit log' student1 student1_password \
  "SELECT * FROM audit_log;"

SCRIPT_DIR=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
exec_psql postgres postgres < "$SCRIPT_DIR/test_lifecycle.sql"

echo '== all access-control tests completed =='
