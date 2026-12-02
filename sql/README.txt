Initialization order:
001_schema.sql - tables, constraints, pgcrypto column encryption, audit trigger
002_roles.sql  - idempotent RBAC roles and demonstration logins
003_seed.sql   - representative sample data (phones and audit snapshots are encrypted on insert)
004_rls.sql    - row-level security policies, privileges and decryption grants

The encryption keys are Docker secrets (/run/secrets/pgcrypto_*_key); run
scripts/setup_secrets.sh before the first "docker compose up".
