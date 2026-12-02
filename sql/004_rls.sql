-- Enable RLS and least-privilege grants.
-- Policy definitions are dropped first so this file can be re-applied safely.
DROP POLICY IF EXISTS users_student_select ON users;
DROP POLICY IF EXISTS users_student_update ON users;
DROP POLICY IF EXISTS users_professor_select ON users;
DROP POLICY IF EXISTS users_admin_all ON users;
DROP POLICY IF EXISTS courses_student_select ON courses;
DROP POLICY IF EXISTS courses_professor_select ON courses;
DROP POLICY IF EXISTS courses_admin_all ON courses;
DROP POLICY IF EXISTS enrollments_student_select ON enrollments;
DROP POLICY IF EXISTS enrollments_student_insert ON enrollments;
DROP POLICY IF EXISTS enrollments_student_delete ON enrollments;
DROP POLICY IF EXISTS enrollments_professor_select ON enrollments;
DROP POLICY IF EXISTS enrollments_admin_all ON enrollments;
DROP POLICY IF EXISTS grades_student_select ON grades;
DROP POLICY IF EXISTS grades_professor_select ON grades;
DROP POLICY IF EXISTS grades_professor_insert ON grades;
DROP POLICY IF EXISTS grades_professor_update ON grades;
DROP POLICY IF EXISTS audit_auditor_select ON audit_log;
DROP POLICY IF EXISTS audit_auditor_update ON audit_log;

CREATE OR REPLACE FUNCTION current_app_user_id()
RETURNS integer LANGUAGE sql STABLE SECURITY DEFINER
SET search_path = pg_catalog, public AS $$
    SELECT user_id FROM public.users
    WHERE db_username = session_user AND account_status = 'active'
$$;

CREATE OR REPLACE FUNCTION professor_teaches_course(p_course_id integer)
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER
SET search_path = pg_catalog, public AS $$
    SELECT EXISTS (
        SELECT 1 FROM courses c
        WHERE c.course_id=p_course_id
          AND c.professor_id=current_app_user_id()
    )
$$;

CREATE OR REPLACE FUNCTION professor_teaches_student(p_student_id integer)
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER
SET search_path = pg_catalog, public AS $$
    SELECT EXISTS (
        SELECT 1 FROM enrollments e JOIN courses c ON c.course_id=e.course_id
        WHERE e.student_id=p_student_id
          AND c.professor_id=current_app_user_id()
    )
$$;

ALTER TABLE users ENABLE ROW LEVEL SECURITY;
ALTER TABLE users FORCE ROW LEVEL SECURITY;
ALTER TABLE courses ENABLE ROW LEVEL SECURITY;
ALTER TABLE courses FORCE ROW LEVEL SECURITY;
ALTER TABLE enrollments ENABLE ROW LEVEL SECURITY;
ALTER TABLE enrollments FORCE ROW LEVEL SECURITY;
ALTER TABLE grades ENABLE ROW LEVEL SECURITY;
ALTER TABLE grades FORCE ROW LEVEL SECURITY;
ALTER TABLE audit_log ENABLE ROW LEVEL SECURITY;
ALTER TABLE audit_log FORCE ROW LEVEL SECURITY;

-- USERS: student own row, professor assigned-course students, admin all.
CREATE POLICY users_student_select ON users FOR SELECT TO student_role
USING (user_id=current_app_user_id());
CREATE POLICY users_student_update ON users FOR UPDATE TO student_role
USING (user_id=current_app_user_id())
WITH CHECK (user_id=current_app_user_id());
CREATE POLICY users_professor_select ON users FOR SELECT TO professor_role
USING (role='student' AND professor_teaches_student(users.user_id));
CREATE POLICY users_admin_all ON users FOR ALL TO admin_role USING (true) WITH CHECK (true);

-- COURSES
CREATE POLICY courses_student_select ON courses FOR SELECT TO student_role
USING (current_app_user_id() IS NOT NULL);
CREATE POLICY courses_professor_select ON courses FOR SELECT TO professor_role
USING (professor_id=current_app_user_id());
CREATE POLICY courses_admin_all ON courses FOR ALL TO admin_role USING (true) WITH CHECK (true);

-- ENROLLMENTS
CREATE POLICY enrollments_student_select ON enrollments FOR SELECT TO student_role
USING (student_id=current_app_user_id());
CREATE POLICY enrollments_student_insert ON enrollments FOR INSERT TO student_role
WITH CHECK (student_id=current_app_user_id());
CREATE POLICY enrollments_student_delete ON enrollments FOR DELETE TO student_role
USING (student_id=current_app_user_id()
       AND NOT EXISTS (SELECT 1 FROM grades g WHERE g.student_id=enrollments.student_id AND g.course_id=enrollments.course_id));
CREATE POLICY enrollments_professor_select ON enrollments FOR SELECT TO professor_role
USING (professor_teaches_course(course_id));
CREATE POLICY enrollments_admin_all ON enrollments FOR ALL TO admin_role USING (true) WITH CHECK (true);

-- GRADES: no admin privilege; professor only assigned courses; student select own.
CREATE POLICY grades_student_select ON grades FOR SELECT TO student_role
USING (student_id=current_app_user_id());
CREATE POLICY grades_professor_select ON grades FOR SELECT TO professor_role
USING (professor_teaches_course(course_id));
CREATE POLICY grades_professor_insert ON grades FOR INSERT TO professor_role
WITH CHECK (
 professor_teaches_course(course_id)
 AND graded_by=current_app_user_id()
 AND EXISTS (SELECT 1 FROM enrollments e WHERE e.student_id=grades.student_id AND e.course_id=grades.course_id)
);
CREATE POLICY grades_professor_update ON grades FOR UPDATE TO professor_role
USING (professor_teaches_course(course_id))
WITH CHECK (
 professor_teaches_course(course_id)
 AND graded_by=current_app_user_id()
 AND EXISTS (
   SELECT 1 FROM enrollments e
   WHERE e.student_id=grades.student_id AND e.course_id=grades.course_id
 )
);

-- AUDIT LOG: auditor reads and only updates reviewed; no one can insert/delete directly.
CREATE POLICY audit_auditor_select ON audit_log FOR SELECT TO auditor_role USING (true);
CREATE POLICY audit_auditor_update ON audit_log FOR UPDATE TO auditor_role
USING (true)
WITH CHECK (true);

-- Grants: table privileges intentionally exclude rows/properties outside the matrix.
GRANT SELECT (user_id, db_username, full_name, email, phone, role) ON users TO student_role;
GRANT UPDATE (full_name, email, phone) ON users TO student_role;
GRANT SELECT ON users TO professor_role;
REVOKE ALL ON users FROM admin_role;
GRANT SELECT, INSERT, UPDATE, DELETE ON users TO admin_role;

GRANT SELECT ON courses TO student_role, professor_role;
REVOKE ALL ON courses FROM admin_role;
GRANT SELECT, INSERT, UPDATE, DELETE ON courses TO admin_role;

GRANT SELECT, INSERT, DELETE ON enrollments TO student_role;
GRANT SELECT ON enrollments TO professor_role;
REVOKE ALL ON enrollments FROM admin_role;
GRANT SELECT, INSERT, UPDATE, DELETE ON enrollments TO admin_role;

GRANT SELECT ON grades TO student_role;
GRANT SELECT ON grades TO professor_role;
REVOKE INSERT, UPDATE ON grades FROM professor_role;
GRANT INSERT (student_id, course_id, grade_value, graded_by) ON grades TO professor_role;
GRANT UPDATE (grade_value) ON grades TO professor_role;

GRANT SELECT, UPDATE (reviewed) ON audit_log TO auditor_role;
GRANT SELECT ON student_directory TO professor_role;

GRANT USAGE, SELECT ON SEQUENCE audit_log_log_id_seq TO auditor_role;

-- Column encryption: decryption is granted per purpose. Students, professors (through
-- student_directory: function privileges are checked against the caller) and administrators can
-- decrypt contact data in rows that RLS already lets them read. Only the auditor can
-- decrypt audit snapshots. Nobody except the superuser can call crypto.read_key().
REVOKE ALL ON SCHEMA crypto FROM PUBLIC;
REVOKE ALL ON ALL FUNCTIONS IN SCHEMA crypto FROM PUBLIC;
GRANT USAGE ON SCHEMA crypto TO student_role, professor_role, admin_role, auditor_role;
GRANT EXECUTE ON FUNCTION crypto.decrypt_pii(text) TO student_role, professor_role, admin_role;
GRANT EXECUTE ON FUNCTION crypto.decrypt_audit(text) TO auditor_role;
