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

**Diagram of users, objects and actions.** The access diagram shows each role's permitted tables, the sensitivity of data and actions, and threats at the connection, superuser, and storage boundaries. The entity relationship diagram shows how the records are linked in the implemented schema. [Original Part 1 design](Instructions/Database_Project.pdf) · [Figure 1. Database access](diagrams/database_access_diagram.svg) · [Figure 2. Entity relationships](diagrams/entity_relationship_diagram.svg)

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

We used the design and the default configuration review to identify threats. The assessment covers cross-student grade access, cross-course grade changes, administrator misuse, SQL injection in an application, network interception, stolen backups, weak credentials, privileged insiders, and audit disclosure or misattribution. The Docker suite verifies that the audit log attributes a grade change by `prof1` to that login. Auditors can read grade values in stored row snapshots, which are encrypted with a key only the auditor role can use. [Full data and action classification and threat assessment](evidence/design_and_threats.md) · [Access-control test output](evidence/logs/access_control_tests.txt)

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

From the repository root, generate the secrets (passwords, encryption keys and TLS certificates), then build and start the database. The secrets are written to `secrets/` and `tls/`, which git ignores.

```bash
bash scripts/setup_secrets.sh
docker compose up -d --build
```

Docker applies the [four SQL files](sql/README.md) in filename order when the database volume is empty. For a database initialized before the cancellation and graduation changes, apply the schema and RLS together from the repository root. This preserves existing records and defaults existing courses to open and accounts to active.

```bash
cat sql/001_schema.sql sql/004_rls.sql |
  docker compose exec -T postgres sh -c 'PGPASSWORD="$(cat /run/secrets/postgres_password)" \
    exec psql -X -v ON_ERROR_STOP=1 -U postgres -d university_cms --single-transaction --file=-'
```

The superuser password is read from the Docker secret inside the container. Phone numbers and audit snapshots stored before encryption was added are encrypted in the same transaction.

To reinitialize a disposable demo database from the seed data, run `docker compose down -v` and then `docker compose up -d`. Removing the volume deletes the current database contents.

The server accepts network connections only over TLS. Connect from the host with the project CA:

```bash
psql "host=localhost dbname=university_cms user=student1 sslmode=verify-full sslrootcert=tls/ca.crt"
```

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

We identified grades, personal information, audit snapshots, and backups as data that requires protection, and encrypt it at each layer.

- **In transit.** TLS 1.3 is required. [`pg_hba.conf`](docker/pg_hba.conf) accepts TCP only as `hostssl` and rejects every plaintext connection. The superuser cannot log in over the network, and the port is bound to `127.0.0.1`.
- **Columns.** `pgcrypto` encrypts phone numbers and audit-log row snapshots with AES-256 in triggers, using two separate keys. The keys are Docker secrets, never stored in the database or its dumps. Only the auditor can decrypt audit snapshots. Grades stay in a `numeric` column protected by RLS; the design document explains why.
- **Passwords and backups.** Password verifiers use SCRAM-SHA-256, including on the local socket. Archived WAL is encrypted with GnuPG AES-256.
- **Volume.** Volume encryption is a host setting (BitLocker, Device encryption or LUKS); the procedure is documented.

[Encryption and key management](evidence/encryption_and_backup.md#6-encryption) · [Schema and encryption functions](sql/001_schema.sql) · [Hardened configuration](evidence/logs/hardened_config.txt) · [Sensitivity analysis](evidence/design_and_threats.md#stored-data-sensitivity)

### 7 Testing

Run the suite against a seeded demo database. It covers student, professor, administrator, and auditor access, including rejected enrollments in cancelled courses and blocked student access after graduation. The lifecycle tests also verify that professors retain access to the academic records and roll back the test changes.

Six suites run against a real container. Every application login connects over TLS with a SCRAM password, and every check states its exact expected result. The recorded run on a freshly initialised database passed **142 of 142 checks**.

| Suite | Checks | Covers |
|---|---|---|
| `test_access_control.sh` | 30 | RBAC and RLS for every actor, plus the course-cancellation and graduation lifecycle (`test_lifecycle.sql`) |
| `test_security.sh` | 55 | TLS and plaintext rejection, authentication failures, privilege escalation and policy bypass, SQL injection, column encryption and key isolation, encrypted backups and WAL |
| `test_restore.sh` | 5 | Restores the newest encrypted dump into `university_cms_restore` and compares a fingerprint of the data, policies, grants and triggers |
| `test_restore.sh --destructive` | 7 | Drops the live demo database, recovers it, compares the fingerprint and reruns the access suite |
| `test_pitr.sh` | 6 | Point-in-time recovery to just before a simulated grade-tampering incident |
| `test_web.sh` | 39 | Demo web interface: real logins per role, allowed and denied actions through the forms, cancelling and reopening a course, graduating and reactivating a student, injection in the search box, CSRF and security headers |

```bash
bash scripts/test_access_control.sh
bash scripts/test_security.sh
bash scripts/test_restore.sh
bash scripts/test_pitr.sh
bash scripts/test_web.sh
```

**Fuzzing demo.** [`test_fuzz.sh`](scripts/test_fuzz.sh) generates hostile inputs from two grammars in [`fuzz/`](fuzz/) with [Fandango](https://fandango-fuzzer.github.io/), sends them to the website as `student1` and checks 10 selected rules. It runs on a disposable copy of the stack, never on the demo database. In the recorded run 9 rules held and 1 broke; see the [evidence](evidence/encryption_and_backup.md#fuzzing-demo).

```bash
python -m pip install fandango-fuzzer     # once
bash scripts/test_fuzz.sh                 # about 2 minutes
```

On Windows, use Git Bash (in PowerShell, `bash` may open WSL): `& "C:\Program Files\Git\bin\bash.exe" scripts/test_fuzz.sh`. The exit code is 1 while a rule fails.

[Access-control log](evidence/logs/access_control_tests.txt) · [Security log](evidence/logs/security_tests.txt) · [Restore drill](evidence/logs/restore_drill.txt) · [Disaster-recovery drill](evidence/logs/disaster_recovery_drill.txt) · [PITR log](evidence/logs/pitr_test.txt) · [Web smoke test](evidence/logs/web_smoke_test.txt) · [Fuzzing log](evidence/logs/fuzz_tests.txt)

### 8 Backup & Recovery

Four self-contained scripts in [`scripts/backup/`](scripts/backup/README.md) keep the backup cycle, run manually with no cron jobs. The yearly full backup is the long-term archive and is never deleted; the WAL archive tracks every change made since it. PostgreSQL 16 has no incremental base backups, so the daily differential is built from the archived WAL segments instead: each bundle contains every change since the newest full backup, and restoring a day's state means unpacking the newest full tar and replaying its WAL.

| Script | Frequency | Type | Output | Retention |
|---|---|---|---|---|
| `yearly_backup.sh` | Once a year | Full (whole cluster) | `backups/yearly/year_<year>.tar.gz` | Never deleted |
| `wal_backup.sh` | Any time | WAL tracking | Report of archived segments since the yearly backup | Archive never pruned |
| `weekly_backup.sh` | Once a week | Full (whole cluster) | `backups/weekly/week_<date>.tar.gz` | Newest 4 |
| `daily_backup.sh` | Once a day | Differential | `backups/daily/diff_<date>.tar` | Newest 7 |

```bash
bash scripts/backup/yearly_backup.sh   # run first: the archive the other scripts start from
bash scripts/backup/wal_backup.sh      # keeps track of changes since the yearly backup
bash scripts/backup/weekly_backup.sh   # weekly full backup
bash scripts/backup/daily_backup.sh    # daily differential backup
```

WAL is archived continuously and encrypted, with a segment forced at least every 5 minutes, so the data-loss window (RPO) is 5 minutes; the restore-time target (RTO) is under 1 hour. A restore needs the backup passphrase and both column-encryption keys, which must be kept separately from the backups. [`restore.sh`](scripts/restore.sh) restores a logical dump into a separate database and is used by the restore drill in the test suite; it also accepts the original unencrypted sample dump (`evidence/backups/university_cms_evidence.dump`), with a warning.

[Backup strategy and recovery procedures](evidence/encryption_and_backup.md#backup-strategy) · [WAL archiving](docker/archive_wal.sh) · [Backup scripts](scripts/backup/README.md)

## Presentation

In a real university portal, a student would sign in to add a course or check a grade, and the professor assigned to that course would enter or correct the mark. The database enforces the record boundaries described above. The design report explains the risks that would remain in that deployment and how they could be addressed. [Design and threats](evidence/design_and_threats.md#threat-assessment)

### Demo web interface

A small local web interface shows how a real user would interact with the database. It starts with the database and is available only on this machine.

```bash
docker compose up -d --build
```

Open <http://localhost:8080> and sign in with a demonstration account.

- **No database account of its own.** Each person signs in with their own PostgreSQL login, so PostgreSQL checks the password (SCRAM over TLS with `verify-full`). Every page and form then runs under that login. Grants and row-level security decide what is shown or allowed, not the web code.
- **One dashboard per role.**
  - Students see their grades, enrollments and the catalogue with each course's status, edit their contact details, and enroll in or drop courses.
  - Professors see the roster of their own courses and set grades.
  - Administrators manage teaching assignments and enrollments, cancel or reopen courses, and mark students as graduated.
  - The auditor reads the decrypted audit trail and marks entries as reviewed.
- **Built for the video.** Each dashboard has a "Try something you are not allowed to do" panel with one-click forbidden actions. A database-activity panel lists every statement with PostgreSQL's answer (rows affected, or the exact error). The parameterised course search can be tried with an injection payload, and an SQL console runs anything you type as the signed-in user.
- **Safeguards.** All form queries are parameterised. Forms carry CSRF tokens, the session cookie is `HttpOnly` and `SameSite=Strict`, a strict Content-Security-Policy is set, and the container runs as a non-root user.
- **Demo only.** The SQL console and the sign-in buttons that contain demo passwords are for demonstration and must not exist in a production application.

[Web application](web/app.py) · [Web smoke test](scripts/test_web.sh) · [Recorded web test](evidence/logs/web_smoke_test.txt)

A suggested video script for two users:
1. Sign in as `student1`. Show their own grades, then press "Give myself 20/20" (denied) and "Read everyone's grades" (only their own rows come back).
2. Sign in as `prof1` in a private window or a different browser (normal windows of one browser share the sign-in cookie). Set a DBS101 grade (allowed), try 25 (CHECK constraint) and try student 13 in course 103 (row-level security).
3. Sign in as `auditor1`. Both previous users' actions appear under their own names, with decrypted snapshots.
4. Optionally, sign in as `admin1`, cancel NET202 and mark Sam Student (`student2`) as graduated. `student1` then sees the course as cancelled and cannot enroll, and `student2` sees no records, while `prof1` still sees Sam in the roster. Reopen the course and reactivate the student afterwards.

- Use the DBMS choice, design diagram, risks, access control, encryption status, and test and recovery evidence for the 15-minute presentation. Every team member presents.
- Prepare the final slides and record interactions as two different users to demonstrate the access restrictions.

## Submission

Submit one ZIP per team on Moodle by **2 December 2026** with the presentation slides, video recording, and companion materials. Include the team members' names and student IDs. The source code, configuration, README, design report, diagrams, and evidence are in the repository. The final slides, video, and ZIP remain to be prepared. [Project instructions](Instructions/DBSec_Project_2026.pdf)
