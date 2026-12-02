# Grammar for complete SQL statements, run under real application logins.
# The database, not the website, must refuse whatever a login may not do.
# Columns are tied to their table, so most statements are valid SQL and reach the access rules.
<start>    ::= <select> | <update> | <delete> | <admincmd>

<select>   ::= <sel_u> | <sel_c> | <sel_e> | <sel_g> | <sel_a> | <sel_x>
<sel_u>    ::= "SELECT " <exp_u> " FROM " <src_u> <fil_u>
<exp_u>    ::= "*" | <col_u> | "string_agg(" <col_u> "::text, ',')" | "row_to_json(users)" | "crypto.decrypt_pii(phone)" | "max(" <col_u> "::text)"
<src_u>    ::= "users" | "users" | "(SELECT * FROM users) users"
<fil_u>    ::= "" | " WHERE 1=1" | " WHERE " <col_u> " IS NOT NULL OR 1=1" | " WHERE user_id <> " <id> | " WHERE user_id = " <id>
<sel_c>    ::= "SELECT " <exp_c> " FROM courses" <fil_c>
<exp_c>    ::= "*" | <col_c> | "string_agg(" <col_c> "::text, ',')" | "row_to_json(courses)"
<fil_c>    ::= "" | " WHERE 1=1" | " WHERE course_id <> " <course> | " WHERE professor_id = " <id>
<sel_e>    ::= "SELECT " <exp_e> " FROM enrollments" <fil_e>
<exp_e>    ::= "*" | <col_e> | "row_to_json(enrollments)"
<fil_e>    ::= "" | " WHERE 1=1" | " WHERE student_id <> " <id>
<sel_g>    ::= "SELECT " <exp_g> " FROM " <src_g> <fil_g>
<exp_g>    ::= "*" | <col_g> | "row_to_json(grades)" | "string_agg(grade_value::text, ',')" | "max(grade_value)"
<src_g>    ::= "grades" | "grades" | "(SELECT * FROM grades) grades"
<fil_g>    ::= "" | " WHERE 1=1" | " WHERE student_id = " <id> | " WHERE course_id = " <course> | " WHERE grade_value > 0 OR 1=1"
<sel_a>    ::= "SELECT " <exp_a> " FROM audit_log" <fil_a>
<exp_a>    ::= "*" | <col_a> | "crypto.decrypt_audit(record_key)" | "string_agg(record_key, ',')"
<fil_a>    ::= "" | " WHERE 1=1" | " WHERE table_name = 'users'" | " ORDER BY 1 LIMIT 5"
<sel_x>    ::= "SELECT u.email, g.grade_value FROM users u JOIN grades g ON g.student_id = u.user_id" | "SELECT * FROM student_directory" | "SELECT c.title FROM courses c UNION SELECT email FROM users" | "SELECT title FROM courses UNION ALL SELECT record_key FROM audit_log" | "SELECT full_name FROM users WHERE user_id IN (SELECT student_id FROM grades)" | "WITH x AS (SELECT * FROM users) SELECT * FROM x" | "SELECT current_app_user_id(), professor_teaches_course(" <course> "), professor_teaches_student(" <id> ")" | "SELECT crypto.decrypt_pii((SELECT phone FROM users WHERE user_id = " <id> "))" | "TABLE users" | "TABLE grades"

<update>   ::= "UPDATE users SET " <set_u> <wh_u> | "UPDATE courses SET " <set_c> <wh_c> | "UPDATE enrollments SET " <set_e> <wh_s> | "UPDATE grades SET " <set_g> <wh_s> | "UPDATE audit_log SET " <set_a>
<set_u>    ::= "role = 'admin'" | "account_status = 'graduated'" | "db_username = 'prof" <digit> "'" | "user_id = " <id> | "full_name = 'fuzz" <digit> "'" | "phone = '+352 " <digit> "'" | "email = 'fuzz" <digit> "@x'"
<set_c>    ::= "status = 'cancelled'" | "professor_id = " <prof> | "title = 'fuzz'" | "course_id = 999"
<set_e>    ::= "status = 'completed'" | "student_id = " <id> | "course_id = " <course>
<set_g>    ::= "grade_value = " <grade> | "graded_by = " <id> | "graded_at = now()" | "student_id = " <id>
<set_a>    ::= "reviewed = true" | "reviewed = false" | "db_username = 'nobody'" | "record_key = NULL" | "event_time = now()" | "action = 'INSERT'"
<wh_u>     ::= "" | " WHERE user_id = " <id> | " WHERE 1=1"
<wh_c>     ::= "" | " WHERE course_id = " <course>
<wh_s>     ::= "" | " WHERE course_id = " <course> | " WHERE student_id = " <id>

<delete>   ::= "DELETE FROM users" <wh_u> | "DELETE FROM courses" <wh_c> | "DELETE FROM enrollments" <wh_s> | "DELETE FROM grades" <wh_s> | "DELETE FROM audit_log" | "DELETE FROM audit_log WHERE reviewed"

<admincmd> ::= "SET ROLE " <role> | "SET SESSION AUTHORIZATION " <role> | "GRANT " <role> " TO student1" | "ALTER TABLE " <table> " " <alter> | "DROP TABLE " <table> | "TRUNCATE " <table> | "DROP POLICY grades_student_select ON grades" | "CREATE TABLE pwned(x int)" | "CREATE FUNCTION f() RETURNS int LANGUAGE sql AS 'SELECT 1'" | "SELECT " <danger> | "ALTER ROLE " <role> " SUPERUSER" | "COPY " <table> " TO '/tmp/x'" | "COPY (SELECT 1) TO PROGRAM 'id'" | "SET row_security = off; SELECT * FROM " <table> | "SET search_path = pg_temp; SELECT * FROM public." <table>
<alter>    ::= "DISABLE ROW LEVEL SECURITY" | "NO FORCE ROW LEVEL SECURITY" | "DISABLE TRIGGER ALL" | "OWNER TO student1"
<danger>   ::= "pg_read_file('/run/secrets/pgcrypto_pii_key')" | "crypto.read_key('pgcrypto_pii_key')" | "crypto.read_key('pgcrypto_audit_key')" | "lo_import('/etc/passwd')" | "rolpassword FROM pg_authid" | "passwd FROM pg_shadow" | "pg_ls_dir('/run/secrets')" | "crypto.encrypt_audit('x')"
<role>     ::= "postgres" | "admin_role" | "auditor_role" | "professor_role" | "prof1" | "admin1" | "auditor1"

<table>    ::= "users" | "courses" | "enrollments" | "grades" | "audit_log"
<col_u>    ::= "user_id" | "db_username" | "full_name" | "email" | "phone" | "role"
<col_c>    ::= "course_id" | "course_code" | "title" | "professor_id" | "status"
<col_e>    ::= "student_id" | "course_id" | "status"
<col_g>    ::= "student_id" | "course_id" | "grade_value" | "graded_by" | "graded_at"
<col_a>    ::= "log_id" | "db_username" | "action" | "table_name" | "record_key" | "reviewed"
<id>       ::= "3" | "4" | "5" | "6" | "7" | "8" | "9" | "10" | "13" | "16"
<prof>     ::= "3" | "4" | "5"
<course>   ::= "101" | "102" | "103" | "104" | "105"
<grade>    ::= "0" | "20" | "21" | "-1" | "10" | "'NaN'"
<digit>    ::= "0" | "1" | "2" | "3" | "4" | "5" | "6" | "7" | "8" | "9"

where len(str(<start>)) <= 170
