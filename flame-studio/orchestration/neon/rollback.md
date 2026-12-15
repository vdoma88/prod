# Сценарий отката оркестрации Neon (`flame_studio`)

Все объекты оркестрации изолированы внутри схемы `flame_studio`. Откат **никогда** не затрагивает схему `public` и базы других проектов.

---

## Вариант 1 • Штатный откат в Neon (Instant Branch / Point-in-Time Restore)

Если миграция или изменение тестируется или применяется в Neon, предпочтительный способ восстановления:

1. **На этапе тестирования (`flame-studio-dev`):**
   - Просто удалите ветку `flame-studio-dev` в Neon Console или пересоздайте её от родительской ветки. Это мгновенно и бесплатно.
2. **На основной ветке (после переключения):**
   - Используйте Neon **Time Travel / Branch Restore** на метку времени до применения проблемной миграции.
   - При необходимости верните `orchestration/tasks.json` в статус единственного источника (см. Вариант 3).

---

## Вариант 2 • Последовательный SQL-откат (в обратном порядке)

Выполнять строго от последнего шага к первому внутри целевой базы:

1. **Откат данных/сида `003` (только для одноразовой/dev-базы):**
   ```sh
   psql "$NEON_DEV_URL" -v ON_ERROR_STOP=1 -f flame-studio/orchestration/neon/migrations/rollback_003_seed.sql
   ```
   > Скрипт временно отключает триггер неизменяемости `task_events` только внутри своей транзакции на dev-базе, очищает таблицы в обратном порядке внешних ключей и возвращает триггер на место.
2. **Откат функций `002`:**
   ```sh
   psql "$NEON_DEV_URL" -v ON_ERROR_STOP=1 -f flame-studio/orchestration/neon/migrations/rollback_002_functions.sql
   ```
3. **Полное удаление изолированной схемы `001`:**
   ```sh
   psql "$NEON_DEV_URL" -v ON_ERROR_STOP=1 -f flame-studio/orchestration/neon/migrations/rollback_001_schema.sql
   ```
   Выполняет `DROP SCHEMA IF EXISTS flame_studio CASCADE;`.

---

## Вариант 3 • Экстренный возврат управления на `orchestration/tasks.json`

1. Остановите процесс диспетчера.
2. Зафиксируйте в Neon (если БД доступна):
   ```sql
   UPDATE flame_studio.projects
   SET source_of_truth = 'tasks_json', updated_at = now()
   WHERE project_id = 'flame-studio';
   ```
3. Сверьте открытые PR в `vdoma88/prod` (`gh pr list`) и приведите `flame-studio/orchestration/tasks.json` к актуальному состоянию по протоколу [orchestration/README.md](../README.md).
