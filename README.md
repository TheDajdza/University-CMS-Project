# University-CMS-Project

PostgreSQL-based secure university course management system. It implements role-based access control, PostgreSQL row-level security, role-aware integrity constraints, audit logging, and backup/restore scripts.

Team members:
- Adin Dajdzic — 025639642C
- Vlad Steopoaie — 0256389043
- Ganna Ghalwash — 0256396129
- Oumaima Miah — 0256392808

## Start the database

```bash
docker compose up -d
```

On first startup, Docker executes `sql/001_schema.sql`, `sql/002_roles.sql`, `sql/003_seed.sql`, and `sql/004_rls.sql` in lexical order. The role setup is idempotent and can be reapplied. For deployment, replace the demonstration passwords in `sql/002_roles.sql` or use PostgreSQL secret management before exposing the database.

Reset the database to reinstall everything:

```bash
docker compose down -v && docker compose up -d
```

## Demonstration accounts

| Login | Password | Role |
|---|---|---|
| `student1` | `student1_password` | Student |
| `student2` | `student2_password` | Student |
| `prof1` | `prof1_password` | Professor |
| `prof2` | `prof2_password` | Professor |
| `admin1` | `admin1_password` | Administrator |
| `auditor1` | `auditor1_password` | Auditor |

These passwords are demonstration credentials only and must be replaced in deployment.

## Access-control test

```bash
chmod +x scripts/test_access_control.sh
./scripts/test_access_control.sh
```

The test demonstrates that a student is restricted to their own rows, a professor cannot modify another professor's course, and an administrator has no grade privileges.

## Backup and restore

Create a custom-format PostgreSQL backup:

```bash
chmod +x scripts/backup.sh scripts/restore.sh
./scripts/backup.sh
```

Backups are written into `backups/`. To verify recovery, restore a file into a separate `university_cms_restore` database:

```bash
./scripts/restore.sh backups/university_cms_TIMESTAMP.dump
```

Replace `TIMESTAMP` with the actual generated timestamp.

## Implementation notes

- `users.db_username` maps a PostgreSQL login to a database identity using `current_user` in RLS policies.
- Composite foreign keys in `courses`, `enrollments`, and `grades` prevent wrong-role references.
- Sensitive operations are written to `audit_log` by trigger functions. The auditor role can read the log and mark entries reviewed only.
- The `student_directory` view lets professors see student identity fields only for students in their assigned courses.
