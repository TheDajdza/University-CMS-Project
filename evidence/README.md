# Evidence folder

The `screenshots/` directory contains SVG terminal screenshots generated from the raw command output in `logs/`. The SVG files are text-based, platform-independent, and can be opened in a browser or image viewer.

The `logs/` directory contains raw `psql` and PostgreSQL output.

The `backups/` directory contains a custom-format PostgreSQL dump (`university_cms_evidence.dump`) used for the restore demonstration.

Tests were performed against a fresh PostgreSQL 16 container initialized by `docker-compose.yml` and the SQL files in `sql/`.
