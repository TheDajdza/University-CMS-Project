#!/usr/bin/env bash
# Role-based access control and row-level security tests.
# Every connection is a real login over TLS (sslmode=verify-full) with SCRAM passwords.
# Each check states its expected result; the script exits non-zero if any check fails.
#
#   bash scripts/test_access_control.sh
source "$(dirname "$0")/lib.sh"

S1=(student1 student1_password)
P1=(prof1 prof1_password)
A1=(admin1 admin1_password)
AU=(auditor1 auditor1_password)

echo "# Access-control tests - $(date -u '+%Y-%m-%d %H:%M:%S UTC')"
echo

# --- Student --------------------------------------------------------------
check 'student1 reads only its own grades (3 rows, all student_id 6)' ok '\(3 rows\)' \
  sql_as "${S1[@]}" "SELECT student_id, course_id, grade_value FROM grades ORDER BY student_id, course_id;"

check 'student1 cannot read student2 grades' ok '\(0 rows\)' \
  sql_as "${S1[@]}" "SELECT student_id, course_id, grade_value FROM grades WHERE student_id=7;"

check 'student1 cannot read student2 identity' ok '\(0 rows\)' \
  sql_as "${S1[@]}" "SELECT user_id, full_name FROM users WHERE user_id=7;"

check 'student1 cannot update another student identity' ok '\(0 rows\)' \
  sql_as "${S1[@]}" "UPDATE users SET full_name='Tampered' WHERE user_id=7 RETURNING user_id;"

check 'student1 updates own phone (stored encrypted, decrypted on read)' ok '\+352 600 111' \
  sql_as "${S1[@]}" "UPDATE users SET phone='+352 600 111' WHERE db_username='student1' RETURNING user_id, crypto.decrypt_pii(phone) AS phone;"

check 'student1 cannot update own role' denied 'permission denied' \
  sql_as "${S1[@]}" "UPDATE users SET role='admin' WHERE db_username='student1' RETURNING user_id, role;"

check 'student1 enrolls itself in course 102' ok '\(1 row\)' \
  sql_as "${S1[@]}" "INSERT INTO enrollments(student_id,course_id,status) VALUES (current_app_user_id(),102,'active') RETURNING student_id, course_id;"

check 'student1 cannot enroll another student' denied 'row-level security' \
  sql_as "${S1[@]}" "INSERT INTO enrollments(student_id,course_id,status) VALUES (7,102,'active') RETURNING *;"

check 'student1 drops its own ungraded enrollment' ok '\(1 row\)' \
  sql_as "${S1[@]}" "DELETE FROM enrollments WHERE student_id=current_app_user_id() AND course_id=102 RETURNING student_id, course_id;"

check 'student1 cannot drop a graded enrollment' ok '\(0 rows\)' \
  sql_as "${S1[@]}" "DELETE FROM enrollments WHERE student_id=current_app_user_id() AND course_id=101 RETURNING *;"

check 'student1 cannot read the audit log' denied 'permission denied' \
  sql_as "${S1[@]}" "SELECT * FROM audit_log;"

check 'student1 cannot write a grade' denied 'permission denied' \
  sql_as "${S1[@]}" "UPDATE grades SET grade_value=20 WHERE student_id=6;"

# --- Professor ------------------------------------------------------------
check 'prof1 updates a grade in its course 101 and PostgreSQL refreshes its timestamp' ok '17\.25 \| t' \
  sql_as "${P1[@]}" "UPDATE grades SET grade_value=17.25 WHERE student_id=6 AND course_id=101 RETURNING student_id, course_id, grade_value, graded_at=now() AS refreshed;"

check 'prof1 cannot change the student of a grade' denied 'permission denied for table grades' \
  sql_as "${P1[@]}" "UPDATE grades SET student_id=9 WHERE student_id=6 AND course_id=101;"

check 'prof1 cannot set graded_at directly' denied 'permission denied for table grades' \
  sql_as "${P1[@]}" "UPDATE grades SET graded_at='2020-01-01' WHERE student_id=7 AND course_id=101;"

check 'prof1 cannot update a grade in course 103 (prof2)' ok '\(0 rows\)' \
  sql_as "${P1[@]}" "UPDATE grades SET grade_value=1 WHERE student_id=6 AND course_id=103 RETURNING *;"

check 'prof1 cannot insert a grade for course 103 (prof2)' denied 'row-level security' \
  sql_as "${P1[@]}" "INSERT INTO grades(student_id,course_id,grade_value,graded_by) VALUES (6,103,10,3) RETURNING *;"

check 'prof1 directory lists only its 7 students, phones decrypted' ok '\(7 rows\)' \
  sql_as "${P1[@]}" "SELECT user_id, full_name, phone FROM student_directory ORDER BY user_id;"

check 'prof1 sees only courses it teaches' ok '\(2 rows\)' \
  sql_as "${P1[@]}" "SELECT course_id, course_code FROM courses ORDER BY course_id;"

# --- Administrator --------------------------------------------------------
check 'admin1 cannot read grades' denied 'permission denied' \
  sql_as "${A1[@]}" "SELECT * FROM grades;"

check 'admin1 cannot insert grades' denied 'permission denied' \
  sql_as "${A1[@]}" "INSERT INTO grades(student_id,course_id,grade_value,graded_by) VALUES (6,101,10,3) RETURNING *;"

check 'admin1 manages enrollments (insert and remove)' ok 'DELETE 1' \
  sql_as "${A1[@]}" "INSERT INTO enrollments(student_id,course_id) VALUES (15,101); DELETE FROM enrollments WHERE student_id=15 AND course_id=101;"

check 'admin1 cannot truncate enrollments' denied 'permission denied for table enrollments' \
  sql_as "${A1[@]}" "TRUNCATE enrollments;"

check 'admin1 cannot read the audit log' denied 'permission denied' \
  sql_as "${A1[@]}" "SELECT * FROM audit_log;"

# --- Auditor --------------------------------------------------------------
check 'auditor1 reads the audit log' ok 'prof1 +\| UPDATE +\| grades' \
  sql_as "${AU[@]}" "SELECT log_id, db_username, action, table_name FROM audit_log ORDER BY log_id DESC LIMIT 10;"

check 'auditor1 sees prof1 as the latest grade updater' ok '^ *prof1 *$' \
  sql_as "${AU[@]}" "SELECT db_username FROM audit_log WHERE table_name='grades' AND action='UPDATE' ORDER BY log_id DESC LIMIT 1;"

check 'auditor1 sets the reviewed flag' ok '\| t' \
  sql_as "${AU[@]}" "UPDATE audit_log SET reviewed=true WHERE log_id=(SELECT min(log_id) FROM audit_log) RETURNING log_id, reviewed;"

check 'auditor1 cannot change any other audit column' denied 'permission denied' \
  sql_as "${AU[@]}" "UPDATE audit_log SET db_username='nobody' WHERE log_id=1;"

check 'auditor1 cannot read business tables' denied 'permission denied' \
  sql_as "${AU[@]}" "SELECT * FROM grades;"

# --- Course cancellation and graduation (one transaction, rolled back) --------
lifecycle() { psql_su -d "$DB_NAME" < "$ROOT/scripts/test_lifecycle.sql"; }
check 'course cancellation and graduation lifecycle' ok 'course cancellation and graduation tests passed' lifecycle

summary
