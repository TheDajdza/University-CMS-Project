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
| Routine | Course codes and titles, including catalogue reads |
| Confidential | Enrollment records and professor assignments, including scoped reads and ordinary enrollment changes |
| Restricted | Grades, user profiles, login mappings, and audit snapshots, including grade changes, teaching reassignments, and audit review |

We used the design and the default configuration review to identify threats. The assessment covers cross-student grade access, cross-course grade changes, administrator misuse, SQL injection in a future application, network interception, stolen backups, weak credentials, privileged insiders, and audit disclosure or misattribution. In Docker, a grade change made by `prof1` was recorded under `postgres`, and the audit entry retained the grade value. [Full data and action classification and threat assessment](evidence/design_and_threats.md) · [Docker audit evidence](evidence/logs/docker_baseline.txt)

### 4 Access Control

We implemented role-based access control using PostgreSQL group roles and grants. Row-level security (RLS) controls which records an actor can access. The `users.db_username` field maps logins to user records. The RLS identity helper uses `session_user`, and the student profile policies compare the login mapping with `current_user`.

| Actor and PostgreSQL role | Permitted actions |
|---|---|
| Student · `student_role` | Read the catalogue and their own profile, enrollments, and grades. Update their own name and contact details, enroll themselves, and drop their own ungraded enrollment. |
| Professor · `professor_role` | Read assigned courses, their enrollments, and the corresponding student profiles. Read, insert, and update grades for enrolled students in assigned courses. |
| Administrator · `admin_role` | Manage users, courses, professor assignments, and enrollments. Grade-table access is denied. |
| Auditor · `auditor_role` | Read audit events and update the `reviewed` flag. |

The `student_directory` view exposes selected fields for students in a professor's assigned courses. Professors also have a base-table grant that exposes full user rows within that scope. Administrators have broad privileges on the three tables they manage. These differences from the original design are documented in the threat assessment. [Roles](sql/002_roles.sql) · [Grants and policies](sql/004_rls.sql) · [Access-control report](evidence/access_control_report.tex)

### 5 Database Setup

We created a functional database with five tables: `users`, `courses`, `enrollments`, `grades`, and `audit_log`. Primary keys, unique constraints, role-aware foreign keys, and grade range checks enforce data integrity. Triggers record business-table inserts, updates, and deletes. The representative data includes 10 students, 3 professors, 2 administrators, 1 auditor, 5 courses, 13 enrollments, and 10 grades. [Schema](sql/001_schema.sql) · [Seed data](sql/003_seed.sql) · [Recorded sample counts](evidence/logs/seed_counts.txt)

From the repository root, start the database with Docker Compose.

```bash
docker compose up -d
```

Docker applies the [four SQL files](sql/README.txt) in filename order when the database volume is empty. To reinitialize a demo database from the seed data, run `docker compose down -v` and then `docker compose up -d`. Removing the volume deletes the current database contents.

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

**Testing.** We ran the access-control suite through Docker Compose. It verified that students are limited to their own records, professors can edit grades within their assigned courses, administrator grade access is denied, and the auditor can read entries and set the review flag.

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
