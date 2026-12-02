Initialization order:
001_schema.sql - tables, constraints, lifecycle and audit triggers, and encryption extension
002_roles.sql   - idempotent RBAC roles and demonstration logins
003_seed.sql    - representative sample data
004_rls.sql     - row-level security policies, active-account check, and privileges

For an existing database, apply 001_schema.sql and 004_rls.sql in one
transaction using the command in the project README to preserve its records.
