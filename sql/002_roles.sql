-- Group roles and demonstration login users.
CREATE ROLE student_role NOLOGIN;
CREATE ROLE professor_role NOLOGIN;
CREATE ROLE admin_role NOLOGIN;
CREATE ROLE auditor_role NOLOGIN;

CREATE ROLE student1 LOGIN PASSWORD 'student1_password' IN ROLE student_role;
CREATE ROLE student2 LOGIN PASSWORD 'student2_password' IN ROLE student_role;
CREATE ROLE prof1 LOGIN PASSWORD 'prof1_password' IN ROLE professor_role;
CREATE ROLE prof2 LOGIN PASSWORD 'prof2_password' IN ROLE professor_role;
CREATE ROLE admin1 LOGIN PASSWORD 'admin1_password' IN ROLE admin_role;
CREATE ROLE auditor1 LOGIN PASSWORD 'auditor1_password' IN ROLE auditor_role;

REVOKE ALL ON DATABASE university_cms FROM PUBLIC;
GRANT CONNECT ON DATABASE university_cms TO student_role, professor_role, admin_role, auditor_role;
REVOKE ALL ON SCHEMA public FROM PUBLIC;
GRANT USAGE ON SCHEMA public TO student_role, professor_role, admin_role, auditor_role;
REVOKE ALL ON ALL TABLES IN SCHEMA public FROM PUBLIC;
REVOKE ALL ON ALL SEQUENCES IN SCHEMA public FROM PUBLIC;
