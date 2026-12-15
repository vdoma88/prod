-- Flame Studio (FS-003): Atomic orchestration functions in schema flame_studio
-- Mechanisms: path overlap checks, cycle detection, atomic claiming, leases,
-- heartbeats, stale task recovery, idempotent PR submission & review, GitHub sync.

BEGIN;

-- Normalize a relative path under flame-studio/ for segment-boundary comparisons.
-- Root markers ('.', '/', '') normalize to '' (meaning entire workspace).
CREATE OR REPLACE FUNCTION flame_studio.normalize_path(p TEXT)
RETURNS TEXT
LANGUAGE plpgsql
IMMUTABLE
STRICT
AS $$
DECLARE
    v TEXT;
BEGIN
    v := btrim(replace(p, '\', '/'));
    WHILE strpos(v, '//') > 0 LOOP
        v := replace(v, '//', '/');
    END LOOP;
    WHILE left(v, 2) = './' LOOP
        v := substr(v, 3);
    END LOOP;
    v := btrim(v, '/');
    IF v = '.' THEN
        v := '';
    END IF;
    RETURN v;
END;
$$;

-- Boundary-safe prefix overlap check (immune to LIKE wildcards '_' and '%').
-- Example: 'src/render/' overlaps 'src/render/main.cpp' and 'src/',
--          but does NOT overlap 'src/renderer/'.
CREATE OR REPLACE FUNCTION flame_studio.paths_overlap(a TEXT, b TEXT)
RETURNS BOOLEAN
LANGUAGE plpgsql
IMMUTABLE
STRICT
AS $$
DECLARE
    na TEXT := flame_studio.normalize_path(a);
    nb TEXT := flame_studio.normalize_path(b);
BEGIN
    IF na = '' OR nb = '' THEN
        RETURN TRUE;
    END IF;
    IF na = nb THEN
        RETURN TRUE;
    END IF;
    IF char_length(na) > char_length(nb)
       AND left(na, char_length(nb) + 1) = nb || '/' THEN
        RETURN TRUE;
    END IF;
    IF char_length(nb) > char_length(na)
       AND left(nb, char_length(na) + 1) = na || '/' THEN
        RETURN TRUE;
    END IF;
    RETURN FALSE;
END;
$$;

-- Detect cycles in flame_studio.task_dependencies for a project.
CREATE OR REPLACE FUNCTION flame_studio.assert_no_dependency_cycle(p_project_id TEXT)
RETURNS VOID
LANGUAGE plpgsql
AS $$
DECLARE
    v_cycle_task TEXT;
BEGIN
    WITH RECURSIVE walk AS (
        SELECT
            d.task_id AS root_task,
            d.depends_on_task_id AS current_task,
            ARRAY[d.task_id, d.depends_on_task_id] AS visited,
            FALSE AS has_cycle
        FROM flame_studio.task_dependencies d
        WHERE d.project_id = p_project_id

        UNION ALL

        SELECT
            w.root_task,
            d.depends_on_task_id AS current_task,
            w.visited || d.depends_on_task_id,
            d.depends_on_task_id = ANY(w.visited) AS has_cycle
        FROM walk w
        JOIN flame_studio.task_dependencies d
          ON d.project_id = p_project_id
         AND d.task_id = w.current_task
        WHERE NOT w.has_cycle
    )
    SELECT root_task INTO v_cycle_task
    FROM walk
    WHERE has_cycle
    LIMIT 1;

    IF v_cycle_task IS NOT NULL THEN
        RAISE EXCEPTION 'Dependency cycle detected in project % involving task %',
            p_project_id, v_cycle_task;
    END IF;
END;
$$;

-- Atomically claim the next eligible queued task for p_agent_id.
CREATE OR REPLACE FUNCTION flame_studio.claim_next_task(
    p_project_id        TEXT,
    p_agent_id          TEXT,
    p_base_sha          TEXT,
    p_branch_prefix     TEXT DEFAULT 'flame/',
    p_lease_seconds     INTEGER DEFAULT 1800,
    p_preferred_task_id TEXT DEFAULT NULL
)
RETURNS TABLE(
    claimed          BOOLEAN,
    task_id          TEXT,
    branch           TEXT,
    base_sha         TEXT,
    write_paths      TEXT[],
    lease_expires_at TIMESTAMPTZ,
    reason           TEXT
)
LANGUAGE plpgsql
AS $$
DECLARE
    v_task          flame_studio.tasks%ROWTYPE;
    v_agent_status  TEXT;
    v_branch        TEXT;
    v_lease_until   TIMESTAMPTZ;
    v_wp            TEXT;
    v_norm_wp       TEXT;
    v_pref_status   TEXT;
BEGIN
    IF p_lease_seconds <= 0 THEN
        RAISE EXCEPTION 'p_lease_seconds must be positive';
    END IF;

    SELECT a.status INTO v_agent_status
    FROM flame_studio.agents a
    WHERE a.agent_id = p_agent_id;

    IF NOT FOUND THEN
        RETURN QUERY SELECT FALSE, NULL::TEXT, NULL::TEXT, NULL::TEXT, NULL::TEXT[], NULL::TIMESTAMPTZ, 'unknown_agent';
        RETURN;
    END IF;

    IF v_agent_status <> 'online' THEN
        RETURN QUERY SELECT FALSE, NULL::TEXT, NULL::TEXT, NULL::TEXT, NULL::TEXT[], NULL::TIMESTAMPTZ, 'agent_not_online';
        RETURN;
    END IF;

    PERFORM pg_advisory_xact_lock(hashtext('flame_studio:' || p_project_id));
    PERFORM flame_studio.assert_no_dependency_cycle(p_project_id);

    -- Remove any stale locks left over from already-terminal/blocked tasks
    DELETE FROM flame_studio.task_locks l
    USING flame_studio.tasks t_lock
    WHERE l.project_id = p_project_id
      AND l.task_id = t_lock.task_id
      AND t_lock.status IN ('done', 'blocked');

    SELECT t.* INTO v_task
    FROM flame_studio.tasks t
    WHERE t.project_id = p_project_id
      AND t.status = 'queued'
      AND (p_preferred_task_id IS NULL OR t.task_id = p_preferred_task_id)
      AND NOT EXISTS (
          SELECT 1
          FROM flame_studio.task_dependencies d
          JOIN flame_studio.tasks dep
            ON dep.task_id = d.depends_on_task_id
          WHERE d.task_id = t.task_id
            AND dep.status <> 'done'
      )
      AND NOT EXISTS (
          SELECT 1
          FROM flame_studio.task_locks l
          CROSS JOIN unnest(t.write_paths) wp
          WHERE l.project_id = p_project_id
            AND flame_studio.paths_overlap(l.path_prefix, wp)
      )
      AND NOT EXISTS (
          SELECT 1
          FROM flame_studio.tasks other
          CROSS JOIN unnest(other.write_paths) owp
          CROSS JOIN unnest(t.write_paths) wp
          WHERE other.project_id = p_project_id
            AND other.task_id <> t.task_id
            AND other.status IN ('active', 'review')
            AND flame_studio.paths_overlap(owp, wp)
      )
    ORDER BY
        CASE WHEN t.suggested_agent_id = p_agent_id THEN 0 ELSE 1 END,
        t.priority ASC,
        t.created_at ASC,
        t.task_id ASC
    LIMIT 1
    FOR UPDATE OF t SKIP LOCKED;

    IF NOT FOUND THEN
        IF p_preferred_task_id IS NOT NULL THEN
            SELECT t2.status INTO v_pref_status
            FROM flame_studio.tasks t2
            WHERE t2.project_id = p_project_id AND t2.task_id = p_preferred_task_id;
            IF NOT FOUND THEN
                RETURN QUERY SELECT FALSE, p_preferred_task_id, NULL::TEXT, NULL::TEXT, NULL::TEXT[], NULL::TIMESTAMPTZ, 'preferred_task_not_found';
                RETURN;
            ELSIF v_pref_status <> 'queued' THEN
                RETURN QUERY SELECT FALSE, p_preferred_task_id, NULL::TEXT, NULL::TEXT, NULL::TEXT[], NULL::TIMESTAMPTZ, 'preferred_task_not_queued';
                RETURN;
            ELSE
                RETURN QUERY SELECT FALSE, p_preferred_task_id, NULL::TEXT, NULL::TEXT, NULL::TEXT[], NULL::TIMESTAMPTZ, 'blocked_by_dependencies_or_path_lock';
                RETURN;
            END IF;
        END IF;

        RETURN QUERY SELECT FALSE, NULL::TEXT, NULL::TEXT, NULL::TEXT, NULL::TEXT[], NULL::TIMESTAMPTZ, 'no_eligible_task';
        RETURN;
    END IF;

    v_branch := COALESCE(v_task.branch, p_branch_prefix || v_task.task_id || '-' || lower(p_agent_id));
    v_lease_until := now() + make_interval(secs => p_lease_seconds);

    UPDATE flame_studio.tasks t
    SET status         = 'active',
        owner_agent_id = p_agent_id,
        branch         = v_branch,
        base_sha       = p_base_sha,
        block_reason   = NULL,
        attempt_count  = t.attempt_count + 1,
        claimed_at     = now(),
        updated_at     = now()
    WHERE t.task_id = v_task.task_id
    RETURNING * INTO v_task;

    FOREACH v_wp IN ARRAY v_task.write_paths LOOP
        v_norm_wp := flame_studio.normalize_path(v_wp);
        INSERT INTO flame_studio.task_locks (
            project_id, path_prefix, task_id, owner_agent_id, lease_expires_at
        )
        VALUES (
            p_project_id, v_norm_wp, v_task.task_id, p_agent_id, v_lease_until
        )
        ON CONFLICT (project_id, path_prefix) DO NOTHING;
    END LOOP;

    INSERT INTO flame_studio.agent_heartbeats (
        agent_id, task_id, session_id, branch, status, ttl_seconds, last_seen_at, expires_at
    )
    VALUES (
        p_agent_id,
        v_task.task_id,
        'claim-' || v_task.attempt_count,
        v_branch,
        'working',
        LEAST(p_lease_seconds, 600),
        now(),
        now() + make_interval(secs => LEAST(p_lease_seconds, 600))
    )
    ON CONFLICT ON CONSTRAINT agent_heartbeats_pkey DO UPDATE
    SET session_id   = EXCLUDED.session_id,
        branch       = EXCLUDED.branch,
        status       = 'working',
        ttl_seconds  = EXCLUDED.ttl_seconds,
        last_seen_at = EXCLUDED.last_seen_at,
        expires_at   = EXCLUDED.expires_at;

    INSERT INTO flame_studio.task_events (
        project_id, task_id, actor_agent_id, event_type, idempotency_key, payload
    )
    VALUES (
        p_project_id,
        v_task.task_id,
        p_agent_id,
        'task_claimed',
        'claim:' || v_task.task_id || ':attempt:' || v_task.attempt_count,
        jsonb_build_object(
            'branch', v_branch,
            'base_sha', p_base_sha,
            'write_paths', to_jsonb(v_task.write_paths),
            'lease_expires_at', v_lease_until
        )
    );

    RETURN QUERY SELECT
        TRUE,
        v_task.task_id,
        v_branch,
        p_base_sha,
        v_task.write_paths,
        v_lease_until,
        'claimed';
END;
$$;

-- Renew worker heartbeat and extend path locks if agent still owns the active task.
CREATE OR REPLACE FUNCTION flame_studio.record_heartbeat(
    p_agent_id    TEXT,
    p_task_id     TEXT,
    p_session_id  TEXT,
    p_branch      TEXT,
    p_ttl_seconds INTEGER DEFAULT 600,
    p_host_meta   JSONB DEFAULT '{}'::jsonb
)
RETURNS TABLE(
    accepted   BOOLEAN,
    expires_at TIMESTAMPTZ,
    reason     TEXT
)
LANGUAGE plpgsql
AS $$
DECLARE
    v_task       flame_studio.tasks%ROWTYPE;
    v_expires_at TIMESTAMPTZ;
BEGIN
    IF p_ttl_seconds <= 0 THEN
        RAISE EXCEPTION 'p_ttl_seconds must be positive';
    END IF;

    SELECT * INTO v_task
    FROM flame_studio.tasks t
    WHERE t.task_id = p_task_id
    FOR UPDATE;

    IF NOT FOUND THEN
        RETURN QUERY SELECT FALSE, NULL::TIMESTAMPTZ, 'task_not_found';
        RETURN;
    END IF;

    IF v_task.status <> 'active' THEN
        RETURN QUERY SELECT FALSE, NULL::TIMESTAMPTZ, 'task_not_active';
        RETURN;
    END IF;

    IF v_task.owner_agent_id IS DISTINCT FROM p_agent_id THEN
        RETURN QUERY SELECT FALSE, NULL::TIMESTAMPTZ, 'not_task_owner';
        RETURN;
    END IF;

    v_expires_at := now() + make_interval(secs => p_ttl_seconds);

    INSERT INTO flame_studio.agent_heartbeats (
        agent_id, task_id, session_id, branch, status, ttl_seconds, last_seen_at, expires_at, host_meta
    )
    VALUES (
        p_agent_id, p_task_id, p_session_id, p_branch, 'working', p_ttl_seconds, now(), v_expires_at, COALESCE(p_host_meta, '{}'::jsonb)
    )
    ON CONFLICT ON CONSTRAINT agent_heartbeats_pkey DO UPDATE
    SET session_id   = EXCLUDED.session_id,
        branch       = EXCLUDED.branch,
        status       = 'working',
        ttl_seconds  = EXCLUDED.ttl_seconds,
        last_seen_at = EXCLUDED.last_seen_at,
        expires_at   = EXCLUDED.expires_at,
        host_meta    = EXCLUDED.host_meta;

    UPDATE flame_studio.task_locks l
    SET lease_expires_at = GREATEST(l.lease_expires_at, v_expires_at)
    WHERE l.task_id = p_task_id
      AND l.owner_agent_id = p_agent_id;

    INSERT INTO flame_studio.task_events (
        project_id, task_id, actor_agent_id, event_type, idempotency_key, payload
    )
    VALUES (
        v_task.project_id,
        p_task_id,
        p_agent_id,
        'heartbeat_renewed',
        NULL,
        jsonb_build_object('session_id', p_session_id, 'expires_at', v_expires_at)
    );

    RETURN QUERY SELECT TRUE, v_expires_at, 'renewed';
END;
$$;

-- Crash/stall recovery: block stale active tasks and release expired path locks.
-- Before re-queuing, the dispatcher inspects the existing branch on GitHub.
CREATE OR REPLACE FUNCTION flame_studio.reap_stale_tasks(
    p_project_id TEXT,
    p_actor_id   TEXT DEFAULT 'neon'
)
RETURNS TABLE(
    reaped_task_id TEXT,
    previous_owner TEXT,
    branch         TEXT,
    reason         TEXT
)
LANGUAGE plpgsql
AS $$
DECLARE
    v_row RECORD;
BEGIN
    PERFORM pg_advisory_xact_lock(hashtext('flame_studio:' || p_project_id));

    FOR v_row IN
        SELECT t.task_id, t.owner_agent_id, t.branch, t.attempt_count
        FROM flame_studio.tasks t
        LEFT JOIN flame_studio.agent_heartbeats hb
          ON hb.task_id = t.task_id
         AND hb.agent_id = t.owner_agent_id
        WHERE t.project_id = p_project_id
          AND t.status = 'active'
          AND (
              (hb.expires_at IS NOT NULL AND hb.expires_at < now())
              OR (hb.expires_at IS NULL AND t.claimed_at IS NOT NULL AND t.claimed_at + interval '10 minutes' < now())
              OR EXISTS (
                  SELECT 1
                  FROM flame_studio.task_locks l
                  WHERE l.task_id = t.task_id
                    AND l.lease_expires_at < now()
              )
          )
        FOR UPDATE OF t
    LOOP
        UPDATE flame_studio.tasks t
        SET status       = 'blocked',
            block_reason = 'heartbeat_or_lease_expired',
            updated_at   = now()
        WHERE t.task_id = v_row.task_id;

        UPDATE flame_studio.agent_heartbeats hb
        SET status = 'stalled'
        WHERE hb.task_id = v_row.task_id
          AND hb.agent_id = v_row.owner_agent_id;

        DELETE FROM flame_studio.task_locks l
        WHERE l.task_id = v_row.task_id;

        INSERT INTO flame_studio.task_events (
            project_id, task_id, actor_agent_id, event_type, idempotency_key, payload
        )
        VALUES (
            p_project_id,
            v_row.task_id,
            p_actor_id,
            'task_reaped',
            'reap:' || v_row.task_id || ':attempt:' || v_row.attempt_count,
            jsonb_build_object(
                'previous_owner', v_row.owner_agent_id,
                'branch', v_row.branch,
                'requires_github_branch_check', TRUE
            )
        )
        ON CONFLICT (idempotency_key) DO NOTHING;

        reaped_task_id := v_row.task_id;
        previous_owner := v_row.owner_agent_id;
        branch := v_row.branch;
        reason := 'heartbeat_or_lease_expired';
        RETURN NEXT;
    END LOOP;
END;
$$;

-- Idempotently move an active task to review upon PR creation/update.
-- Locks stay active during review until merge/close.
CREATE OR REPLACE FUNCTION flame_studio.submit_pr(
    p_task_id   TEXT,
    p_agent_id  TEXT,
    p_head_sha  TEXT,
    p_pr_number INTEGER,
    p_pr_url    TEXT,
    p_checks    JSONB DEFAULT '[]'::jsonb,
    p_artifacts JSONB DEFAULT '[]'::jsonb
)
RETURNS TABLE(
    accepted         BOOLEAN,
    status           TEXT,
    already_recorded BOOLEAN,
    reason           TEXT
)
LANGUAGE plpgsql
AS $$
DECLARE
    v_task flame_studio.tasks%ROWTYPE;
    v_key  TEXT := 'submit_pr:' || p_task_id || ':' || p_head_sha;
    v_art  JSONB;
BEGIN
    SELECT * INTO v_task
    FROM flame_studio.tasks t
    WHERE t.task_id = p_task_id
    FOR UPDATE;

    IF NOT FOUND THEN
        RETURN QUERY SELECT FALSE, NULL::TEXT, FALSE, 'task_not_found';
        RETURN;
    END IF;

    IF EXISTS (SELECT 1 FROM flame_studio.task_events e WHERE e.idempotency_key = v_key) THEN
        RETURN QUERY SELECT TRUE, v_task.status, TRUE, 'duplicate_submit_pr_ignored';
        RETURN;
    END IF;

    IF v_task.status NOT IN ('active', 'review') THEN
        RETURN QUERY SELECT FALSE, v_task.status, FALSE, 'invalid_status_for_pr';
        RETURN;
    END IF;

    IF v_task.owner_agent_id IS DISTINCT FROM p_agent_id THEN
        RETURN QUERY SELECT FALSE, v_task.status, FALSE, 'not_task_owner';
        RETURN;
    END IF;

    UPDATE flame_studio.tasks t
    SET status     = 'review',
        head_sha   = p_head_sha,
        pr_number  = p_pr_number,
        pr_url     = p_pr_url,
        updated_at = now()
    WHERE t.task_id = p_task_id
    RETURNING * INTO v_task;

    UPDATE flame_studio.agent_heartbeats hb
    SET status = 'idle'
    WHERE hb.task_id = p_task_id
      AND hb.agent_id = p_agent_id;

    IF p_artifacts IS NOT NULL AND jsonb_typeof(p_artifacts) = 'array' THEN
        FOR v_art IN SELECT * FROM jsonb_array_elements(p_artifacts) LOOP
            INSERT INTO flame_studio.artifacts (
                project_id, task_id, kind, path, git_sha, sha256, metadata
            )
            VALUES (
                v_task.project_id,
                p_task_id,
                COALESCE(v_art->>'kind', 'file'),
                v_art->>'path',
                p_head_sha,
                v_art->>'sha256',
                COALESCE(v_art->'metadata', '{}'::jsonb)
            )
            ON CONFLICT (task_id, path, git_sha) DO NOTHING;
        END LOOP;
    END IF;

    INSERT INTO flame_studio.task_events (
        project_id, task_id, actor_agent_id, event_type, idempotency_key, payload
    )
    VALUES (
        v_task.project_id,
        p_task_id,
        p_agent_id,
        'pr_submitted',
        v_key,
        jsonb_build_object(
            'head_sha', p_head_sha,
            'pr_number', p_pr_number,
            'pr_url', p_pr_url,
            'checks', COALESCE(p_checks, '[]'::jsonb)
        )
    );

    RETURN QUERY SELECT TRUE, v_task.status, FALSE, 'submitted_for_review';
END;
$$;

-- Record an independent review and complete the task on merge.
CREATE OR REPLACE FUNCTION flame_studio.record_review_and_complete(
    p_task_id     TEXT,
    p_reviewer_id TEXT,
    p_head_sha    TEXT,
    p_verdict     TEXT,
    p_merge_sha   TEXT DEFAULT NULL,
    p_checks      JSONB DEFAULT '[]'::jsonb,
    p_notes       TEXT DEFAULT NULL
)
RETURNS TABLE(
    accepted         BOOLEAN,
    new_status       TEXT,
    already_recorded BOOLEAN,
    reason           TEXT
)
LANGUAGE plpgsql
AS $$
DECLARE
    v_task flame_studio.tasks%ROWTYPE;
    v_key  TEXT;
BEGIN
    IF p_verdict NOT IN ('approved', 'changes_requested', 'commented') THEN
        RAISE EXCEPTION 'Invalid verdict: %', p_verdict;
    END IF;

    SELECT * INTO v_task
    FROM flame_studio.tasks t
    WHERE t.task_id = p_task_id
    FOR UPDATE;

    IF NOT FOUND THEN
        RETURN QUERY SELECT FALSE, NULL::TEXT, FALSE, 'task_not_found';
        RETURN;
    END IF;

    IF v_task.owner_agent_id = p_reviewer_id THEN
        RETURN QUERY SELECT FALSE, v_task.status, FALSE, 'reviewer_must_differ_from_author';
        RETURN;
    END IF;

    IF p_head_sha IS NULL OR v_task.head_sha IS DISTINCT FROM p_head_sha THEN
        RETURN QUERY SELECT FALSE, v_task.status, FALSE, 'stale_review_head';
        RETURN;
    END IF;

    v_key := 'review:' || p_task_id || ':' || p_head_sha || ':' || p_reviewer_id
             || ':' || p_verdict || ':' || COALESCE(p_merge_sha, 'none');

    IF EXISTS (SELECT 1 FROM flame_studio.task_events e WHERE e.idempotency_key = v_key) THEN
        RETURN QUERY SELECT TRUE, v_task.status, TRUE, 'duplicate_review_ignored';
        RETURN;
    END IF;

    IF v_task.status NOT IN ('review', 'done') THEN
        RETURN QUERY SELECT FALSE, v_task.status, FALSE, 'task_not_in_review';
        RETURN;
    END IF;

    IF v_task.status = 'done' THEN
        RETURN QUERY SELECT TRUE, 'done', TRUE, 'task_already_done';
        RETURN;
    END IF;

    INSERT INTO flame_studio.reviews (
        project_id, task_id, pr_number, head_sha, author_agent_id, reviewer_agent_id, verdict, checks, notes
    )
    VALUES (
        v_task.project_id,
        p_task_id,
        v_task.pr_number,
        p_head_sha,
        v_task.owner_agent_id,
        p_reviewer_id,
        p_verdict,
        COALESCE(p_checks, '[]'::jsonb),
        p_notes
    )
    ON CONFLICT (task_id, head_sha, reviewer_agent_id) DO UPDATE
    SET verdict    = EXCLUDED.verdict,
        checks     = EXCLUDED.checks,
        notes      = EXCLUDED.notes,
        created_at = now();

    IF p_verdict = 'approved' AND p_merge_sha IS NOT NULL THEN
        UPDATE flame_studio.tasks t
        SET status       = 'done',
            merge_sha    = p_merge_sha,
            completed_at = now(),
            updated_at   = now()
        WHERE t.task_id = p_task_id
        RETURNING * INTO v_task;

        DELETE FROM flame_studio.task_locks l
        WHERE l.task_id = p_task_id;

        UPDATE flame_studio.agent_heartbeats hb
        SET status = 'finished'
        WHERE hb.task_id = p_task_id;
    ELSIF p_verdict = 'changes_requested' THEN
        UPDATE flame_studio.tasks t
        SET status     = 'active',
            updated_at = now()
        WHERE t.task_id = p_task_id
        RETURNING * INTO v_task;
    END IF;

    INSERT INTO flame_studio.task_events (
        project_id, task_id, actor_agent_id, event_type, idempotency_key, payload
    )
    VALUES (
        v_task.project_id,
        p_task_id,
        p_reviewer_id,
        CASE WHEN v_task.status = 'done' THEN 'task_completed' ELSE 'review_recorded' END,
        v_key,
        jsonb_build_object(
            'head_sha', p_head_sha,
            'verdict', p_verdict,
            'merge_sha', p_merge_sha
        )
    );

    RETURN QUERY SELECT TRUE, v_task.status, FALSE, 'recorded';
END;
$$;

-- Record CAS-checked GitHub tasks.json synchronization watermark.
CREATE OR REPLACE FUNCTION flame_studio.sync_github_status(
    p_project_id     TEXT,
    p_tasks_json_sha TEXT,
    p_actor_id       TEXT DEFAULT 'neon',
    p_payload        JSONB DEFAULT '{}'::jsonb
)
RETURNS BOOLEAN
LANGUAGE plpgsql
AS $$
DECLARE
    v_key TEXT := 'github_sync:' || p_project_id || ':' || p_tasks_json_sha;
BEGIN
    UPDATE flame_studio.projects p
    SET tasks_json_sha = p_tasks_json_sha,
        last_synced_at = now(),
        updated_at     = now()
    WHERE p.project_id = p_project_id;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Unknown project_id: %', p_project_id;
    END IF;

    INSERT INTO flame_studio.task_events (
        project_id, task_id, actor_agent_id, event_type, idempotency_key, payload
    )
    VALUES (
        p_project_id,
        NULL,
        p_actor_id,
        'github_synced',
        v_key,
        COALESCE(p_payload, '{}'::jsonb) || jsonb_build_object('tasks_json_sha', p_tasks_json_sha)
    )
    ON CONFLICT (idempotency_key) DO NOTHING;

    RETURN TRUE;
END;
$$;

COMMIT;
