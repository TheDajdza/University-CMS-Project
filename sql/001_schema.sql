-- University CMS database schema
CREATE EXTENSION IF NOT EXISTS pgcrypto;

-- ---------------------------------------------------------------------------
-- Column encryption (pgcrypto, OpenPGP symmetric AES-256)
--
-- Keys are never stored in the database or in dumps. They are Docker secrets
-- mounted at /run/secrets/ and read on demand by SECURITY DEFINER functions owned
-- by the superuser. Two keys separate duties:
--   pgcrypto_pii_key   personal contact data (users.phone)
--   pgcrypto_audit_key audit-log row snapshots (audit_log.record_key)
-- Ciphertext is stored ASCII-armoured in the existing text columns.
-- ---------------------------------------------------------------------------
CREATE SCHEMA IF NOT EXISTS crypto;
REVOKE ALL ON SCHEMA crypto FROM PUBLIC;

CREATE OR REPLACE FUNCTION crypto.read_key(p_name text)
RETURNS text LANGUAGE plpgsql STABLE SECURITY DEFINER
SET search_path = pg_catalog AS $$
DECLARE k text;
BEGIN
    IF p_name NOT IN ('pgcrypto_pii_key', 'pgcrypto_audit_key') THEN
        RAISE EXCEPTION 'unknown encryption key %', p_name;
    END IF;
    k := btrim(pg_read_file('/run/secrets/' || p_name), E' \t\r\n');
    IF length(k) < 32 THEN
        RAISE EXCEPTION 'encryption key % is missing or shorter than 32 characters', p_name;
    END IF;
    RETURN k;
END;
$$;

CREATE OR REPLACE FUNCTION crypto.is_encrypted(p text)
RETURNS boolean LANGUAGE sql IMMUTABLE
SET search_path = pg_catalog AS $$
    SELECT p LIKE '-----BEGIN PGP MESSAGE-----%'
$$;

CREATE OR REPLACE FUNCTION crypto.encrypt_pii(p text)
RETURNS text LANGUAGE sql VOLATILE SECURITY DEFINER
SET search_path = pg_catalog, public AS $$
    SELECT CASE WHEN p IS NULL THEN NULL
           ELSE armor(pgp_sym_encrypt(p, crypto.read_key('pgcrypto_pii_key'), 'cipher-algo=aes256'))
           END
$$;

CREATE OR REPLACE FUNCTION crypto.decrypt_pii(p text)
RETURNS text LANGUAGE sql STABLE SECURITY DEFINER
SET search_path = pg_catalog, public AS $$
    SELECT CASE WHEN p IS NULL THEN NULL
           ELSE pgp_sym_decrypt(dearmor(p), crypto.read_key('pgcrypto_pii_key'))
           END
$$;

CREATE OR REPLACE FUNCTION crypto.encrypt_audit(p text)
RETURNS text LANGUAGE sql VOLATILE SECURITY DEFINER
SET search_path = pg_catalog, public AS $$
    SELECT CASE WHEN p IS NULL THEN NULL
           ELSE armor(pgp_sym_encrypt(p, crypto.read_key('pgcrypto_audit_key'), 'cipher-algo=aes256'))
           END
$$;

CREATE OR REPLACE FUNCTION crypto.decrypt_audit(p text)
RETURNS text LANGUAGE sql STABLE SECURITY DEFINER
SET search_path = pg_catalog, public AS $$
    SELECT CASE WHEN p IS NULL THEN NULL
           ELSE pgp_sym_decrypt(dearmor(p), crypto.read_key('pgcrypto_audit_key'))
           END
$$;

-- Functions are executable by PUBLIC by default; only the grants in 004_rls.sql apply.
REVOKE ALL ON ALL FUNCTIONS IN SCHEMA crypto FROM PUBLIC;

CREATE TABLE IF NOT EXISTS users (
    user_id integer PRIMARY KEY,
    db_username text NOT NULL UNIQUE,
    full_name text NOT NULL,
    email text NOT NULL UNIQUE,
    phone text,  -- stored encrypted (see users_phone_encrypt_trg)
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
    record_key text,  -- encrypted JSON row snapshot (pgcrypto_audit_key)
    event_time timestamptz NOT NULL DEFAULT now(),
    reviewed boolean NOT NULL DEFAULT false
);

-- Encrypt phone numbers on every insert or update, whoever writes them.
CREATE OR REPLACE FUNCTION crypto.encrypt_users_phone()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER
SET search_path = pg_catalog, public AS $$
BEGIN
    IF NEW.phone IS NOT NULL AND NOT crypto.is_encrypted(NEW.phone) THEN
        NEW.phone := crypto.encrypt_pii(NEW.phone);
    END IF;
    RETURN NEW;
END;
$$;
REVOKE ALL ON FUNCTION crypto.encrypt_users_phone() FROM PUBLIC;

DROP TRIGGER IF EXISTS users_phone_encrypt_trg ON users;
CREATE TRIGGER users_phone_encrypt_trg BEFORE INSERT OR UPDATE OF phone ON users
FOR EACH ROW EXECUTE FUNCTION crypto.encrypt_users_phone();

-- Audit trigger. session_user is the authenticated login; current_user would be the
-- function owner inside this SECURITY DEFINER function. Snapshots are encrypted.
CREATE OR REPLACE FUNCTION audit_sensitive_change()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER
SET search_path = pg_catalog, public AS $$
DECLARE key text;
BEGIN
    key := CASE WHEN TG_OP = 'DELETE' THEN row_to_json(OLD)::text ELSE row_to_json(NEW)::text END;
    INSERT INTO audit_log (db_username, action, table_name, record_key)
    VALUES (session_user, TG_OP, TG_TABLE_NAME, crypto.encrypt_audit(key));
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

-- Existing databases: encrypt phones and audit snapshots written before encryption existed.
UPDATE users SET phone = crypto.encrypt_pii(phone)
WHERE phone IS NOT NULL AND NOT crypto.is_encrypted(phone);
UPDATE audit_log SET record_key = crypto.encrypt_audit(record_key)
WHERE record_key IS NOT NULL AND NOT crypto.is_encrypted(record_key);

-- Professors see decrypted contact details only for students in their own courses.
CREATE OR REPLACE VIEW student_directory AS
SELECT DISTINCT u.user_id, u.full_name, u.email, crypto.decrypt_pii(u.phone) AS phone
FROM users u
JOIN enrollments e ON e.student_id = u.user_id
JOIN courses c ON c.course_id = e.course_id
WHERE u.role = 'student'
  AND c.professor_id = (
      SELECT x.user_id FROM users x
      WHERE x.db_username = current_user AND x.role = 'professor'
  );
