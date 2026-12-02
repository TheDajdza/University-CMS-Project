# Evidence folder

The design report classifies data and actions and documents the threats. Both figures follow the format of the original Part 1 submission. [Design and threat assessment](design_and_threats.md) · [Figure 1. Database access](database_access_diagram.svg) · [Figure 2. Entity relationships](entity_relationship_diagram.svg) · [Role assignments and grants](role_grants.svg) · [Row-level security policies](row_level_security.svg)

The Docker baseline compares fresh stock and project PostgreSQL 16 containers. The native inspection independently records configuration, grants, and audit observations. [Docker baseline](logs/docker_baseline.txt) · [Native PostgreSQL baseline](logs/native_baseline.txt) · [Inspection SQL](baseline_inspection.sql)

The access-control report documents the schema, grants, policies, and results. The initialization logs record the second run of each SQL file and the final counts. [Access-control report](access_control_report.tex) · [Test output](logs/access_control_tests.txt) · [Schema rerun](logs/schema_rerun.txt) · [Role setup rerun](logs/role_setup_rerun.txt) · [Seed data rerun](logs/seed_data_rerun.txt) · [Row-level security rerun](logs/row_level_security_rerun.txt) · [Final counts](logs/final_table_counts.txt)

The `screenshots/` directory contains SVG terminal screenshots generated from the raw command output in `logs/`. The SVG files are text-based, platform-independent, and can be opened in a browser or image viewer.

The `logs/` directory contains raw `psql` and PostgreSQL output.

The `backups/` directory contains a custom-format PostgreSQL dump (`university_cms_evidence.dump`) used for the restore demonstration.

The original access-control and restore tests were performed against a fresh PostgreSQL 16 container initialized by `docker-compose.yml` and the SQL files in `sql/`.
