# SQL files

Docker applies the files in filename order when the database volume is empty.

| File | Contents |
|---|---|
| `001_schema.sql` | Tables, constraints, lifecycle and audit triggers, and pgcrypto column encryption |
| `002_roles.sql` | Idempotent RBAC roles and demonstration logins |
| `003_seed.sql` | Representative sample data (phones and audit snapshots are encrypted on insert) |
| `004_rls.sql` | Row-level security policies, active-account check, privileges and decryption grants |

For an existing database, apply `001_schema.sql` and `004_rls.sql` in one
transaction using the command in the [project README](../README.md#5-database-setup)
to preserve its records.

The encryption keys are Docker secrets (`/run/secrets/pgcrypto_*_key`); run
`scripts/setup_secrets.sh` before the first `docker compose up`.
