#!/usr/bin/env bash
set -euo pipefail

psql_role() {
  local role=$1 password=$2 sql=$3
  PGPASSWORD="$password" docker compose exec -T postgres \
    psql -v ON_ERROR_STOP=1 -U "$role" -d university_cms -c "$sql"
}

echo '== student1 sees only their own grades =='
psql_role student1 student1_password "SELECT student_id, course_id, grade_value FROM grades ORDER BY student_id, course_id;"

echo '== student1 cannot read student2 identity through users table =='
psql_role student1 student1_password "SELECT user_id, full_name FROM users WHERE user_id=7;"

echo '== prof1 can update a grade in course 101 =='
psql_role prof1 prof1_password "UPDATE grades SET grade_value=17.25 WHERE student_id=6 AND course_id=101;"

echo '== prof1 is denied updating course 103 (professor 2) =='
if psql_role prof1 prof1_password "UPDATE grades SET grade_value=1.00 WHERE student_id=6 AND course_id=103;" 2>/dev/null; then
  echo 'UNEXPECTED: cross-course update succeeded'
  exit 1
else
  echo 'PASS: cross-course update denied'
fi

echo '== admin1 cannot access grades =='
if psql_role admin1 admin1_password "SELECT * FROM grades;" 2>/dev/null; then
  echo 'UNEXPECTED: admin grade read succeeded'
  exit 1
else
  echo 'PASS: admin grade read denied'
fi

echo '== professor directory exposes only assigned-course students =='
psql_role prof1 prof1_password "SELECT * FROM student_directory ORDER BY user_id;"
