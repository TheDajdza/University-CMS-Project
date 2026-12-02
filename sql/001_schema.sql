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

-- Backfill existing databases as well as fresh installations.
ALTER TABLE users ADD COLUMN IF NOT EXISTS account_status text NOT NULL DEFAULT 'active'
    CONSTRAINT users_account_status_check
    CHECK (account_status = 'active' OR (role = 'student' AND account_status = 'graduated'));
ALTER TABLE courses ADD COLUMN IF NOT EXISTS status text NOT NULL DEFAULT 'open'
    CONSTRAINT courses_status_check CHECK (status IN ('open', 'cancelled'));

CREATE TABLE IF NOT EXISTS enrollments (
    student_id integer NOT NULL,
    course_id integer NOT NULL,
    student_role text NOT NULL DEFAULT 'student' CHECK (student_role = 'student'),
    status text NOT NULL DEFAULT 'active' CHECK (status IN ('active', 'dropped', 'completed')),
    PRIMARY KEY (student_id, course_id),
    FOREIGN KEY (student_id, student_role) REFERENCES users (user_id, role),
    FOREIGN KEY (course_id) REFERENCES courses (course_id)
);

CREATE OR REPLACE FUNCTION require_open_course_for_enrollment()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER
SET search_path = pg_catalog, public AS $$
DECLARE course_status text;
BEGIN
    IF TG_OP = 'UPDATE' AND (NEW.student_id, NEW.course_id) = (OLD.student_id, OLD.course_id) THEN
        RETURN NULL;
    END IF;

    -- Serialize new enrollments with cancellation, including non-key course updates.
    SELECT status INTO course_status
    FROM public.courses WHERE course_id = NEW.course_id FOR SHARE;
    IF course_status = 'cancelled' THEN
        RAISE EXCEPTION 'Cannot enroll in cancelled course %', NEW.course_id
            USING ERRCODE = 'check_violation';
    END IF;
    RETURN NULL;
END;
$$;
REVOKE EXECUTE ON FUNCTION require_open_course_for_enrollment() FROM PUBLIC;

-- Check only changes that passed RLS and created a new student/course association.
DROP TRIGGER IF EXISTS enrollments_require_open_course ON enrollments;
CREATE TRIGGER enrollments_require_open_course
AFTER INSERT OR UPDATE OF student_id, course_id ON enrollments
FOR EACH ROW EXECUTE FUNCTION require_open_course_for_enrollment();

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

CREATE OR REPLACE FUNCTION refresh_graded_at()
RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
    NEW.graded_at := now();
    RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS grades_refresh_graded_at ON grades;
CREATE TRIGGER grades_refresh_graded_at BEFORE UPDATE ON grades
FOR EACH ROW EXECUTE FUNCTION refresh_graded_at();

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
    VALUES (session_user, TG_OP, TG_TABLE_NAME, key);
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
