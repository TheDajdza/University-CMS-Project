-- Idempotent group roles and demonstration login users.
-- For a deployment, replace the PASSWORD values or run sql/002_roles.sh
-- with password environment variables.

DO $$
BEGIN
  IF NOT EXISTS (SELECT FROM pg_roles WHERE rolname = 'student_role') THEN
    CREATE ROLE student_role NOLOGIN;
  END IF;
  IF NOT EXISTS (SELECT FROM pg_roles WHERE rolname = 'professor_role') THEN
    CREATE ROLE professor_role NOLOGIN;
  END IF;
  IF NOT EXISTS (SELECT FROM pg_roles WHERE rolname = 'admin_role') THEN
    CREATE ROLE admin_role NOLOGIN;
  END IF;
  IF NOT EXISTS (SELECT FROM pg_roles WHERE rolname = 'auditor_role') THEN
    CREATE ROLE auditor_role NOLOGIN;
  END IF;
END
$$;

DO $$
BEGIN
  IF NOT EXISTS (SELECT FROM pg_roles WHERE rolname = 'student1') THEN
    CREATE ROLE student1 LOGIN PASSWORD 'student1_password';
  ELSE
    ALTER ROLE student1 LOGIN PASSWORD 'student1_password';
  END IF;
  IF NOT EXISTS (SELECT FROM pg_roles WHERE rolname = 'student2') THEN
    CREATE ROLE student2 LOGIN PASSWORD 'student2_password';
  ELSE
    ALTER ROLE student2 LOGIN PASSWORD 'student2_password';
  END IF;
  IF NOT EXISTS (SELECT FROM pg_roles WHERE rolname = 'prof1') THEN
    CREATE ROLE prof1 LOGIN PASSWORD 'prof1_password';
  ELSE
    ALTER ROLE prof1 LOGIN PASSWORD 'prof1_password';
  END IF;
  IF NOT EXISTS (SELECT FROM pg_roles WHERE rolname = 'prof2') THEN
    CREATE ROLE prof2 LOGIN PASSWORD 'prof2_password';
  ELSE
    ALTER ROLE prof2 LOGIN PASSWORD 'prof2_password';
  END IF;
  IF NOT EXISTS (SELECT FROM pg_roles WHERE rolname = 'prof3') THEN
    CREATE ROLE prof3 LOGIN PASSWORD 'prof3_password';
  ELSE
    ALTER ROLE prof3 LOGIN PASSWORD 'prof3_password';
  END IF;
  IF NOT EXISTS (SELECT FROM pg_roles WHERE rolname = 'admin1') THEN
    CREATE ROLE admin1 LOGIN PASSWORD 'admin1_password';
  ELSE
    ALTER ROLE admin1 LOGIN PASSWORD 'admin1_password';
  END IF;
  IF NOT EXISTS (SELECT FROM pg_roles WHERE rolname = 'admin2') THEN
    CREATE ROLE admin2 LOGIN PASSWORD 'admin2_password';
  ELSE
    ALTER ROLE admin2 LOGIN PASSWORD 'admin2_password';
  END IF;
  IF NOT EXISTS (SELECT FROM pg_roles WHERE rolname = 'auditor1') THEN
    CREATE ROLE auditor1 LOGIN PASSWORD 'auditor1_password';
  ELSE
    ALTER ROLE auditor1 LOGIN PASSWORD 'auditor1_password';
  END IF;
END
$$;

GRANT student_role TO student1;
GRANT student_role TO student2;
GRANT professor_role TO prof1;
GRANT professor_role TO prof2;
GRANT professor_role TO prof3;
GRANT admin_role TO admin1;
GRANT admin_role TO admin2;
GRANT auditor_role TO auditor1;

REVOKE ALL ON DATABASE university_cms FROM PUBLIC;
GRANT CONNECT ON DATABASE university_cms TO student_role, professor_role, admin_role, auditor_role;
REVOKE ALL ON SCHEMA public FROM PUBLIC;
GRANT USAGE ON SCHEMA public TO student_role, professor_role, admin_role, auditor_role;
REVOKE ALL ON ALL TABLES IN SCHEMA public FROM PUBLIC;
REVOKE ALL ON ALL SEQUENCES IN SCHEMA public FROM PUBLIC;
