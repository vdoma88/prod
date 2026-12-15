-- Flame Studio (FS-003): Rollback 001_init_schema.sql
-- Completely removes isolated schema flame_studio without affecting other schemas.

BEGIN;

DROP SCHEMA IF EXISTS flame_studio CASCADE;

COMMIT;
