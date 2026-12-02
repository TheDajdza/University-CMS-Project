# University CMS Database Security Project

University of Luxembourg · Database Security

| Team member | Student ID |
|---|---|
| Adin Dajdzic | 025639642C |
| Vlad Steopoaie | 0256389043 |
| Ganna Ghalwash | 0256396129 |
| Oumaima Miah | 0256392808 |

[Project instructions](Instructions/DBSec_Project_2026.pdf) · [Original Part 1 design](Instructions/Database_Project.pdf) · [Evidence guide](evidence/README.md)

## Part 1

### 1 Scenario & DBMS Selection

**Purpose of the database.** The university course management system stores course information, enrollments, profiles, grades, and audit history. Students manage their own enrollments and view their grades. Professors record grades for their assigned courses. Administrators manage accounts, courses, and enrollments. Auditors review the record of sensitive database changes.

**Choice of DBMS.** We selected PostgreSQL 16, a free, open-source relational DBMS. Keys and constraints preserve the relationships between students, courses, enrollments, and grades. PostgreSQL roles, column privileges, and row-level security let us define which actions each actor can perform on specific rows.

**Diagram of users, objects and actions.** The access diagram shows each role's permitted tables, the sensitivity of data and actions, and threats at the connection, superuser, and storage boundaries. The entity relationship diagram shows how the records are linked in the implemented schema. [Original Part 1 design](Instructions/Database_Project.pdf) · [Figure 1. Database access](evidence/database_access_diagram.svg) · [Figure 2. Entity relationships](evidence/entity_relationship_diagram.svg)

## Part 2

### 2 Installation & Analysis

We performed a baseline installation with the default configuration using the official `postgres:16-alpine` image. We compared fresh PostgreSQL 16.16 containers before and after applying the project SQL.

- Both containers listened on all interfaces inside Docker. TLS and connection and disconnection logging were off. PostgreSQL used SCRAM-SHA-256 for password verifiers.
- The default `pg_hba.conf` contained local and loopback `trust` rules followed by a general SCRAM host rule. We reviewed the `postgres` superuser, password policy, and default `PUBLIC` privileges, then verified the project's revocations and role grants.

[Docker configuration evidence](evidence/logs/docker_baseline.txt) · [Inspection SQL](evidence/baseline_inspection.sql) · [Detailed configuration review](evidence/design_and_threats.md)

### 3 Design and Threats

We reworked the design to include the sensitivity of the stored data and of the actions actors can perform.

| Sensitivity | Stored data and actions |
|---|---|
| Routine | Course codes, titles, and status, including catalogue reads |
| Confidential | Enrollment records and professor assignments, including scoped reads and ordinary enrollment changes |
| Restricted | Grades, user profiles, login mappings, and audit snapshots, including grade changes, course cancellation, teaching reassignments, access deactivation, and audit review |

We used the design and the default configuration review to identify threats. The assessment covers cross-student grade access, cross-course grade changes, administrator misuse, SQL injection in a future application, network interception, stolen backups, weak credentials, privileged insiders, and audit disclosure or misattribution. The Docker suite verifies that the audit log attributes a grade change by `prof1` to that login. Auditors can read grade values in stored row snapshots. [Full data and action classification and threat assessment](evidence/design_and_threats.md) · [Access-control test output](evidence/logs/access_control_tests.txt)

### 4 Access Control

We use PostgreSQL group roles and grants for role-based access control. Student and professor row policies use an identity helper that resolves `session_user` to an active user record.

| Actor and PostgreSQL role | Permitted actions |
|---|---|
| Active student · `student_role` | Read the catalogue, including cancelled courses, and their own profile, enrollments, and grades. Update their own name and contact details, enroll themselves in open courses, and drop their own ungraded enrollment. |
| Graduated student · `student_role` | Student access to the catalogue, profile, enrollments, and grades is blocked. |
| Professor · `professor_role` | Read assigned courses, their enrollments, and the corresponding student profiles. Read grades and enter new grades for enrolled students in assigned courses. Update only the grade value on rows they graded in those courses. PostgreSQL refreshes the timestamp. |
| Administrator · `admin_role` | Manage users, courses, professor assignments, and enrollments. Cancel courses and deactivate student access at graduation. Delete users, courses, and enrollments where foreign keys permit. Grade-table access is denied. |
| Auditor · `auditor_role` | Read audit events and update the `reviewed` flag. |

The `student_directory` view exposes selected fields for students in a professor's assigned courses. Professors also have a base-table grant that exposes full user rows within that scope. Administrators have only `SELECT`, `INSERT`, `UPDATE`, and `DELETE` on users, courses, and enrollments. [Roles](sql/002_roles.sql) · [Grants and policies](sql/004_rls.sql) · [Access-control report](evidence/access_control_report.tex)

#### Course cancellation and graduation

The following examples use the demo records and run as a CMS administrator.

```sql
UPDATE courses SET status = 'cancelled' WHERE course_code = 'NET202';
UPDATE users SET account_status = 'graduated' WHERE db_username = 'student2' AND role = 'student';
```

- **Cancel a course.** The catalogue shows it as cancelled, and PostgreSQL rejects new enrollments from students and administrators. Existing enrollments and grades remain available through their normal permissions. A course can be hard-deleted when it has no enrollments.
- **Mark a student as graduated.** Student reads and writes are blocked once the transaction sees the status change. Academic history remains available to staff within their existing permissions. The database operator manages PostgreSQL logins and can end sessions if immediate disconnection is required.

### 5 Database Setup

We created a functional database with five tables: `users`, `courses`, `enrollments`, `grades`, and `audit_log`. Primary keys, unique constraints, role-aware foreign keys, and grade range checks enforce data integrity. Triggers record business-table inserts, updates, and deletes. The representative data includes 10 students, 3 professors, 2 administrators, 1 auditor, 5 courses, 13 enrollments, and 10 grades. [Schema](sql/001_schema.sql) · [Seed data](sql/003_seed.sql) · [Recorded sample counts](evidence/logs/seed_counts.txt)

From the repository root, start the database with Docker Compose.

```bash
docker compose up -d
```

Docker applies the [four SQL files](sql/README.txt) in filename order when the database volume is empty. For a database initialized before the cancellation and graduation changes, apply the schema and RLS together from the repository root. This preserves existing records and defaults existing courses to open and accounts to active.

```bash
cat sql/001_schema.sql sql/004_rls.sql |
  docker compose exec -T postgres psql -X -v ON_ERROR_STOP=1 \
    -U postgres -d university_cms --single-transaction --file=-
```

To reinitialize a disposable demo database from the seed data, run `docker compose down -v` and then `docker compose up -d`. Removing the volume deletes the current database contents.

| Demonstration login | Password | Role |
|---|---|---|
| `student1` | `student1_password` | Student |
| `student2` | `student2_password` | Student |
| `prof1` | `prof1_password` | Professor |
| `prof2` | `prof2_password` | Professor |
| `prof3` | `prof3_password` | Professor |
| `admin1` | `admin1_password` | Administrator |
| `admin2` | `admin2_password` | Administrator |
| `auditor1` | `auditor1_password` | Auditor |

These are local demonstration credentials. Replace them before deployment. [Role setup](sql/002_roles.sql)

### 6 Encryption

We identified grades, personal information, audit snapshots, and backups as data that requires protection. PostgreSQL stores password verifiers using SCRAM-SHA-256, and the schema enables the `pgcrypto` extension. [Sensitivity analysis](evidence/design_and_threats.md#stored-data-sensitivity) · [Docker configuration evidence](evidence/logs/docker_baseline.txt) · [Schema](sql/001_schema.sql)

**Remaining work.** Enable TLS for database connections, decide whether to use column encryption for sensitive records, and implement storage and backup encryption with documented key management.

### 7 Testing, Backup & Recovery

**Testing.** Run the suite against a seeded demo database. It covers student, professor, administrator, and auditor access, including rejected enrollments in cancelled courses and blocked student access after graduation. The lifecycle tests also verify that professors retain access to the academic records and roll back the test changes.

```bash
bash scripts/test_access_control.sh
```

[Test script](scripts/test_access_control.sh) · [Recorded access-control test output](evidence/logs/access_control_tests.txt)

**Backup and recovery.** The backup script creates a custom-format `pg_dump` archive in `backups/`. We restored a sample archive into the separate `university_cms_restore` database and verified that it contained all 10 grades.

```bash
bash scripts/backup.sh
bash scripts/restore.sh evidence/backups/university_cms_evidence.dump
docker compose exec -T postgres psql -U postgres -d university_cms_restore \
  -c 'SELECT count(*) FROM grades;'
```

The restore script copies its input into `backups/` and recreates `university_cms_restore`. To test a newly generated dump, pass a copy of the dump from outside `backups/`. [Backup script](scripts/backup.sh) · [Restore script](scripts/restore.sh) · [Restore evidence](evidence/logs/backup_restore.txt)

**Remaining work.** Define backup frequency, retention, recovery objectives, and whether to use WAL archiving or base backups. Extend the tests to cover authentication, plaintext rejection after TLS is enabled, and SQL injection if an application query interface is added. Verify key records in a full recovery exercise.

## Presentation

In a real university portal, a student would sign in to add a course or check a grade, and the professor assigned to that course would enter or correct the mark. The database enforces the record boundaries described above. The design report explains the risks that would remain in that deployment and how they could be addressed. [Design and threats](evidence/design_and_threats.md#threat-assessment)

- Use the DBMS choice, design diagram, risks, access control, encryption status, and test and recovery evidence for the 15-minute presentation. Every team member presents.
- Prepare the final slides and record interactions as two different users to demonstrate the access restrictions.

## Submission

Submit one ZIP per team on Moodle by **2 December 2026** with the presentation slides, video recording, and companion materials. Include the team members' names and student IDs. The source code, configuration, README, design report, diagrams, and evidence are in the repository. The final slides, video, and ZIP remain to be prepared. [Project instructions](Instructions/DBSec_Project_2026.pdf)
