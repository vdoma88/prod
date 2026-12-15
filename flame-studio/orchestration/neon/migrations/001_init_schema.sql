-- Flame Studio (FS-003): Isolated orchestration schema in Neon PostgreSQL
-- Target schema: flame_studio (9 tables + append-only audit trigger)
-- Safe for shared clusters: touches ONLY schema flame_studio.

BEGIN;

CREATE SCHEMA IF NOT EXISTS flame_studio;

-- 1. projects: tracked repositories and source-of-truth mode
CREATE TABLE flame_studio.projects (
    project_id      TEXT PRIMARY KEY,
    slug            TEXT NOT NULL UNIQUE,
    repo            TEXT NOT NULL,
    base_branch     TEXT NOT NULL,
    root_path       TEXT NOT NULL DEFAULT 'flame-studio/',
    source_of_truth TEXT NOT NULL DEFAULT 'tasks_json'
                    CHECK (source_of_truth IN ('tasks_json', 'neon')),
    tasks_json_sha  TEXT,
    last_synced_at  TIMESTAMPTZ,
    created_at      TIMESTAMPTZ NOT NULL DEFAULT now(),
    updated_at      TIMESTAMPTZ NOT NULL DEFAULT now()
);

-- 2. agents: registered executors and coordinator roles
CREATE TABLE flame_studio.agents (
    agent_id      TEXT PRIMARY KEY,
    display_name  TEXT NOT NULL,
    role          TEXT NOT NULL,
    capabilities  JSONB NOT NULL DEFAULT '[]'::jsonb,
    status        TEXT NOT NULL DEFAULT 'online'
                  CHECK (status IN ('online', 'offline', 'paused')),
    created_at    TIMESTAMPTZ NOT NULL DEFAULT now()
);

-- 3. tasks: task queue mirroring and extending orchestration/tasks.json
CREATE TABLE flame_studio.tasks (
    task_id            TEXT PRIMARY KEY,
    project_id         TEXT NOT NULL REFERENCES flame_studio.projects(project_id) ON DELETE CASCADE,
    status             TEXT NOT NULL
                       CHECK (status IN ('queued', 'active', 'review', 'blocked', 'done')),
    priority           INTEGER NOT NULL DEFAULT 100,
    suggested_agent_id TEXT REFERENCES flame_studio.agents(agent_id),
    owner_agent_id     TEXT REFERENCES flame_studio.agents(agent_id),
    branch             TEXT,
    write_paths        TEXT[] NOT NULL CHECK (cardinality(write_paths) > 0),
    acceptance         TEXT NOT NULL,
    base_sha           TEXT,
    head_sha           TEXT,
    merge_sha          TEXT,
    pr_number          INTEGER,
    pr_url             TEXT,
    block_reason       TEXT,
    attempt_count      INTEGER NOT NULL DEFAULT 0 CHECK (attempt_count >= 0),
    claimed_at         TIMESTAMPTZ,
    completed_at       TIMESTAMPTZ,
    created_at         TIMESTAMPTZ NOT NULL DEFAULT now(),
    updated_at         TIMESTAMPTZ NOT NULL DEFAULT now(),
    CONSTRAINT tasks_active_review_owner_chk CHECK (
        status NOT IN ('active', 'review')
        OR (owner_agent_id IS NOT NULL AND branch IS NOT NULL)
    )
);

CREATE INDEX idx_tasks_project_status_priority
    ON flame_studio.tasks (project_id, status, priority, created_at);

-- 4. task_dependencies: directed acyclic dependency edges
CREATE TABLE flame_studio.task_dependencies (
    project_id         TEXT NOT NULL REFERENCES flame_studio.projects(project_id) ON DELETE CASCADE,
    task_id            TEXT NOT NULL REFERENCES flame_studio.tasks(task_id) ON DELETE CASCADE,
    depends_on_task_id TEXT NOT NULL REFERENCES flame_studio.tasks(task_id) ON DELETE CASCADE,
    PRIMARY KEY (task_id, depends_on_task_id),
    CONSTRAINT task_dependencies_no_self_chk CHECK (task_id <> depends_on_task_id)
);

CREATE INDEX idx_task_dependencies_depends_on
    ON flame_studio.task_dependencies (depends_on_task_id);

-- 5. task_locks: active path-prefix leases preventing concurrent edit conflicts
CREATE TABLE flame_studio.task_locks (
    lock_id          BIGSERIAL PRIMARY KEY,
    project_id       TEXT NOT NULL REFERENCES flame_studio.projects(project_id) ON DELETE CASCADE,
    path_prefix      TEXT NOT NULL,
    task_id          TEXT NOT NULL REFERENCES flame_studio.tasks(task_id) ON DELETE CASCADE,
    owner_agent_id   TEXT NOT NULL REFERENCES flame_studio.agents(agent_id),
    acquired_at      TIMESTAMPTZ NOT NULL DEFAULT now(),
    lease_expires_at TIMESTAMPTZ NOT NULL,
    UNIQUE (project_id, path_prefix)
);

CREATE INDEX idx_task_locks_task_id
    ON flame_studio.task_locks (task_id);

CREATE INDEX idx_task_locks_expires_at
    ON flame_studio.task_locks (project_id, lease_expires_at);

-- 6. task_events: append-only audit log with idempotency protection
CREATE TABLE flame_studio.task_events (
    event_id        BIGSERIAL PRIMARY KEY,
    project_id      TEXT NOT NULL REFERENCES flame_studio.projects(project_id) ON DELETE CASCADE,
    task_id         TEXT REFERENCES flame_studio.tasks(task_id) ON DELETE CASCADE,
    actor_agent_id  TEXT NOT NULL REFERENCES flame_studio.agents(agent_id),
    event_type      TEXT NOT NULL,
    idempotency_key TEXT UNIQUE,
    payload         JSONB NOT NULL DEFAULT '{}'::jsonb,
    created_at      TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE INDEX idx_task_events_task_created
    ON flame_studio.task_events (task_id, created_at);

CREATE OR REPLACE FUNCTION flame_studio.forbid_task_events_mutation()
RETURNS TRIGGER
LANGUAGE plpgsql
AS $$
BEGIN
    RAISE EXCEPTION 'flame_studio.task_events is append-only (% is forbidden)', TG_OP;
END;
$$;

CREATE TRIGGER trg_task_events_append_only
    BEFORE UPDATE OR DELETE ON flame_studio.task_events
    FOR EACH ROW
    EXECUTE FUNCTION flame_studio.forbid_task_events_mutation();

-- 7. artifacts: registered outputs, reports, and media references per task
CREATE TABLE flame_studio.artifacts (
    artifact_id BIGSERIAL PRIMARY KEY,
    project_id  TEXT NOT NULL REFERENCES flame_studio.projects(project_id) ON DELETE CASCADE,
    task_id     TEXT NOT NULL REFERENCES flame_studio.tasks(task_id) ON DELETE CASCADE,
    kind        TEXT NOT NULL,
    path        TEXT NOT NULL,
    git_sha     TEXT,
    sha256      TEXT,
    metadata    JSONB NOT NULL DEFAULT '{}'::jsonb,
    created_at  TIMESTAMPTZ NOT NULL DEFAULT now(),
    UNIQUE (task_id, path, git_sha)
);

CREATE INDEX idx_artifacts_task_id
    ON flame_studio.artifacts (task_id);

-- 8. reviews: independent review verdicts (author cannot review own task)
CREATE TABLE flame_studio.reviews (
    review_id         BIGSERIAL PRIMARY KEY,
    project_id        TEXT NOT NULL REFERENCES flame_studio.projects(project_id) ON DELETE CASCADE,
    task_id           TEXT NOT NULL REFERENCES flame_studio.tasks(task_id) ON DELETE CASCADE,
    pr_number         INTEGER,
    head_sha          TEXT NOT NULL,
    author_agent_id   TEXT NOT NULL REFERENCES flame_studio.agents(agent_id),
    reviewer_agent_id TEXT NOT NULL REFERENCES flame_studio.agents(agent_id),
    verdict           TEXT NOT NULL
                      CHECK (verdict IN ('approved', 'changes_requested', 'commented')),
    checks            JSONB NOT NULL DEFAULT '[]'::jsonb,
    notes             TEXT,
    created_at        TIMESTAMPTZ NOT NULL DEFAULT now(),
    CONSTRAINT reviews_independent_reviewer_chk CHECK (reviewer_agent_id <> author_agent_id),
    UNIQUE (task_id, head_sha, reviewer_agent_id)
);

CREATE INDEX idx_reviews_task_id
    ON flame_studio.reviews (task_id, created_at DESC);

-- 9. agent_heartbeats: liveness tracking for active sessions and crash recovery
CREATE TABLE flame_studio.agent_heartbeats (
    agent_id     TEXT NOT NULL REFERENCES flame_studio.agents(agent_id) ON DELETE CASCADE,
    task_id      TEXT NOT NULL REFERENCES flame_studio.tasks(task_id) ON DELETE CASCADE,
    session_id   TEXT NOT NULL,
    branch       TEXT NOT NULL,
    status       TEXT NOT NULL DEFAULT 'working'
                 CHECK (status IN ('working', 'idle', 'stalled', 'finished')),
    ttl_seconds  INTEGER NOT NULL DEFAULT 600 CHECK (ttl_seconds > 0),
    last_seen_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    expires_at   TIMESTAMPTZ NOT NULL,
    host_meta    JSONB NOT NULL DEFAULT '{}'::jsonb,
    PRIMARY KEY (agent_id, task_id)
);

CREATE INDEX idx_agent_heartbeats_expires_at
    ON flame_studio.agent_heartbeats (status, expires_at);

COMMIT;
