# Архитектура диспетчера оркестрации Flame Studio

Диспетчер — это отдельный лёгкий сервис-координатор (CLI/демон на Python или TypeScript/Node, запускаемый отдельно от агентов), который связывает **Neon PostgreSQL (`flame_studio`)**, **GitHub (`vdoma88/prod`)** и исполнителей (**Codex**, **Antigravity**).

---

## 1. Общая схема взаимодействия

```
+----------------------+        +----------------------------+        +---------------------------+
|   GitHub Repository  | <----> |   GitHub Sync Adapter      | <----> |     Dispatcher Core       |
| vdoma88/prod         |  PRs,  |  - проверка веток/SHA      |        | - цикл выдачи задач       |
| - flame-studio/      |  merge |  - вебхук / поллинг        |        | - сбор просрочек (reaper) |
| - tasks.json (mirror)|        |  - CAS-запись tasks.json   |        | - маршрутизация событий   |
+----------------------+        +----------------------------+        +-------------+-------------+
                                                                                    |
                                                                   SQL (транзакции) |
                                                                                    v
+----------------------+        +----------------------------+        +---------------------------+
|   Codex Runner       | <----> |    Agent Heartbeat API     | <----> |  Neon PostgreSQL          |
| (C++, audio, export) |        |  - claim_next_task()       |        |  Схема: flame_studio.*    |
+----------------------+        |  - record_heartbeat()      |        |  9 изолированных таблиц   |
|  Antigravity Runner  | <----> |  - submit_pr()             |        |  (projects, tasks, locks, |
| (render, scenes, 1.7)|        |  - record_review_...()     |        |   events, reviews, ...)   |
+----------------------+        +----------------------------+        +---------------------------+
```

---

## 2. Машина состояний задачи

```
                 +----------------------------------+
                 |  reap_stale_tasks() / blocker    |
                 v                                  |
  [queued] ---> [active] ---> [review] ---> [done]  |
     ^             |             |                  |
     |             +-------------+------------------+
     |                           | (changes_requested / PR closed)
     +-------- (manual/verified resume after inspecting GitHub branch) --- [blocked]
```

- **`queued`**: ожидает выполнения; проверяется готовность зависимостей (`depends_on = done`) и отсутствие конфликтов по путям.
- **`active`**: атомарно закреплена за одним исполнителем, удерживает `task_locks` и обновляет `agent_heartbeats`.
- **`review`**: открыт PR (`pr_number`, `head_sha`), блокировки путей **продолжают действовать**, пока PR не принят и не слит (`merge_sha`), чтобы другой агент не сломал базу слияния.
- **`blocked`**: остановлена при таймауте heartbeat, конфликте или внешнем блокере; требует проверки уже существующей ветки в GitHub перед возобновлением (запрещено создавать дубль ветки/задачи).
- **`done`**: независимый ревьюер (`reviewer_agent_id <> author_agent_id`) подтвердил `approved`, зафиксирован `merge_sha`, все `task_locks` освобождены, дочерние задачи разблокированы.

---

## 3. Реализация 8 обязательных механизмов

| Механизм | Реализация в Neon (`migrations/002_orchestration_functions.sql`) | Инвариант |
|---|---|---|
| **1. Атомарное назначение задач** | `claim_next_task(...)`: транзакция с `pg_advisory_xact_lock(hashtext('flame_studio:' || project_id))` + `FOR UPDATE OF t SKIP LOCKED` | Два параллельных диспетчера или воркера никогда не получат одну задачу или конфликтующие пути |
| **2. Блокировка пересекающихся путей** | `normalize_path()` + сегментная `paths_overlap(a, b)` проверяются против `task_locks` и `tasks WHERE status IN ('active','review')` | `src/render/` конфликтует с `src/render/main.cpp` и `src/`, но **не** конфликтует с `src/renderer/` |
| **3. Heartbeat** | `record_heartbeat(agent_id, task_id, session_id, branch, ttl_seconds)`: проверяет, что задача `active` и принадлежит этому агенту, продлевает `expires_at` и `task_locks.lease_expires_at` | Чужой агент не может продлить или перехватить чужую аренду |
| **4. Восстановление после сбоев** | `reap_stale_tasks(project_id)`: находит задачи, у которых истёк heartbeat или все замки, переводит их в `blocked`, ставит `agent_heartbeats.status = 'stalled'`, удаляет просроченные `task_locks`, пишет событие | Зависшая задача не оставляет вечной блокировки путей и не перезапускается вслепую; перед рестартом диспетчер проверяет ветку в GitHub |
| **5. Защита от повторного выполнения** | `task_events.idempotency_key UNIQUE`, `reviews UNIQUE(task_id, head_sha, reviewer_agent_id)`, идемпотентные проверки в `submit_pr` и `record_review_and_complete` | Повторный вебхук/ретрай того же `head_sha` или `delivery_id` возвращает `already_recorded` без дубля событий и статусов |
| **6. Синхронизация с GitHub** | Диспетчер читает PR/ветки/SHA по GitHub API, вызывает `submit_pr` / `record_review_and_complete`, а при режиме зеркалирования обновляет `orchestration/tasks.json` с CAS по `projects.tasks_json_sha` и фиксирует `sync_github_status` | Состояние в Neon и `tasks.json` не расходятся при гонках обновлений |
| **7. Проверка зависимостей** | `assert_no_dependency_cycle(project_id)` (рекурсивный CTE) при создании/изменении графа + `NOT EXISTS (... dep.status <> 'done')` при выдаче | Циклы и задачи с незавершёнными зависимостями не могут перейти в `active` |
| **8. Журнал действий агентов** | Append-only таблица `flame_studio.task_events` + триггер `forbid_task_events_mutation()` на `BEFORE UPDATE OR DELETE` | Полная аудируемая история; ни агент, ни диспетчер не может подменить или удалить прошлые записи |

---

## 4. Цикл работы диспетчера (алгоритм тика)

1. **GitHub Pull/Webhook Sync:** проверить открытые PR в `codex/flame-studio-bootstrap`, обновить `submit_pr` и `record_review_and_complete` (после merge в базу).
2. **Stale Reaper:** вызвать `flame_studio.reap_stale_tasks('flame-studio')`; для переведённых в `blocked` задач проверить ветку в GitHub (`gh api`) и отметить причину.
3. **Dispatch Loop:** для каждого свободного агента (`codex`, `antigravity`) проверить лимит активных задач (`1` задача на одного исполнителя на ветку), запросить `base_sha = git rev-parse origin/codex/flame-studio-bootstrap`, вызвать `claim_next_task(...)`.
4. **Branch Provisioning:** если диспетчер получил задачу, убедиться в GitHub, что ветка `flame/<id>-<agent>` создана от `base_sha` (если ветка уже есть после сбоя — сверить её историю вместо пересоздания).
5. **Mirror to `tasks.json` (в переходный период):** при изменении статуса собрать проекцию `tasks.json` и записать в репозиторий только при совпадении текущего Git blob SHA (`tasks_json_sha`).

---

## 5. Переходный период и отказоустойчивость

- **До подключения Neon:** `tasks.json` — единственный канонический источник.
- **Dual-run после подключения:** Neon становится рабочим координатором после явного включения `projects.source_of_truth = 'neon'`, при этом каждое изменение состояния отражается в `tasks.json` (одной записью с проверкой SHA).
- **Если Neon временно недоступен:** диспетчер не выдаёт новых задач (fail-closed) и не допускает двойного назначения; координатор может в любой момент перевести работу обратно на ручной протокол `orchestration/README.md`.
