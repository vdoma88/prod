-- Flame Studio (FS-003): Rollback 002_orchestration_functions.sql
-- Drops only functions inside schema flame_studio.

BEGIN;

DROP FUNCTION IF EXISTS flame_studio.sync_github_status(TEXT, TEXT, TEXT, JSONB);
DROP FUNCTION IF EXISTS flame_studio.record_review_and_complete(TEXT, TEXT, TEXT, TEXT, TEXT, JSONB, TEXT);
DROP FUNCTION IF EXISTS flame_studio.submit_pr(TEXT, TEXT, TEXT, INTEGER, TEXT, JSONB, JSONB);
DROP FUNCTION IF EXISTS flame_studio.reap_stale_tasks(TEXT, TEXT);
DROP FUNCTION IF EXISTS flame_studio.record_heartbeat(TEXT, TEXT, TEXT, TEXT, INTEGER, JSONB);
DROP FUNCTION IF EXISTS flame_studio.claim_next_task(TEXT, TEXT, TEXT, TEXT, INTEGER, TEXT);
DROP FUNCTION IF EXISTS flame_studio.assert_no_dependency_cycle(TEXT);
DROP FUNCTION IF EXISTS flame_studio.paths_overlap(TEXT, TEXT);
DROP FUNCTION IF EXISTS flame_studio.normalize_path(TEXT);

COMMIT;
