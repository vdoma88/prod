-- Flame Studio (FS-003): Initial idempotent seed mirroring orchestration/tasks.json
-- Keep source_of_truth = 'tasks_json' until owner & coordinator approve cutover.

BEGIN;

INSERT INTO flame_studio.projects (
    project_id, slug, repo, base_branch, root_path, source_of_truth
)
VALUES (
    'flame-studio',
    'flame-studio',
    'vdoma88/prod',
    'codex/flame-studio-bootstrap',
    'flame-studio/',
    'tasks_json'
)
ON CONFLICT (project_id) DO NOTHING;

INSERT INTO flame_studio.agents (agent_id, display_name, role, capabilities, status)
VALUES
    ('codex',       'Codex',       'Core C++20, audio, export, tests, coordinator', '["cpp20","cmake","audio","export","review"]'::jsonb, 'online'),
    ('antigravity', 'Antigravity', 'Render engine, 3D/shaders, lessons, orchestration', '["cpp20","opengl","glsl","lessons","neon"]'::jsonb, 'online'),
    ('neon',        'Neon',        'Dispatcher and state synchronization', '["dispatch","locks","github_sync"]'::jsonb, 'online')
ON CONFLICT (agent_id) DO NOTHING;

INSERT INTO flame_studio.tasks (
    task_id, project_id, status, priority, suggested_agent_id, owner_agent_id, branch,
    write_paths, acceptance, head_sha, pr_number, pr_url
)
VALUES
    (
        'FS-001', 'flame-studio', 'review', 10, 'codex', 'codex', 'codex/flame-studio-bootstrap',
        ARRAY['include/flame/', 'tests/', 'CMakeLists.txt'],
        'Сборка и CTest в Release, границы 90 с',
        NULL, 110, 'https://github.com/vdoma88/prod/pull/110'
    ),
    (
        'FS-003', 'flame-studio', 'active', 20, 'antigravity', 'antigravity', 'flame/FS-003-antigravity',
        ARRAY['orchestration/neon/'],
        'Инструкция Neon MCP, проект SQL для 9 таблиц в схеме flame_studio и тесты на одноразовой базе.',
        NULL, NULL, NULL
    ),
    (
        'FS-010', 'flame-studio', 'queued', 30, 'antigravity', NULL, NULL,
        ARRAY['src/render/'],
        '300 кадров RGB24 1920x1080, метки на кадрах 30 и 270, video.rgb без заголовка',
        NULL, NULL, NULL
    ),
    (
        'FS-020', 'flame-studio', 'queued', 30, 'codex', NULL, NULL,
        ARRAY['src/audio/'],
        'PCM s16le stereo 48 кГц, 480000 отсчётов на канал, сигналы на 48000 и 432000',
        NULL, NULL, NULL
    ),
    (
        'FS-030', 'flame-studio', 'review', 25, 'antigravity', 'antigravity', 'flame/FS-030-antigravity',
        ARRAY['lessons/1.7/'],
        'Текст и WebVTT на 90 с, сверка с куратором, отсутствие пересечений субтитров',
        '5ec2508933e80d1de14188e9ff9646799180a99d', 111, 'https://github.com/vdoma88/prod/pull/111'
    ),
    (
        'FS-040', 'flame-studio', 'queued', 40, 'codex', NULL, NULL,
        ARRAY['src/export/', 'CMakeLists.txt', 'tests/export/'],
        'Собрать пробу M1, проверить обе метки после декодирования',
        NULL, NULL, NULL
    ),
    (
        'FS-050', 'flame-studio', 'queued', 50, 'antigravity', NULL, NULL,
        ARRAY['lessons/1.7/', 'src/render/', 'src/audio/', 'CMakeLists.txt'],
        'Пилот M2, отчёт и одобрение автора',
        NULL, NULL, NULL
    )
ON CONFLICT (task_id) DO NOTHING;

INSERT INTO flame_studio.task_dependencies (project_id, task_id, depends_on_task_id)
VALUES
    ('flame-studio', 'FS-010', 'FS-001'),
    ('flame-studio', 'FS-020', 'FS-001'),
    ('flame-studio', 'FS-040', 'FS-010'),
    ('flame-studio', 'FS-040', 'FS-020'),
    ('flame-studio', 'FS-050', 'FS-030'),
    ('flame-studio', 'FS-050', 'FS-040')
ON CONFLICT (task_id, depends_on_task_id) DO NOTHING;

INSERT INTO flame_studio.task_events (
    project_id, task_id, actor_agent_id, event_type, idempotency_key, payload
)
VALUES (
    'flame-studio',
    NULL,
    'neon',
    'seed_initialized',
    'seed:flame-studio:v1',
    '{"source_of_truth":"tasks_json"}'::jsonb
)
ON CONFLICT (idempotency_key) DO NOTHING;

COMMIT;
