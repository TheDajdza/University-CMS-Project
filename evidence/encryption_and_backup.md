# Encryption, testing, backup and recovery

This document covers sections 6 and 7 of the project: which data is encrypted and why, how the keys are handled, how the database is tested, and the backup and recovery strategy. Implemented controls are tested by the suites in `scripts/`, with recorded logs in `logs/`. Host-level steps are marked as procedures.

## 6 Encryption

### What is encrypted, and where

| Layer | Protects against | Implementation | Verified by |
|---|---|---|---|
| **In transit** | Network interception of queries, results and credentials | `ssl=on` and `ssl_min_protocol_version=TLSv1.3`, with a server certificate signed by a project CA (SAN `localhost`, `postgres`, `127.0.0.1`). [`pg_hba.conf`](../docker/pg_hba.conf) accepts TCP only as `hostssl`, and every plaintext TCP connection matches a `reject` rule. The superuser may not log in over TCP at all. The port is published on `127.0.0.1` only. Clients use `sslmode=verify-full`. | [security_tests.txt](logs/security_tests.txt) §1 · [hardened_config.txt](logs/hardened_config.txt) |
| **Passwords** | Theft of the role catalogue | SCRAM-SHA-256 verifiers for every login, and SCRAM is also required on the local socket (the image default `trust` is gone) | [security_tests.txt](logs/security_tests.txt) §2 |
| **Columns** | Disclosure via a stolen dump, volume, replica or a mis-scoped query | `pgcrypto` OpenPGP symmetric encryption (AES-256), stored ASCII-armoured. `users.phone` uses the PII key. `audit_log.record_key` (the full row snapshot, which includes grades and contact data) uses a separate audit key. Encryption happens in triggers, so no writer can store plaintext. | [security_tests.txt](logs/security_tests.txt) §5 |
| **Backups** | Theft of backup media or off-site copies | Logical dumps, base backups and every archived WAL segment are encrypted with GnuPG AES-256 before they touch disk. Dumps are streamed from `pg_dump` into `gpg`, so no plaintext copy is ever written. Each dump has a SHA-256 checksum. | [security_tests.txt](logs/security_tests.txt) §6 |
| **Volume at rest** | Theft of the disk or the Docker VM image | Host full-disk encryption (see below). This is a host setting, not something the database can do. | Procedure documented below |

### Why these columns, and why grades are not column-encrypted

- **`users.phone`** is personal data that is never used for filtering, joining or uniqueness, so encrypting it costs nothing functionally. Email stays plaintext because it carries a `UNIQUE` constraint and is the login contact; randomised encryption would break uniqueness. Existing plaintext phones and audit snapshots are encrypted when `001_schema.sql` is reapplied to an older database.
- **`audit_log.record_key`** holds a JSON snapshot of every changed row: grades, names and email addresses. Phone numbers inside it stay encrypted with the PII key. It is the largest concentration of restricted data in the schema and is read only during investigations, so it gets its own key that only the auditor role can use.
- **`grades.grade_value`** is deliberately left as a `numeric` column. The `CHECK (0–20)` constraint, the RLS policies and professors' updates all need the value, and every role that may read a grade is also the role that would hold the decryption right. Column encryption with a database-held key would therefore stop nobody whom RLS does not already stop. The realistic threats to grades are covered elsewhere:
  - interception: TLS
  - stolen backups: GPG
  - stolen disks: volume encryption
  - historical grade values in the audit trail: encrypted snapshots
  - grade tampering: RLS, auditing and point-in-time recovery, demonstrated in [pitr_test.txt](logs/pitr_test.txt)

### Key management

| Key | Purpose | Stored | Who can use it |
|---|---|---|---|
| `pgcrypto_pii_key` | Encrypt and decrypt `users.phone` | Docker secret `/run/secrets/pgcrypto_pii_key`; never in a table, dump or WAL | Decryption is limited to `student_role`, `professor_role` (via `student_directory`) and `admin_role`, and only for rows RLS already shows them |
| `pgcrypto_audit_key` | Encrypt and decrypt audit snapshots | Docker secret | Decryption is limited to `auditor_role` |
| `backup_passphrase` | GnuPG encryption of dumps, base backups and WAL | Docker secret (for the WAL archiver) and `secrets/` on the backup host | Backup operator |
| `postgres_password` | Superuser | Docker secret (`POSTGRES_PASSWORD_FILE`) | DBA, Unix socket only |
| `tls/server.key`, `tls/ca.key` | TLS server identity and the demonstration CA | `tls/`; the server key is copied into the container with mode `0600` | Server; the CA key stays offline |

- **Generation:** [`scripts/setup_secrets.sh`](../scripts/setup_secrets.sh) uses 48 random bytes per secret (`openssl rand`) and an RSA-3072 CA and server certificate. `secrets/` and `tls/` are in `.gitignore`, and the tests confirm that no key appears in any dump.
- **Access path:** only the superuser-owned `SECURITY DEFINER` function `crypto.read_key()` reads the key files, with a pinned `search_path` and `EXECUTE` revoked from `PUBLIC`. Application roles cannot call it or `pg_read_file()`; both attempts are tested.
- **Separation of duties:** the auditor cannot decrypt personal data, and students and administrators cannot decrypt audit snapshots. Both are tested.
- **Escrow (required, not automated):** a copy of `secrets/` must be kept apart from the backups, for example in a password manager or vault with two custodians. Without it, encrypted columns and backups cannot be recovered, and a backup stored together with its key would not be protected.
- **Rotation (procedure, not automated):** install the new key file under a new secret name and add it to `crypto.read_key()`'s allowlist. Then re-encrypt in one transaction, for example `UPDATE users SET phone = crypto.encrypt_pii(crypto.decrypt_pii(phone))`, with the functions pointed at the new key. Finally, retire the old secret once no backup within retention still needs it.

### Volume encryption (host)

Docker Desktop on Windows keeps volumes inside the WSL 2 virtual disk under `%LOCALAPPDATA%\Docker\wsl`. Encrypting the system drive therefore encrypts the database files, the WAL and `backups/`.

- **Windows 11 Pro or Enterprise:** BitLocker. Check with `manage-bde -status C:` (administrator) and enable with `Enable-BitLocker -MountPoint C: -EncryptionMethod XtsAes256 -RecoveryPasswordProtector`.
- **Windows 11 Home:** Settings → Privacy & security → **Device encryption** (available on most modern hardware with TPM 2.0).
- **Linux server:** put `/var/lib/docker` (or a dedicated `/srv/pgdata`) on a LUKS2 volume: `cryptsetup luksFormat --type luks2 /dev/sdX`.

This layer is not implemented in the repository because it belongs to the host, and the demonstration laptop's drive encryption could not be checked without administrator rights. The other layers do not depend on it: dumps, base backups and WAL are encrypted independently, and the most sensitive columns stay encrypted even inside a decrypted volume.

## 7 Testing, backup and recovery

### Security testing

All suites run against a real container over TLS with SCRAM logins. Each check states its expected outcome (an exact row count, value or error message), and the scripts exit non-zero on any failure. The recorded run on a freshly initialised database passed **142 of 142 checks**.

| Suite | Checks | What it covers | Log |
|---|---|---|---|
| [`test_access_control.sh`](../scripts/test_access_control.sh) | 30 | RBAC and RLS for every actor: own rows only, contact-field updates, enrollment rules, professor course scope, grade-value-only professor updates, no admin grade access or truncation, audit attribution, auditor review flag only. It also runs the course-cancellation and graduation tests in [`test_lifecycle.sql`](../scripts/test_lifecycle.sql), which roll back their changes. | [access_control_tests.txt](logs/access_control_tests.txt) |
| [`test_security.sh`](../scripts/test_security.sh) | 55 | TLS 1.3 negotiated; plaintext, certificate host-name mismatches and remote superuser logins rejected; wrong or unknown credentials; SCRAM-only verifiers; `SET ROLE` and `SET SESSION AUTHORIZATION` escalation; disabling RLS or dropping policies; `TRUNCATE`/`DROP`; reading `pg_authid`; changing the login mapping; cross-course and grader spoofing; audit forgery and deletion; pinned `search_path` on every `SECURITY DEFINER` function; SQL injection (tautology, UNION, stacked queries, parameterised queries); ciphertext at rest; per-purpose decryption rights; keys absent from dumps; encrypted and checksummed backups and WAL | [security_tests.txt](logs/security_tests.txt) |
| [`test_restore.sh`](../scripts/test_restore.sh) | 5 | Restores the newest encrypted dump into `university_cms_restore` and compares a fingerprint: row counts, content hashes of every table, decrypted phones, RLS flags, 18 policies, grants, triggers and the database `CONNECT` ACL | [restore_drill.txt](logs/restore_drill.txt) |
| `test_restore.sh --destructive` | 7 | Disaster drill: `DROP DATABASE university_cms`, recover from the encrypted dump, compare the fingerprint, then rerun the full access-control suite on the recovered database | [disaster_recovery_drill.txt](logs/disaster_recovery_drill.txt) |
| [`test_pitr.sh`](../scripts/test_pitr.sh) | 6 | Point-in-time recovery: a compromised professor account zeroes the DBS101 grades. A separate cluster is rebuilt from the encrypted base backup and WAL archive up to the restore point just before the incident. It keeps the legitimate post-backup change and contains none of the tampering. | [pitr_test.txt](logs/pitr_test.txt) |
| [`test_web.sh`](../scripts/test_web.sh) | 39 | The demo web interface signs in each role with its own PostgreSQL login. It checks allowed actions, cancelling and reopening a course, graduating and reactivating a student, forbidden actions (refused by grants, RLS and CHECK constraints), a search-box injection payload, the SQL console running as the user, the CSRF rejection and the security headers. | [web_smoke_test.txt](logs/web_smoke_test.txt) |

**SQL injection.** Injection is tested mainly at the database boundary. The tests run the SQL an injected string would produce, under a real student login. RLS still limits a tautology (`OR 1=1`) to the caller's own rows. UNION and stacked-query payloads fail on missing privileges, and a parameterised statement treats the payload as data. The demo web interface binds all form input as parameters, and the web suite sends an injection payload through its course search. The fuzzing demo below also attacks the login and the student forms.

### Fuzzing demo

[`test_fuzz.sh`](../scripts/test_fuzz.sh) generates 56 inputs from two Fandango grammars ([`payloads.fan`](../fuzz/payloads.fan), [`sql.fan`](../fuzz/sql.fan)) with a fixed seed and checks 10 selected rules ([`fuzz.py`](../fuzz/fuzz.py)) on a disposable copy. Other students' phones and grades are replaced by canaries first, so a leak is recognised wherever it appears. In the recorded run 9 rules held (322 checks in total): no attack signs in, HTML is escaped, no other student's data appears, no delayed page, wrong CSRF tokens refused, redirects stay on the site, search is literal, other people's data unchanged, and tables, policies and grants unchanged.

One rule broke, and is **not fixed**: a phone starting with `-----BEGIN PGP MESSAGE-----` is taken for ciphertext by `crypto.is_encrypted` and stored unencrypted. `decrypt_pii` then fails and the admin page shows an error until the phone is changed (8 of 16 inputs).

Other known bugs, outside the 10 rules and not fixed: unusual characters in the CSRF field or a NUL character in the login give HTTP 500; a student can insert their own enrollment as `dropped`, because `enrollments_student_insert` does not check `status`; and e-mail addresses are not validated.

A rule that held is evidence, not proof. Full output: [fuzz_tests.txt](logs/fuzz_tests.txt).

### Backup strategy

The data is restricted (grades and personal data), changes mostly in bursts (enrollment at the start of term, grade entry at the end), and must be available during the academic year. The strategy combines continuous archiving for a small data-loss window with logical dumps for simple, portable restores.

| Backup type | Frequency | Retention | Tool | Purpose |
|---|---|---|---|---|
| WAL archive (incremental, continuous) | Every completed segment, and at least every 5 min (`archive_timeout=300`) | Back to the oldest kept base backup (about 4 weeks) | `archive_mode=on` → [`archive_wal.sh`](../docker/archive_wal.sh), stored per cluster in `backups/wal/<system identifier>/` so a re-initialised cluster never collides with an older archive | Point-in-time recovery, e.g. to just before a grade-tampering incident |
| Full physical base backup | Weekly, Sunday 03:00 | Newest 4 | [`base_backup.sh`](../scripts/base_backup.sh) (`pg_basebackup`) | Starting point for PITR; prunes older WAL |
| Full logical dump | Nightly 02:00 | 14 days | [`backup.sh`](../scripts/backup.sh) (`pg_dump -Fc`) | Simple restore of the whole database or single tables, portable across versions |
| Restore verification | Weekly, Sunday 05:00 | Log kept | [`test_restore.sh`](../scripts/test_restore.sh) | Proves the newest backup is usable |
| Off-site copy (needs a configured remote) | Daily 06:00 | Matches the above, with versioning and object lock | e.g. `rclone` | Survives loss of the host (3-2-1 rule) |

The schedule is supplied in [`backup_schedule.cron`](../scripts/backup_schedule.cron) and takes effect once installed on the database host. Continuous WAL archiving needs no installation. The off-site copy needs a configured remote. On a Windows host the equivalent is, for example, `schtasks /Create /SC DAILY /ST 02:00 /TN "CMS nightly backup" /TR "bash C:\path\to\scripts\backup.sh"`. During grade-entry weeks the nightly dump can run every 6 hours (`0 */6 * * *`) without other changes.

**Objectives.**
- **RPO** (maximum data loss): 5 minutes with the WAL archive, or 24 hours if only the nightly dump survives.
- **RTO** (time to restore): under 1 hour. The measured logical restore of the demonstration database took 6 s, and point-in-time recovery took a few seconds plus replay.

**Recovery procedures.**
- *Accidental deletion or corruption of some data:* `bash scripts/restore.sh <dump.gpg> university_cms_restore`, then copy the affected rows back.
- *Loss of the database:* `bash scripts/restore.sh <dump.gpg> university_cms`, as shown in the disaster drill.
- *Malicious or erroneous change at a known time:* recover a new cluster from the latest base backup with `recovery_target_name` or `recovery_target_time`, then check the result and switch over (see `test_pitr.sh`).
- *Restores need the keys:* `backup_passphrase` to decrypt, and both pgcrypto keys for the encrypted columns to be readable.

## Remaining risks

| Risk | Why it remains | Mitigation for a production deployment |
|---|---|---|
| Superuser or host administrator | The superuser can read key files with `pg_read_file` and bypass RLS, and a host root can read the Docker secrets | Keep the key in an external KMS or HSM and decrypt in the application, use named DBA accounts with review, and ship audit logs to storage the DBAs do not control |
| Decryption functions accept any ciphertext | A legitimate login holding stolen ciphertext from outside the database could decrypt it | Bind decryption to a row ID checked under RLS, or move decryption to the application with per-user key access |
| Demonstration credentials | The passwords in `002_roles.sql` are public | Provision real passwords out of band, enforce rotation, and add an authentication proxy or SSO |
| Self-signed CA | Clients must be given `ca.crt` | Use a university PKI certificate; optionally require client certificates (`clientcert=verify-full`) |
| Connection pooling | A shared pool login would collapse identities and break `session_user`-based RLS | Use one login per user, or `SET ROLE` with verified identity per transaction |
| Volume encryption is a host setting | Not enforced by the repository | Make full-disk encryption a deployment prerequisite and check it in provisioning |
