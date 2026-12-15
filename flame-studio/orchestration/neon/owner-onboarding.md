# Инструкция для владельца: подключение Neon и авторизация

Этот документ предназначен для владельца аккаунта Neon / репозитория `vdoma88/prod`. Ни один шаг ниже не создаёт платных ресурсов и не изменяет рабочую базу сайта.

---

## Шаг 1. Подготовьте изолированный проект или dev-ветку в Neon

1. Откройте [Neon Console](https://console.neon.tech) и войдите в свой аккаунт.
2. **Проверьте тариф и лимиты:** используйте существующий проект на **Free Tier** либо создайте отдельный проект `flame-studio-orchestration` на бесплатном тарифе (не подключайте платные add-on'ы и не увеличивайте compute без необходимости).
3. Если используется существующий проект с другими данными:
   - Создайте **отдельную ветку базы данных** `flame-studio-dev` (ответвление от `main` или пустой ветки) специально для проверки миграций `FS-003`.
   - Никогда не тестируйте первичные миграции и автотесты напрямую на рабочей ветке `main` боевого проекта.

---

## Шаг 2. Создайте ограниченную роль БД (рекомендуется для диспетчера)

Для работы отдельного диспетчера рекомендуется роль без прав `SUPERUSER` и без доступа к чужим таблицам (замените `<STRONG_PASSWORD>` на сгенерированный пароль; в Git его не записывайте):

```sql
-- Выполнять от имени владельца БД на целевой ветке:
CREATE ROLE flame_studio_dispatcher LOGIN PASSWORD '<STRONG_PASSWORD>';

CREATE SCHEMA IF NOT EXISTS flame_studio;
GRANT USAGE, CREATE ON SCHEMA flame_studio TO flame_studio_dispatcher;
GRANT ALL PRIVILEGES ON ALL TABLES IN SCHEMA flame_studio TO flame_studio_dispatcher;
GRANT ALL PRIVILEGES ON ALL SEQUENCES IN SCHEMA flame_studio TO flame_studio_dispatcher;
ALTER DEFAULT PRIVILEGES IN SCHEMA flame_studio
    GRANT ALL ON TABLES TO flame_studio_dispatcher;
ALTER DEFAULT PRIVILEGES IN SCHEMA flame_studio
    GRANT ALL ON SEQUENCES TO flame_studio_dispatcher;
```

Роль `flame_studio_dispatcher` видит только схему `flame_studio` и не может изменять схему `public` или таблицы школы.

---

## Шаг 3. Авторизуйте Antigravity и Codex

Выберите один из способов (подробные фрагменты конфигов — в [mcp-setup.md](mcp-setup.md)):

1. **Через OAuth (проще для интерактивной работы):**
   - Добавьте `"url": "https://mcp.neon.tech/mcp"` в `%USERPROFILE%\.gemini\config\mcp_config.json` (Antigravity) и `~/.codex/config.toml` (Codex).
   - Перезапустите клиент / выполните `codex mcp login neon` и подтвердите вход в браузере.
2. **Через Neon API Key (проще для автоматизации и диспетчера):**
   - В Neon Console откройте **Settings → API keys → Create new API key** (название, например, `flame-studio-local`).
   - Скопируйте ключ **один раз** и сохраните только локально:
     - в `%USERPROFILE%\.gemini\config\mcp_config.json` в секцию `headers.Authorization` для Antigravity;
     - в переменную окружения `NEON_API_KEY` для Codex и диспетчера.
   - Убедитесь, что `git status` в `prod` не содержит локальных конфигов.

---

## Шаг 4. Проверьте подключение и прогоните миграции на `flame-studio-dev`

1. Убедитесь, что агенты видят только dev-ветку `flame-studio-dev` через `list_projects`.
2. После согласования с координатором примените файлы строго по порядку **на ветке `flame-studio-dev`**:
   - [migrations/001_init_schema.sql](migrations/001_init_schema.sql)
   - [migrations/002_orchestration_functions.sql](migrations/002_orchestration_functions.sql)
   - [migrations/003_seed_flame_studio.sql](migrations/003_seed_flame_studio.sql)
3. Запустите набор проверок [tests/verify_schema_and_mechanisms.sql](tests/verify_schema_and_mechanisms.sql) — он выполняется внутри `BEGIN; ... ROLLBACK;` и проверяет все 9 таблиц и все 8 механизмов без сохранения мусорных строк.
4. При необходимости отката используйте [rollback.md](rollback.md) или просто удалите dev-ветку `flame-studio-dev` в Neon Console.

---

## Шаг 5. Переключение источника истины (отдельное решение координатора)

- Пока шаги 1–4 не пройдены и координатор не объявил cutover, источником статусов остаётся [orchestration/tasks.json](../tasks.json).
- После успешного прогона тестов на dev-ветке владелец и координатор согласуют перенос схемы на основную ветку Neon и перевод поля `projects.source_of_truth` в `'neon'` с зеркалированием статусов в `tasks.json`.
