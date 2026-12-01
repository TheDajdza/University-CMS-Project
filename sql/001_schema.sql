-- University CMS database schema
CREATE EXTENSION IF NOT EXISTS pgcrypto;

CREATE TABLE IF NOT EXISTS users (
    user_id integer PRIMARY KEY,
    db_username text NOT NULL UNIQUE,
    full_name text NOT NULL,
    email text NOT NULL UNIQUE,
    phone text,
    role text NOT NULL CHECK (role IN ('student', 'professor', 'admin', 'auditor')),
    UNIQUE (user_id, role)
);

CREATE TABLE IF NOT EXISTS courses (
    course_id integer PRIMARY KEY,
    course_code text NOT NULL UNIQUE,
    title text NOT NULL,
    professor_id integer NOT NULL,
    professor_role text NOT NULL DEFAULT 'professor' CHECK (professor_role = 'professor'),
    FOREIGN KEY (professor_id, professor_role) REFERENCES users (user_id, role)
);

CREATE TABLE IF NOT EXISTS enrollments (
    student_id integer NOT NULL,
    course_id integer NOT NULL,
    student_role text NOT NULL DEFAULT 'student' CHECK (student_role = 'student'),
    status text NOT NULL DEFAULT 'active' CHECK (status IN ('active', 'dropped', 'completed')),
    PRIMARY KEY (student_id, course_id),
    FOREIGN KEY (student_id, student_role) REFERENCES users (user_id, role),
    FOREIGN KEY (course_id) REFERENCES courses (course_id)
);

CREATE TABLE IF NOT EXISTS grades (
    student_id integer NOT NULL,
    course_id integer NOT NULL,
    grade_value numeric(5,2) NOT NULL CHECK (grade_value >= 0 AND grade_value <= 20),
    graded_by integer NOT NULL,
    graded_by_role text NOT NULL DEFAULT 'professor' CHECK (graded_by_role = 'professor'),
    graded_at timestamptz NOT NULL DEFAULT now(),
    PRIMARY KEY (student_id, course_id),
    FOREIGN KEY (student_id, course_id) REFERENCES enrollments (student_id, course_id),
    FOREIGN KEY (graded_by, graded_by_role) REFERENCES users (user_id, role)
);

CREATE TABLE IF NOT EXISTS audit_log (
    log_id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    db_username text NOT NULL,
    action text NOT NULL,
    table_name text NOT NULL,
    record_key text,
    event_time timestamptz NOT NULL DEFAULT now(),
    reviewed boolean NOT NULL DEFAULT false
);

CREATE OR REPLACE FUNCTION audit_sensitive_change()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER
SET search_path = pg_catalog, public AS $$
DECLARE key text;
BEGIN
    key := CASE WHEN TG_OP = 'DELETE' THEN row_to_json(OLD)::text ELSE row_to_json(NEW)::text END;
    INSERT INTO audit_log (db_username, action, table_name, record_key)
    VALUES (current_user, TG_OP, TG_TABLE_NAME, key);
    RETURN COALESCE(NEW, OLD);
END;
$$;

DROP TRIGGER IF EXISTS users_audit_trg ON users;
CREATE TRIGGER users_audit_trg AFTER INSERT OR UPDATE OR DELETE ON users
FOR EACH ROW EXECUTE FUNCTION audit_sensitive_change();
DROP TRIGGER IF EXISTS courses_audit_trg ON courses;
CREATE TRIGGER courses_audit_trg AFTER INSERT OR UPDATE OR DELETE ON courses
FOR EACH ROW EXECUTE FUNCTION audit_sensitive_change();
DROP TRIGGER IF EXISTS enrollments_audit_trg ON enrollments;
CREATE TRIGGER enrollments_audit_trg AFTER INSERT OR UPDATE OR DELETE ON enrollments
FOR EACH ROW EXECUTE FUNCTION audit_sensitive_change();
DROP TRIGGER IF EXISTS grades_audit_trg ON grades;
CREATE TRIGGER grades_audit_trg AFTER INSERT OR UPDATE OR DELETE ON grades
FOR EACH ROW EXECUTE FUNCTION audit_sensitive_change();

CREATE OR REPLACE VIEW student_directory AS
SELECT DISTINCT u.user_id, u.full_name, u.email, u.phone
FROM users u
JOIN enrollments e ON e.student_id = u.user_id
JOIN courses c ON c.course_id = e.course_id
WHERE u.role = 'student'
  AND c.professor_id = (
      SELECT x.user_id FROM users x
      WHERE x.db_username = current_user AND x.role = 'professor'
  );
