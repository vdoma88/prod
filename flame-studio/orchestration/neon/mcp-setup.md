# Подключение Neon MCP для Antigravity и Codex

Официальный удалённый MCP-сервер Neon работает по протоколу **Streamable HTTP**:

- **URL:** `https://mcp.neon.tech/mcp`
- **Важно:** устаревший транспорт `/sse` не используется (и не поддерживается нативно в Antigravity); указывайте именно `/mcp`.

---

## 1. Настройка в Antigravity

Конфигурация MCP в Antigravity хранится в глобальном файле (локально на машине, **не в Git**):
- **Windows:** `%USERPROFILE%\.gemini\config\mcp_config.json` (например, `C:\Users\1\.gemini\config\mcp_config.json`)
- **macOS / Linux:** `~/.gemini/config/mcp_config.json`

### Вариант A • OAuth (рекомендуется для личного аккаунта)

Добавьте блок `"neon"` внутрь объекта `"mcpServers"` в `mcp_config.json`, не удаляя существующие серверы:

```json
{
  "mcpServers": {
    "neon": {
      "url": "https://mcp.neon.tech/mcp"
    }
  }
}
```

При первом обращении Antigravity откроет браузерную OAuth-авторизацию Neon.

### Вариант B • Neon API Key (рекомендуется для headless-сессий и организаций)

Ключ выпускается в Neon Console → **Account / Organization Settings → API keys**.

```json
{
  "mcpServers": {
    "neon": {
      "url": "https://mcp.neon.tech/mcp",
      "headers": {
        "Authorization": "Bearer <YOUR_NEON_API_KEY>"
      }
    }
  }
}
```

> **Проверка в UI Antigravity:** `Additional Options (...) > MCP Servers` → сервер `neon` должен отображаться как подключённый.

---

## 2. Настройка в OpenAI Codex CLI

Конфигурация Codex хранится в `~/.codex/config.toml` (`%USERPROFILE%\.codex\config.toml` на Windows).

### Вариант A • OAuth

```toml
[mcp_servers.neon]
url = "https://mcp.neon.tech/mcp"
enabled = true
```

После сохранения выполните авторизацию:

```sh
codex mcp login neon
```

### Вариант B • Neon API Key через переменную окружения (без хранения ключа в файле)

1. Задайте переменную окружения в текущей оболочке или профиле пользователя:
   - **PowerShell (Windows):**
     ```powershell
     [Environment]::SetEnvironmentVariable("NEON_API_KEY", "<YOUR_NEON_API_KEY>", "User")
     ```
   - **Bash / Zsh (Linux / macOS):**
     ```sh
     export NEON_API_KEY="<YOUR_NEON_API_KEY>"
     ```
2. Добавьте в `~/.codex/config.toml`:

```toml
[mcp_servers.neon]
url = "https://mcp.neon.tech/mcp"
bearer_token_env_var = "NEON_API_KEY"
enabled = true
default_tools_approval_mode = "prompt"
```

> Опционально для безопасного старта можно ограничить набор инструментов или потребовать подтверждение для `run_sql` / `prepare_database_migration` до завершения тестов на dev-ветке.

---

## 3. Первичная проверка подключения (только чтение)

После подключения **не запускайте миграции** сразу. Выполните только read-only проверку:

1. Вызовите MCP-инструмент `list_projects` и убедитесь, что выбран нужный проект и **ветка разработки (`flame-studio-dev`)**, а не боевая ветка основного сайта.
2. Выполните read-only SQL-запрос на dev-ветке:
   ```sql
   SELECT current_database(), current_user, version();
   SELECT schema_name FROM information_schema.schemata ORDER BY 1;
   ```
3. Убедитесь, что схема `flame_studio` ещё не создана или принадлежит только нашему проекту, а таблицы существующих приложений не пересекаются.

---

## 4. Правила безопасности

- Никогда не добавляйте `mcp_config.json`, `.codex/config.toml`, API-ключи и `postgres://...` URL с паролем в репозиторий `vdoma88/prod`.
- До согласования переключения с координатором не применяйте миграции на основной базе и не изменяйте [orchestration/tasks.json](../tasks.json).
