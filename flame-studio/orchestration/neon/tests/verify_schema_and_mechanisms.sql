-- Flame Studio (FS-003): Self-contained verification suite for disposable/dev PostgreSQL
-- Wrapped in BEGIN; ... ROLLBACK; so zero test rows persist after execution.
-- Prerequisite: migrations 001_init_schema.sql and 002_orchestration_functions.sql applied.

BEGIN;

DO $$
DECLARE
    v_table_count INTEGER;
    v_claimed     RECORD;
    v_hb          RECORD;
    v_reap        RECORD;
    v_pr1         RECORD;
    v_pr2         RECORD;
    v_rev         RECORD;
    v_err_caught  BOOLEAN;
    v_lease_1     TIMESTAMPTZ;
    v_lease_2     TIMESTAMPTZ;
BEGIN
    -- 1. Verify all 9 tables exist strictly in schema flame_studio
    SELECT count(*) INTO v_table_count
    FROM information_schema.tables
    WHERE table_schema = 'flame_studio'
      AND table_name IN (
          'projects', 'agents', 'tasks', 'task_dependencies',
          'task_locks', 'task_events', 'artifacts', 'reviews', 'agent_heartbeats'
      );
    IF v_table_count <> 9 THEN
        RAISE EXCEPTION 'Expected 9 tables in flame_studio, found %', v_table_count;
    END IF;

    -- 2. Verify path normalization and segment-boundary overlap rules
    IF flame_studio.normalize_path('./src/render/') <> 'src/render' THEN
        RAISE EXCEPTION 'normalize_path failed for ./src/render/';
    END IF;
    IF NOT flame_studio.paths_overlap('src/render/', 'src/render/main.cpp') THEN
        RAISE EXCEPTION 'Expected overlap: src/render/ and src/render/main.cpp';
    END IF;
    IF flame_studio.paths_overlap('src/render/', 'src/renderer/') THEN
        RAISE EXCEPTION 'False overlap: src/render/ and src/renderer/ must NOT overlap';
    END IF;
    IF flame_studio.paths_overlap('a_b/', 'axb/c.cpp') THEN
        RAISE EXCEPTION 'False overlap: LIKE wildcard underscore bug';
    END IF;
    IF NOT flame_studio.paths_overlap('.', 'src/render/') THEN
        RAISE EXCEPTION 'Expected root "." to overlap src/render/';
    END IF;

    -- 3. Seed isolated synthetic test project & agents
    INSERT INTO flame_studio.projects (project_id, slug, repo, base_branch)
    VALUES ('test-proj', 'test-proj', 'vdoma88/prod', 'codex/flame-studio-bootstrap');

    INSERT INTO flame_studio.agents (agent_id, display_name, role, status)
    VALUES
        ('codex',       'Codex',       'Core',   'online'),
        ('antigravity', 'Antigravity', 'Render', 'online'),
        ('neon',        'Neon',        'Coord',  'online')
    ON CONFLICT (agent_id) DO NOTHING;

    INSERT INTO flame_studio.tasks (task_id, project_id, status, priority, suggested_agent_id, write_paths, acceptance)
    VALUES
        ('T-BASE',     'test-proj', 'queued', 10, 'antigravity', ARRAY['src/render/'],         'Base render'),
        ('T-OVERLAP',  'test-proj', 'queued', 20, 'codex',       ARRAY['src/render/foo.cpp'],  'Overlaps T-BASE'),
        ('T-SIBLING',  'test-proj', 'queued', 30, 'codex',       ARRAY['src/renderer/'],       'Sibling prefix, safe'),
        ('T-CHILD',    'test-proj', 'queued', 40, 'codex',       ARRAY['src/export/'],         'Depends on T-BASE');

    INSERT INTO flame_studio.task_dependencies (project_id, task_id, depends_on_task_id)
    VALUES ('test-proj', 'T-CHILD', 'T-BASE');

    -- 4. Verify dependency cycle detection
    INSERT INTO flame_studio.task_dependencies (project_id, task_id, depends_on_task_id)
    VALUES ('test-proj', 'T-BASE', 'T-CHILD');

    v_err_caught := FALSE;
    BEGIN
        PERFORM flame_studio.assert_no_dependency_cycle('test-proj');
    EXCEPTION WHEN OTHERS THEN
        v_err_caught := TRUE;
    END;
    IF NOT v_err_caught THEN
        RAISE EXCEPTION 'Expected dependency cycle exception for T-BASE <-> T-CHILD';
    END IF;

    DELETE FROM flame_studio.task_dependencies
    WHERE project_id = 'test-proj' AND task_id = 'T-BASE' AND depends_on_task_id = 'T-CHILD';

    -- 5. Claim T-BASE atomically
    SELECT * INTO v_claimed FROM flame_studio.claim_next_task('test-proj', 'antigravity', 'base_sha_1', 'flame/', 120, 'T-BASE');
    IF NOT v_claimed.claimed OR v_claimed.task_id <> 'T-BASE' THEN
        RAISE EXCEPTION 'Failed to claim T-BASE: %', v_claimed.reason;
    END IF;

    -- 6. Overlapping path T-OVERLAP must be blocked while T-BASE holds lock
    SELECT * INTO v_claimed FROM flame_studio.claim_next_task('test-proj', 'codex', 'base_sha_1', 'flame/', 120, 'T-OVERLAP');
    IF v_claimed.claimed THEN
        RAISE EXCEPTION 'T-OVERLAP should have been blocked by T-BASE lock';
    END IF;

    -- 7. Downstream T-CHILD must be blocked while T-BASE is not done
    SELECT * INTO v_claimed FROM flame_studio.claim_next_task('test-proj', 'codex', 'base_sha_1', 'flame/', 120, 'T-CHILD');
    IF v_claimed.claimed THEN
        RAISE EXCEPTION 'T-CHILD should have been blocked by unmet dependency T-BASE';
    END IF;

    -- 8. Sibling prefix T-SIBLING (src/renderer/ vs src/render/) CAN be claimed concurrently
    SELECT * INTO v_claimed FROM flame_studio.claim_next_task('test-proj', 'codex', 'base_sha_1', 'flame/', 120, 'T-SIBLING');
    IF NOT v_claimed.claimed OR v_claimed.task_id <> 'T-SIBLING' THEN
        RAISE EXCEPTION 'T-SIBLING should not conflict with src/render/: %', v_claimed.reason;
    END IF;

    -- 9. Heartbeat checks (non-owner rejected, owner extends lock lease)
    SELECT * INTO v_hb FROM flame_studio.record_heartbeat('codex', 'T-BASE', 's1', 'flame/T-BASE-antigravity', 600);
    IF v_hb.accepted THEN
        RAISE EXCEPTION 'Non-owner codex must not renew heartbeat for T-BASE';
    END IF;

    SELECT lease_expires_at INTO v_lease_1 FROM flame_studio.task_locks WHERE task_id = 'T-BASE' LIMIT 1;
    SELECT * INTO v_hb FROM flame_studio.record_heartbeat('antigravity', 'T-BASE', 's1', 'flame/T-BASE-antigravity', 900);
    IF NOT v_hb.accepted THEN
        RAISE EXCEPTION 'Owner antigravity heartbeat failed: %', v_hb.reason;
    END IF;
    SELECT lease_expires_at INTO v_lease_2 FROM flame_studio.task_locks WHERE task_id = 'T-BASE' LIMIT 1;
    IF v_lease_2 < v_lease_1 THEN
        RAISE EXCEPTION 'Heartbeat must not shorten lease_expires_at';
    END IF;

    -- 10. Simulate lease/heartbeat expiration on T-SIBLING -> reap_stale_tasks
    UPDATE flame_studio.agent_heartbeats
    SET expires_at = now() - interval '5 minutes'
    WHERE task_id = 'T-SIBLING';

    SELECT * INTO v_reap FROM flame_studio.reap_stale_tasks('test-proj', 'neon');
    IF v_reap.reaped_task_id <> 'T-SIBLING' THEN
        RAISE EXCEPTION 'Expected T-SIBLING to be reaped';
    END IF;
    IF EXISTS (SELECT 1 FROM flame_studio.task_locks WHERE task_id = 'T-SIBLING') THEN
        RAISE EXCEPTION 'Expired task locks for T-SIBLING must be released by reaper';
    END IF;

    -- 11. Idempotent PR submission for T-BASE
    SELECT * INTO v_pr1 FROM flame_studio.submit_pr(
        'T-BASE', 'antigravity', 'head_sha_1', 999, 'https://github.com/vdoma88/prod/pull/999',
        '[{"command":"ctest","result":"pass"}]'::jsonb,
        '[{"kind":"report","path":"flame-studio/test.txt"}]'::jsonb
    );
    IF NOT v_pr1.accepted OR v_pr1.already_recorded OR v_pr1.status <> 'review' THEN
        RAISE EXCEPTION 'First submit_pr failed: %', v_pr1.reason;
    END IF;

    SELECT * INTO v_pr2 FROM flame_studio.submit_pr(
        'T-BASE', 'antigravity', 'head_sha_1', 999, 'https://github.com/vdoma88/prod/pull/999'
    );
    IF NOT v_pr2.accepted OR NOT v_pr2.already_recorded THEN
        RAISE EXCEPTION 'Duplicate submit_pr was not deduplicated';
    END IF;

    SELECT * INTO v_rev FROM flame_studio.record_review_and_complete(
        'T-BASE', 'codex', 'old_head', 'approved', 'old_merge'
    );
    IF v_rev.accepted IS DISTINCT FROM FALSE OR v_rev.reason IS DISTINCT FROM 'stale_review_head' THEN
        RAISE EXCEPTION 'Stale review must be rejected';
    END IF;

    -- 12. Independent reviewer enforcement and completion releasing locks
    SELECT * INTO v_rev FROM flame_studio.record_review_and_complete(
        'T-BASE', 'antigravity', 'head_sha_1', 'approved', 'merge_sha_1'
    );
    IF v_rev.accepted THEN
        RAISE EXCEPTION 'Author must not be allowed to approve own PR';
    END IF;

    SELECT * INTO v_rev FROM flame_studio.record_review_and_complete(
        'T-BASE', 'codex', 'head_sha_1', 'approved', 'merge_sha_1', '[]'::jsonb, 'LGTM'
    );
    IF NOT v_rev.accepted OR v_rev.new_status <> 'done' THEN
        RAISE EXCEPTION 'Independent review completion failed: %', v_rev.reason;
    END IF;
    IF EXISTS (SELECT 1 FROM flame_studio.task_locks WHERE task_id = 'T-BASE') THEN
        RAISE EXCEPTION 'Completed T-BASE must release all task_locks';
    END IF;

    -- 13. Downstream T-CHILD and T-OVERLAP are now unblocked
    SELECT * INTO v_claimed FROM flame_studio.claim_next_task('test-proj', 'codex', 'merge_sha_1', 'flame/', 120, 'T-CHILD');
    IF NOT v_claimed.claimed OR v_claimed.task_id <> 'T-CHILD' THEN
        RAISE EXCEPTION 'T-CHILD should be claimable after T-BASE completion: %', v_claimed.reason;
    END IF;

    -- 14. Verify task_events immutability trigger
    v_err_caught := FALSE;
    BEGIN
        DELETE FROM flame_studio.task_events WHERE project_id = 'test-proj';
    EXCEPTION WHEN OTHERS THEN
        v_err_caught := TRUE;
    END;
    IF NOT v_err_caught THEN
        RAISE EXCEPTION 'task_events DELETE must be blocked by append-only trigger';
    END IF;

    RAISE NOTICE 'ALL flame_studio VERIFICATION CHECKS PASSED.';
END;
$$;

ROLLBACK;
