# Evidence folder

The design report classifies data and actions and documents the threats. Both figures follow the format of the original Part 1 submission. [Design and threat assessment](design_and_threats.md) · [Figure 1. Database access](../diagrams/database_access_diagram.svg) · [Figure 2. Entity relationships](../diagrams/entity_relationship_diagram.svg) · [Role assignments and grants](../diagrams/role_grants.svg) · [Row-level security policies](../diagrams/row_level_security.svg)

The Docker baseline compares fresh stock and project PostgreSQL 16 containers. The native inspection independently records configuration, grants, and audit observations. [Docker baseline](logs/docker_baseline.txt) · [Native PostgreSQL baseline](logs/native_baseline.txt) · [Inspection SQL](baseline_inspection.sql)

The access-control report documents the schema, grants, policies, and results. The initialization logs record the second run of each SQL file and the final counts. [Access-control report](access_control_report.tex) · [Test output](logs/access_control_tests.txt) · [Schema rerun](logs/schema_rerun.txt) · [Role setup rerun](logs/role_setup_rerun.txt) · [Seed data rerun](logs/seed_data_rerun.txt) · [Row-level security rerun](logs/row_level_security_rerun.txt) · [Final counts](logs/final_table_counts.txt)

The `screenshots/` directory contains SVG terminal screenshots generated from the raw command output in `logs/`. The SVG files are text-based, platform-independent, and can be opened in a browser or image viewer.

The `logs/` directory contains raw `psql` and PostgreSQL output.

The `backups/` directory contains a custom-format PostgreSQL dump (`university_cms_evidence.dump`) used for the restore demonstration.

The original access-control and restore tests were performed against a fresh PostgreSQL 16 container initialized by `docker-compose.yml` and the SQL files in `sql/`.

## Encryption, testing, backup and recovery

The encryption layers, key management, backup schedule, recovery objectives and remaining risks are documented together. [Encryption and backup strategy](encryption_and_backup.md)

The logs below were recorded on 2 December 2026 against a freshly initialised container (after a full reinitialisation, which also checks that the WAL archive does not collide with an earlier cluster). All 142 checks passed. [Hardened configuration](logs/hardened_config.txt) · [Access-control tests (30)](logs/access_control_tests.txt) · [Security tests (55)](logs/security_tests.txt) · [Restore drill (5)](logs/restore_drill.txt) · [Disaster-recovery drill (7)](logs/disaster_recovery_drill.txt) · [Point-in-time recovery (6)](logs/pitr_test.txt) · [Web interface (39)](logs/web_smoke_test.txt)

`backups/university_cms_evidence.dump` is the earlier unencrypted sample dump. New backups are written encrypted to the git-ignored `backups/` folder at the repository root.
