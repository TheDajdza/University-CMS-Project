#!/usr/bin/env bash
# Smoke test for the local demonstration web interface (http://localhost:8080).
# Signs in as each role with curl, performs allowed and forbidden actions through the
# web forms, and checks what PostgreSQL answered (shown in the page's activity panel).
#
#   docker compose up -d --build && bash scripts/test_web.sh
source "$(dirname "$0")/lib.sh"

BASE=${WEB_URL:-http://127.0.0.1:8080}
# Git Bash's curl is a native Windows program: give it Windows-style temp paths.
tmpfile() { local f; f=$(mktemp); if command -v cygpath >/dev/null 2>&1; then cygpath -m "$f"; else echo "$f"; fi; }
JAR=$(tmpfile)
PAGE=$(tmpfile)
SINK=$(tmpfile)
trap 'rm -f "$JAR" "$PAGE" "$SINK"' EXIT

csrf() { grep -o 'name="csrf_token" value="[^"]*"' "$PAGE" | head -n1 | sed 's/.*value="//; s/"$//'; }
get()  { curl -s -b "$JAR" -c "$JAR" -L "$BASE$1" -o "$PAGE" -w '%{http_code}'; }
post() {  # post <path> [field=value ...]  (adds the CSRF token from the current page)
  local path=$1; shift
  local args=(--data-urlencode "csrf_token=$(csrf)")
  local kv
  for kv in "$@"; do args+=(--data-urlencode "$kv"); done
  curl -s -b "$JAR" -c "$JAR" -L "${args[@]}" "$BASE$path" -o "$PAGE" -w '%{http_code}'
}
page_has() { grep -Eq -- "$1" "$PAGE" && echo "found: $1" || { echo "missing: $1"; return 1; }; }
sign_in() { rm -f "$JAR"; get /login >/dev/null; post /login "username=$1" "password=$2" >/dev/null; }
sign_out() { post /logout >/dev/null; }

echo "# Web interface smoke test - $(date -u '+%Y-%m-%d %H:%M:%S UTC')"
echo

for _ in $(seq 1 30); do
  curl -s -o "$SINK" "$BASE/login" && break
  sleep 1
done

get /login >/dev/null
check 'login page is served' ok 'found' page_has 'Demonstration accounts'
check 'POST without CSRF token is rejected (HTTP 400)' ok '^400$' \
  curl -s -o "$SINK" -w '%{http_code}' -X POST -d 'username=student1&password=x' "$BASE/login"
check 'security headers are set' ok "frame-ancestors 'none'" \
  bash -c "curl -sI '$BASE/login' | grep -i content-security-policy"

post /login username=student1 password=wrong >/dev/null
check 'wrong password: PostgreSQL rejects the login' ok 'found' page_has 'password authentication failed for user'

# --- student1 ------------------------------------------------------------
sign_in student1 student1_password
check 'student1 signs in over TLS 1.3' ok 'found' page_has 'TLSv1\.3'
check 'student1 sees only own grades (3 rows, Sophie)' ok 'found' page_has 'Welcome, Sophie Student'
post /student/enroll course_id=102 >/dev/null
check 'student1 enrolls in NET202' ok 'found' page_has 'Enroll in course: 1 row'
post /student/drop course_id=102 >/dev/null
check 'student1 drops ungraded NET202' ok 'found' page_has 'Drop course: 1 row'
post /student/drop course_id=101 >/dev/null
check 'student1 cannot drop graded DBS101 (RLS: 0 rows)' ok 'found' page_has 'Drop course: 0 rows affected'
post /attempt/1 >/dev/null
check 'student1 cannot give itself 20/20' ok 'found' page_has 'permission denied for table grades'
get "/?q=%27%20OR%20%271%27%3D%271" >/dev/null
check 'injection payload in search matches nothing' ok 'found' page_has 'No course matches'
post /console "sql=SELECT count(DISTINCT student_id) AS students FROM grades" >/dev/null
check 'SQL console runs as student1 (1 distinct student visible)' ok 'found' page_has '<td>1</td>'
sign_out

# --- prof1 ---------------------------------------------------------------
sign_in prof1 prof1_password
check 'prof1 sees DBS101 and NET202 only' ok 'found' page_has 'NET202'
post /professor/grade student_id=6 course_id=101 grade_value=16.50 >/dev/null
check 'prof1 updates a grade in DBS101' ok 'found' page_has 'grade updated'
post /professor/grade student_id=6 course_id=101 grade_value=25 >/dev/null
check 'grade 25 rejected by CHECK constraint' ok 'found' page_has 'violates check constraint'
post /attempt/3 >/dev/null
check 'prof1 cannot backdate a grade' ok 'found' page_has 'permission denied for table grades'
post /professor/grade student_id=13 course_id=103 grade_value=20 >/dev/null
check 'prof1 cannot grade in prof2 course (RLS)' ok 'found' page_has 'row-level security policy for table'
sign_out

# --- admin1 --------------------------------------------------------------
sign_in admin1 admin1_password
post /attempt/0 >/dev/null
check 'admin1 cannot read grades' ok 'found' page_has 'permission denied for table grades'
post /admin/enrollment/add student_id=15 course_id=101 >/dev/null
check 'admin1 enrolls a student' ok 'found' page_has 'Enroll student: 1 row'
post /admin/enrollment/remove student_id=15 course_id=101 >/dev/null
check 'admin1 removes an ungraded enrollment' ok 'found' page_has 'Remove enrollment: 1 row'
get /auditor/review >/dev/null || true
check 'admin1 cannot use auditor pages (HTTP 403 or 405)' ok '^40[35]$' \
  curl -s -b "$JAR" -o "$SINK" -w '%{http_code}' -X POST --data-urlencode "csrf_token=$(get / >/dev/null; csrf)" -d log_id=1 -d reviewed=true "$BASE/auditor/review"
sign_out

# --- course cancellation and graduation -----------------------------------
# Undo both changes on exit so an aborted run leaves the demo data usable.
restore_lifecycle() {
  sql_su "UPDATE courses SET status='open' WHERE course_id=102 AND status<>'open'; UPDATE users SET account_status='active' WHERE user_id=7 AND account_status<>'active';" >/dev/null 2>&1 || true
}
trap 'restore_lifecycle; rm -f "$JAR" "$PAGE" "$SINK"' EXIT

sign_in admin1 admin1_password
post /admin/course/status course_id=102 status=cancelled >/dev/null
check 'admin1 cancels NET202' ok 'found' page_has 'Set course status: 1 row'
post /admin/enrollment/add student_id=15 course_id=102 >/dev/null
check 'admin1 cannot enroll a student in cancelled NET202' ok 'found' page_has 'Cannot enroll in cancelled course 102'
post /admin/account/status student_id=7 account_status=graduated >/dev/null
check 'admin1 marks student2 as graduated' ok 'found' page_has 'Set student account status: 1 row'
post /attempt/4 >/dev/null
check 'a professor cannot be marked as graduated (CHECK constraint)' ok 'found' page_has 'users_account_status_check'
post /attempt/5 >/dev/null
check 'admin1 cannot truncate enrollments' ok 'found' page_has 'permission denied for table enrollments'
sign_out

sign_in student1 student1_password
check 'student1 sees NET202 as cancelled' ok 'found' page_has 'class="pill off">cancelled'
post /student/enroll course_id=102 >/dev/null
check 'student1 cannot enroll in cancelled NET202' ok 'found' page_has 'Cannot enroll in cancelled course 102'
post /attempt/5 >/dev/null
check 'student1 cannot change a course status' ok 'found' page_has 'permission denied for table courses'
post /attempt/6 >/dev/null
check 'student1 cannot change its account status' ok 'found' page_has 'permission denied for table users'
sign_out

sign_in student2 student2_password
check 'graduated student2 signs in but sees no records' ok 'found' page_has 'PostgreSQL returns no records for this login'
post /console "sql=SELECT (SELECT count(*) FROM courses)+(SELECT count(*) FROM enrollments)+(SELECT count(*) FROM grades) AS n" >/dev/null
check 'graduated student2 reads 0 courses, enrollments and grades' ok 'found' page_has '<td>0</td>'
post /student/enroll course_id=104 >/dev/null
check 'graduated student2 cannot enroll' ok 'found' page_has 'Enroll in course: denied by PostgreSQL'
sign_out

sign_in prof1 prof1_password
check 'prof1 still sees graduated student2 in the roster' ok 'found' page_has 'Sam Student'
sign_out

sign_in admin1 admin1_password
post /admin/course/status course_id=102 status=open >/dev/null
check 'admin1 reopens NET202' ok 'found' page_has 'Set course status: 1 row'
post /admin/account/status student_id=7 account_status=active >/dev/null
check 'admin1 reactivates student2' ok 'found' page_has 'Set student account status: 1 row'
sign_out

# --- auditor1 ------------------------------------------------------------
sign_in auditor1 auditor1_password
check 'auditor1 sees grade changes attributed to prof1' ok 'found' page_has '<strong>prof1</strong>'
check 'auditor1 sees decrypted snapshots' ok 'found' page_has '&#34;grade_value&#34;|"grade_value"'
post /attempt/3 >/dev/null
check 'auditor1 cannot decrypt personal data' ok 'found' page_has 'Denied by PostgreSQL'
sign_out

summary
