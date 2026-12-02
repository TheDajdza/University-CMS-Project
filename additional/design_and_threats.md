# University CMS database design and threats

Part 2, sections 2 and 3 · University of Luxembourg · 1 December 2026

| Team member | Student ID |
|---|---|
| Adin Dajdzic | 025639642C |
| Vlad Steopoaie | 0256389043 |
| Ganna Ghalwash | 0256396129 |
| Oumaima Miah | 0256392808 |

The university CMS stores detailed academic records and supports course enrollment, grading, account administration, and audit review. The schema uses PostgreSQL 16 for relational integrity, transactions, column privileges, and row-level security (RLS). Separate grade rows allow students to read their own marks, professors to grade their assigned courses, and academic administrators to manage enrollments without access to the grade table. An enrollment can have zero or one grade. [Original Part 1 design](Database_Project_Part_1.pdf) · [Schema](../sql/001_schema.sql)

## 2 Installation and default configuration

This section records the baseline before hardening. The current Compose stack enforces TLS 1.3 through its own `pg_hba.conf`, requires SCRAM on the local socket, publishes the port on `127.0.0.1` only, and reads the superuser password from a Docker secret. [Hardened configuration](../evidence/logs/hardened_config.txt)

The Compose stack uses the official `postgres:16-alpine` image and initializes an empty volume with the four SQL files in lexical order. The Compose service publishes container port 5432 as host port 5432 and supplies `postgres` as the bootstrap login. [Compose configuration](../docker-compose.yml)

The original Docker inspection compared separate fresh PostgreSQL 16.16 containers with and without the project initialization SQL. Both used the Compose environment values, in-memory database storage, and no published ports. The historical output records the image digest, ordered HBA entries, role flags, schema ACLs, grants and audit behavior before access-control hardening. Both containers used `listen_addresses = *`, `ssl = off`, and `password_encryption = scram-sha-256`, with connection and disconnection logging off. [Docker baseline and project inspection](../evidence/logs/docker_baseline.txt)

A separate native PostgreSQL 16.14 run confirmed the role, schema, and audit observations. Its stock server used `listen_addresses = localhost`. [Native PostgreSQL inspection](../evidence/logs/native_baseline.txt)

| Setting or control | Fresh installation and project configuration | Security implication |
|---|---|---|
| `pg_hba.conf` | Both fresh containers had local socket and loopback `trust` entries, including local replication entries, followed by `host all all all scram-sha-256`. PostgreSQL uses the first matching rule. The Compose file supplies no HBA override. | In-container local connections can match `trust`. Other reachable clients can attempt SCRAM authentication. Use tightly scoped host rules and restrict access to the container and its Unix socket. [Docker inspection](../evidence/logs/docker_baseline.txt) · [PostgreSQL HBA rules](https://www.postgresql.org/docs/16/auth-pg-hba-conf.html) |
| TLS and network | The container listens on all interfaces and Compose publishes the port without a host IP restriction. The baseline uses `ssl = off`, and the default `host` rules permit TCP without TLS. | SCRAM authenticates a role. SQL queries and results still need transport protection. Enable TLS, restrict the network path, enforce `hostssl` rules, and verify the server certificate in clients. [Baseline output](../evidence/logs/default_config.txt) · [PostgreSQL TLS configuration](https://www.postgresql.org/docs/16/ssl-tcp.html) |
| `postgres` superuser | The bootstrap role owns the database and application objects. The Compose file provides a predictable demonstration password. `admin_role` is a separate group role with grants on business tables. | PostgreSQL superusers bypass grants and RLS, including forced RLS. Protect the bootstrap account and use named least-privilege accounts for normal work. [Role attributes](https://www.postgresql.org/docs/16/role-attributes.html) · [Row security](https://www.postgresql.org/docs/16/ddl-rowsecurity.html) |
| `PUBLIC` and the `public` schema | Fresh PostgreSQL 16 makes `pg_database_owner` the schema owner and gives `PUBLIC` schema `USAGE`. The project revokes `PUBLIC` privileges on the database, schema, tables and sequences, then grants the four project roles `CONNECT` and schema `USAGE`. PostgreSQL function `EXECUTE` defaults are separate and the project scripts contain no function-level revokes. | Review function privileges alongside schema and object grants. Schema `USAGE` permits object lookup subject to object-level privileges. [PostgreSQL schemas](https://www.postgresql.org/docs/16/ddl-schemas.html) · [PostgreSQL privileges](https://www.postgresql.org/docs/16/ddl-priv.html) · [Project role setup](../sql/002_roles.sql) |
| Logging | Connection and disconnection logging are off in the baseline. The project creates row-level audit triggers on successful business-table inserts, updates and deletes. The triggers run in the same transaction as the change and have no coverage of reads, login events, or rejected writes. | Collect connection and selected security events separately. Use controlled access and retention for logs containing identities, grade values, or other personal data. [Baseline output](../evidence/logs/default_config.txt) · [Logging parameters](https://www.postgresql.org/docs/16/runtime-config-logging.html) · [Trigger definitions](../sql/001_schema.sql) |
| Password policy | SCRAM governs storage of newly set PostgreSQL password verifiers. Compose and the login setup supply demonstration passwords. The role script sets no `VALID UNTIL` dates, and the repository configures no password-strength module. | Use distinct managed secrets, replace demonstration credentials before use with real records, and review expiry and rotation for service and human accounts. [Password authentication](https://www.postgresql.org/docs/16/auth-password.html) · [Password strength module](https://www.postgresql.org/docs/16/passwordcheck.html) · [Project role setup](../sql/002_roles.sql) |

### Reproducing the configuration inspection

The read-only query file captures server settings, ordered HBA entries, role flags, schema ACLs, and selected project grants and audit metadata. It omits passwords, verifiers, and individual audit payloads. From the repository root, against a running project service:

```sh
docker compose exec -T postgres sh -c 'PGPASSWORD="$(cat /run/secrets/postgres_password)" exec psql -X -v ON_ERROR_STOP=1 -U postgres -d university_cms' < additional/baseline_inspection.sql
```

For a stock-image comparison, run the same query against a fresh `postgres:16-alpine` container created with the Compose environment values and an empty volume, without the project initialization mount or a published port. The project's access-test script connects each application login over TLS with certificate verification and SCRAM. The lifecycle tests run as the superuser over the container socket and switch the session user. [Inspection SQL](baseline_inspection.sql) · [Access test script](../scripts/test_access_control.sh)

## 3 Design and threats

### Stored data sensitivity

**L1 Routine** covers catalogue data with low disclosure impact. **L2 Confidential** covers records whose disclosure or modification would expose university activity or disrupt course administration. **L3 Restricted** covers personal data, grade information, authorization data, and evidence whose disclosure or modification could materially harm a student or compromise the system.

| Object | Level | What drives the classification |
|---|---|---|
| `users` | L3 | Names, emails and phone numbers identify people. The role, account status, and `db_username` mapping influence which rows an authenticated database login can access. Role password verifiers live in PostgreSQL's role catalogue. |
| `courses` | L1 catalogue, L2 assignment | Course codes, titles, and open or cancelled status are routine catalogue data. Changing the status controls enrollment and is L3. The professor assignment links a course to a staff identity and controls who can read and write grades, which makes the assignment column L2 and assignment writes L3. |
| `enrollments` | L2 | Student, course and status together disclose an individual's academic participation. These records also establish which course memberships can receive a grade. |
| `grades` | L3 | A mark linked to a student, course, grader and timestamp exposes individual academic performance. Accurate grades are needed for academic decisions. |
| `audit_log` | L3 | `record_key` holds a full row snapshot, including personal data and grades when changes affect those tables. Actor, action and time support investigations and require integrity protection. An auditor's log access therefore includes historical grade values and personal data. |

The `student_directory` view exposes names and contact details for students in a professor's assigned courses and inherits L3. The current base-table grant also exposes all columns of those same `users` rows, including `db_username` and `role`. The Part 1 design specified a limited-column read. [Schema and directory view](../sql/001_schema.sql) · [RLS policies and grants](../sql/004_rls.sql)

### Sensitivity of database actions

The levels below reflect the highest confidentiality, integrity, or availability impact within the permitted scope. A dash indicates a CRUD action without a project grant. PostgreSQL table/column grants and RLS both apply. Primary and foreign keys can still block a granted operation.

| Actor and object | Read (SELECT) | Insert | Update | Delete |
|---|---|---|---|---|
| Active student · `users` | L3 own profile | — | L3 own name, email and phone | — |
| Active student · `courses` | L1 codes, titles and status, L2 assignment fields | — | — | — |
| Active student · `enrollments` | L2 own | L2 own in open courses | — | L2 own ungraded |
| Active student · `grades` | L3 own | — | — | — |
| Student · `audit_log` | — | — | — | — |
| Graduated student · all project tables | Blocked by RLS or grants | Blocked | Blocked | Blocked |
| Professor · `users` | L3 full rows for students in assigned courses | — | — | — |
| Professor · `courses` | L1 codes, titles and status, L2 assignment fields for assigned courses | — | — | — |
| Professor · `enrollments` | L2 assigned courses | — | — | — |
| Professor · `grades` | L3 assigned courses | L3 enrolled student, assigned course, own grader ID | L3 grade value only, for grades they entered in assigned courses | — |
| Professor · `audit_log` | — | — | — | — |
| Administrator · `users` | L3 all | L3 accounts and login mapping | L3 accounts, login mapping, and graduation-based deactivation | L3 if references permit |
| Administrator · `courses` | L1 codes, titles and status, L2 assignment fields | L3 creates a teaching assignment | L2 catalogue edits, L3 cancellation and teaching assignment | L3 when there are no enrollments |
| Administrator · `enrollments` | L2 all | L2 open courses | L2 status, L3 changing the student/course association subject to course status | L3 when there is no grade |
| Administrator · `grades` | — | — | — | — |
| Administrator · `audit_log` | — | — | — | — |
| Auditor · `users` | — | — | — | — |
| Auditor · `courses` | — | — | — | — |
| Auditor · `enrollments` | — | — | — | — |
| Auditor · `grades` | — | — | — | — |
| Auditor · `audit_log` | L3 all events and snapshots | — | L3 `reviewed` flag only | — |
| Database trigger · `audit_log` | — | L3 snapshot and event metadata after business writes | — | — |
| PostgreSQL superuser · all objects | L3 reads across role boundaries | L3 writes across role boundaries | L3 can change data and policies | L3 can delete protected rows and audit evidence |

The professor directory has the same L3 read classification. The database supplies the grader role and timestamp on grade inserts and refreshes the timestamp on every grade update. `admin_role` is limited to `SELECT`, `INSERT`, `UPDATE`, and `DELETE` on `users`, `courses`, and `enrollments`. Administrator changes to login mappings or course assignments can alter the authorization inputs used by RLS. [RLS policies and grants](../sql/004_rls.sql) · [Grade timestamp trigger](../sql/001_schema.sql)

### Course and student lifecycle

Administrators cancel a course by setting its status to `cancelled`. The catalogue retains the course and displays its status. The enrollment trigger rejects inserts and changes to a student/course key that would create a new enrollment in a cancelled course. The trigger locks the course row so cancellation and enrollment serialize. Existing grades and enrollments remain in place, and the original foreign keys continue to govern hard deletion. [Schema and trigger](../sql/001_schema.sql)

Administrators mark graduation by setting the student's account status to `graduated`. The login identity helper resolves only active accounts, so student RLS filters every project data path granted to that role, including catalogue reads. The enrollment and grade references are kept, and authorized staff retain their scoped access. The PostgreSQL login itself remains under the database operator's control. [Row policies](../sql/004_rls.sql) · [Lifecycle tests](../scripts/test_lifecycle.sql)

### Threat assessment

Ratings assume a deployment with real student data. **High** indicates potential disclosure or alteration of restricted records or loss of trusted evidence. **Medium** indicates a narrower impact or an additional prerequisite.

| Threat | Impact and priority | Current controls and remaining exposure | Proposed mitigation |
|---|---|---|---|
| Cross-student grade read | High. Discloses academic results. | Grade SELECT policy matches the student's ID to the login-derived ID. The access-test log shows another student's query returned zero rows. The design depends on a trustworthy login mapping. | Preserve per-user identity through the connection layer and test identities and policies after schema or pool changes. [Access-test log](../evidence/logs/access_control_tests.txt) |
| Cross-course grade write | High. Alters another professor's assigned records. | RLS checks the course, grader and enrollment. Column grants restrict updates to `grade_value`, and the database refreshes `graded_at`. An administrator can change the teaching assignment used by the RLS checks. | Review and approve teaching reassignments. Retest assigned and unassigned course access after policy or role changes. [Access-test log](../evidence/logs/access_control_tests.txt) · [Grade policies](../sql/004_rls.sql) |
| Administrator misuse | High. Affects identity, teaching assignments and enrollment integrity. | Grants limit administrators to CRUD on users, courses and enrollments. PostgreSQL denies truncation, foreign-key creation on those tables, and trigger creation by the administrator role. Foreign keys preserve references. Administrators can still change login mappings and reassign courses. | Approve and audit login mapping and teaching assignment changes. [Project grants](../sql/004_rls.sql) |
| SQL injection in an application | High. An attacker could use the service identity's permissions to disclose or change data. | The demo web interface has no database account of its own. Each person uses their own login, form input is bound as parameters, and grants and RLS limit what any statement can reach. The security tests run injected SQL under a student login, and the web test sends one payload through the course search. The demo SQL console must not exist in production. A shared, overprivileged service role would weaken these limits. | Keep binding data as parameters, allowlist dynamic identifiers, and verify the authenticated identity under connection pooling. Test every form at the application query boundary. [Security tests](../evidence/logs/security_tests.txt) · [Demo recording](../evidence/recordings/demo.mp4) · [Login mapping and RLS](../sql/004_rls.sql) |
| Network interception | High. Queries and results could expose personal data and grades. | SSL was off in the recorded baseline. The server now requires TLS 1.3 through `hostssl` rules, rejects plaintext TCP, and is published on `127.0.0.1` only. The tests confirm both and connect with `verify-full`. The certificate comes from a project CA. | Use a university PKI certificate and keep `verify-full` in every client. [Security tests](../evidence/logs/security_tests.txt) · [Baseline output](../evidence/logs/default_config.txt) · [PostgreSQL TLS](https://www.postgresql.org/docs/16/ssl-tcp.html) |
| Stolen backup or volume | High. Exposes multiple tables and historical snapshots. | Archived WAL is encrypted with GnuPG AES-256 by the cluster's `archive_command`, and restore and recovery drills are tested. The backup scripts keep full cluster tars as plain `tar.gz`, so phone numbers and audit snapshots stay column-encrypted with keys kept outside the database. Grades are plaintext inside the volume and in the tars, and volume encryption depends on the host. | Enable and check full-disk encryption on the host. Keep the keys apart from the backups and restrict access to media and export locations. [Backup scripts](../scripts/backup/README.md) · [Restore drill](../evidence/logs/restore_drill.txt) |
| Weak or known credentials | High. Compromise lets an attacker act with the role's privileges. | SCRAM is required for every connection, including the local socket. The superuser password is a generated Docker secret and that login is refused over TCP. Demonstration credentials are predictable, and no policy is configured for strength or rotation. | Replace demo credentials, enforce strength and rotation, and monitor failed authentications. [Compose configuration](../docker-compose.yml) · [Role setup](../sql/002_roles.sql) |
| Database or host insider | High. A privileged operator can read protected data or undermine its integrity. | Role grants and RLS constrain project actors. Superusers bypass RLS and Docker/host administrators can control the underlying cluster and directory. | Restrict privileged access, use named operator accounts, require review of privileged changes, and send audit events to independently controlled storage. [PostgreSQL row security](https://www.postgresql.org/docs/16/ddl-rowsecurity.html) |
| Audit disclosure or misattribution | High. Reveals restricted values and weakens investigations. | The `SECURITY DEFINER` trigger records the authenticated login with `session_user`. The Docker suite verified that a grade update by `prof1` is attributed to that login. Auditors can read full row snapshots, including grade values and personal data, and update the review flag. Snapshots are encrypted with a key that only the auditor role can use, and phone numbers inside them stay encrypted. The superuser can bypass both controls. | Minimize logged fields, restrict log readers, and retain an independently protected record of review decisions. [Access-test log](../evidence/logs/access_control_tests.txt) · [Trigger definition](../sql/001_schema.sql) |

### Updated Part 1 diagrams

![Each database role points to its permitted tables, with CRUD operations, action sensitivity, and three threat boundaries](../diagrams/database_access_diagram.svg)

*Figure 1. Database access and action sensitivity by role.* Follow the arrows in a role's row to its permitted tables. The heading gives the data sensitivity, and each arrow label gives the action sensitivity and row or column scope. The three callouts show risks at the connection, superuser, and storage boundaries. Business-table triggers write row snapshots to the audit log.

![Chen entity relationship diagram showing users and their roles, courses, enrollments, grades, and the audit log](../diagrams/entity_relationship_diagram.svg)

*Figure 2. Entity relationship diagram in Chen notation.* The student and course identify each enrollment. The enrollment identifies its optional grade, and the GRADES relationship represents the grade's `graded_by` foreign key to a professor. The numbers give the minimum and maximum participation per entity. The dashed MANAGES links show the administrator's permissions on users, courses, and enrollments. The dashed REVIEWS link allows any auditor to review any entry. The database stores a review flag and the audit event's actor name, and the figure shows all seven audit fields. [Original Part 1 figures](Database_Project_Part_1.pdf) · [Implemented schema](../sql/001_schema.sql)
