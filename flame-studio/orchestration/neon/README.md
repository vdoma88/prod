# Оркестрация Flame Studio через Neon PostgreSQL (`FS-003`)

Этот каталог содержит проект инфраструктуры оркестрации для совместной работы агентов **Codex**, **Antigravity** и диспетчера **Neon** над `flame-studio/`.

> **Текущий режим:** до подключения Neon MCP, проверки миграций на изолированной dev-ветке и явного решения координатора о переключении **единственным источником истины остаётся [orchestration/tasks.json](../tasks.json)**.
> Миграции из этого каталога **не применялись** на рабочей базе и **не изменяют** другие проекты и схемы.

---

## Состав каталога

| Путь | Назначение |
|---|---|
| [mcp-setup.md](mcp-setup.md) | Точная настройка Neon Remote MCP (`https://mcp.neon.tech/mcp`) для Antigravity и Codex CLI |
| [owner-onboarding.md](owner-onboarding.md) | Пошаговая инструкция для владельца по авторизации Neon, созданию dev-ветки и роли с минимальными правами |
| [dispatcher-architecture.md](dispatcher-architecture.md) | Архитектура отдельного диспетчера, автомата состояний и 8 защитных механизмов |
| [rollback.md](rollback.md) | Процедуры отката (Neon Instant Branch / PITR, обратные SQL-скрипты, возврат на `tasks.json`) |
| [migrations/001_init_schema.sql](migrations/001_init_schema.sql) | Создание изолированной схемы `flame_studio` и 9 таблиц с триггером неизменяемости журнала |
| [migrations/002_orchestration_functions.sql](migrations/002_orchestration_functions.sql) | SQL-функции атомарной выдачи, блокировок путей, heartbeat, recovery, идемпотентности и ревью |
| [migrations/003_seed_flame_studio.sql](migrations/003_seed_flame_studio.sql) | Идемпотентная начальная загрузка проекта `flame-studio`, агентов и очереди задач |
| [migrations/rollback_003_seed.sql](migrations/rollback_003_seed.sql) | Очистка тестовых/начальных данных `003` (только для одноразовой/dev-базы) |
| [migrations/rollback_002_functions.sql](migrations/rollback_002_functions.sql) | Удаление функций и триггера оркестрации `002` |
| [migrations/rollback_001_schema.sql](migrations/rollback_001_schema.sql) | Полное удаление изолированной схемы `flame_studio` |
| [tests/verify_schema_and_mechanisms.sql](tests/verify_schema_and_mechanisms.sql) | Самоочищающийся SQL-набор тестов (`BEGIN; ... ROLLBACK;`) для Neon dev-ветки / одноразовой БД |
| [tests/validate_neon_bundle.py](tests/validate_neon_bundle.py) | Локальная автономная проверка структуры SQL, отсутствия секретов, алгоритма путей и графа задач |

---

## Гарантии изоляции и безопасности

1. **Отдельная схема `flame_studio`:** все 9 таблиц, индексы, триггеры и PL/pgSQL-функции жёстко привязаны к `flame_studio.*`. Схема `public` и таблицы других проектов (`flame-app` и др.) не затрагиваются.
2. **Никаких секретов в Git:** ключи Neon API (`NEON_API_KEY`) и строки подключения передаются только через локальные конфиги пользователя или переменные окружения.
3. **Никаких платных ресурсов по умолчанию:** проверка выполняется на одноразовой локальной БД PostgreSQL или на изолированной ветке Neon Free Tier (`flame-studio-dev`).
4. **Порядок применения (только на dev/одноразовой БД до переключения):**
   1. `migrations/001_init_schema.sql`
   2. `migrations/002_orchestration_functions.sql`
   3. `migrations/003_seed_flame_studio.sql`
   4. `tests/verify_schema_and_mechanisms.sql` (откатывает собственные тестовые изменения сам)
