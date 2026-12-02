-- Run with psql -X -v ON_ERROR_STOP=1 as the bootstrap PostgreSQL role.
-- The same read-only queries can inspect a fresh cluster and a project database.
\pset null '(null)'
\echo Server identity
SELECT current_database() AS database, current_user AS inspecting_role,
       current_setting('server_version') AS server_version;

\echo Configuration
SELECT name, CASE WHEN setting = '' THEN '(empty)' ELSE setting END AS setting, source
FROM pg_settings
WHERE name IN ('hba_file', 'listen_addresses', 'port', 'ssl', 'password_encryption',
               'shared_preload_libraries', 'log_connections', 'log_disconnections',
               'log_statement', 'log_destination', 'logging_collector')
ORDER BY name;

\echo Authentication rules in file order
SELECT line_number, type, database, user_name, address, netmask, auth_method, error
FROM pg_hba_file_rules
ORDER BY line_number;

\echo Role attributes and password expiry
SELECT rolname, rolcanlogin, rolsuper, rolcreaterole, rolcreatedb, rolbypassrls, rolvaliduntil
FROM pg_roles
WHERE rolname IN ('postgres', 'student1', 'prof1', 'admin1', 'auditor1')
ORDER BY rolname;

\echo Database and public schema privileges
SELECT datname, datdba::regrole AS owner, datacl
FROM pg_database
WHERE datname = current_database();
SELECT nspname, nspowner::regrole AS owner, nspacl
FROM pg_namespace
WHERE nspname = 'public';

SELECT (to_regclass('public.audit_log') IS NOT NULL) AS has_project_schema \gset
\if :has_project_schema
\echo Project table ownership and row-level security
SELECT relname, relowner::regrole AS owner, relrowsecurity, relforcerowsecurity
FROM pg_class
WHERE relnamespace = 'public'::regnamespace
  AND relname IN ('users', 'courses', 'enrollments', 'grades', 'audit_log')
ORDER BY relname;

\echo Design differences
SELECT has_column_privilege('professor_role', 'public.users', 'db_username', 'SELECT')
           AS professor_can_read_login_column,
       has_table_privilege('admin_role', 'public.grades', 'SELECT')
           AS admin_can_select_grades,
       has_table_privilege('admin_role', 'public.users', 'DELETE')
           AS admin_can_delete_users,
       has_table_privilege('admin_role', 'public.courses', 'TRIGGER')
           AS admin_can_create_course_triggers;

\echo Audit trigger and grade payload observations
SELECT pg_get_userbyid(proowner) AS trigger_function_owner, prosecdef AS security_definer
FROM pg_proc
WHERE oid = 'public.audit_sensitive_change()'::regprocedure;
SELECT action, db_username, count(*) AS entries,
       count(*) FILTER (WHERE crypto.decrypt_audit(record_key)::jsonb ? 'grade_value') AS with_grade_value
FROM public.audit_log
WHERE table_name = 'grades'
GROUP BY action, db_username
ORDER BY action, db_username;
\endif
