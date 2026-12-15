-- Flame Studio (FS-003): Rollback 003_seed_flame_studio.sql (for dev/disposable DB only)
-- Deletes seeded rows in reverse foreign-key order strictly inside flame_studio.

BEGIN;

ALTER TABLE flame_studio.task_events DISABLE TRIGGER trg_task_events_append_only;

DELETE FROM flame_studio.agent_heartbeats WHERE task_id IN (
    SELECT task_id FROM flame_studio.tasks WHERE project_id = 'flame-studio'
);
DELETE FROM flame_studio.reviews WHERE project_id = 'flame-studio';
DELETE FROM flame_studio.artifacts WHERE project_id = 'flame-studio';
DELETE FROM flame_studio.task_locks WHERE project_id = 'flame-studio';
DELETE FROM flame_studio.task_events WHERE project_id = 'flame-studio';
DELETE FROM flame_studio.task_dependencies WHERE project_id = 'flame-studio';
DELETE FROM flame_studio.tasks WHERE project_id = 'flame-studio';
DELETE FROM flame_studio.agents WHERE agent_id IN ('codex', 'antigravity', 'neon');
DELETE FROM flame_studio.projects WHERE project_id = 'flame-studio';

ALTER TABLE flame_studio.task_events ENABLE TRIGGER trg_task_events_append_only;

COMMIT;
