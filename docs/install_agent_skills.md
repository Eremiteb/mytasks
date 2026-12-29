# Навыки и правила для ИИ: `install_agent_skills.sh`

Обзор и оглавление — [README.md](../README.md).

## `install_agent_skills.sh`

Копирует индекс требований `ai-md/` (`AI.md` — только порядок чтения; `common/{work,code,access}.md` — общие правила по ситуациям; `skills.md`, `projects.md`, `agents/{claude,codex,gemini}.md`) в `~/.config/ai-context/` на выбранных хостах и устанавливает навыки `model-routing`, `best-practices`, `infosec`, `music-library-merge`, `trim-ai-docs` (сокращение инструкций для ИИ и разделение толстых md) для Claude Code, Codex и Gemini CLI. Навыки `mytasks-change` (чек-лист завершения правки) и `pc-diagnostics` (диагностика компьютера) ставятся только на этом устройстве (`local`). Глобальные и проектные `AGENTS.md`, `CLAUDE.md`, `GEMINI.md` остаются короткими ссылками на `AI.md`; установщик их не меняет. Доставляется только индекс с общими правилами; правила проекта (`ai-md/mytasks.md`) и справки по темам (`ai-md/topics/*.md`) нужны только внутри mytasks и читаются из репозитория.

Источники навыков и хуков — `agent-skills/model-routing/`, `agent-skills/best-practices/`, `agent-skills/infosec/`, `agent-skills/music-library-merge/`, `agent-skills/trim-ai-docs/`, `agent-skills/mytasks-change/` и `agent-skills/pc-diagnostics/`. Новые запрошенные навыки и хуки сначала регистрируются в `ai-md/skills.md`, для навыков проекта затем добавляются в установщик и тесты, для внешних пакетов — ставятся штатно без копирования в Git.

Остальные пользовательские навыки (`graphify`, `perplexity-web-research`, `ponytail`, `security-best-practices`) ставятся нативно в пользовательские каталоги каждой платформы из доверенного источника; содержимое внешних пакетов в публичный репозиторий не копируется. Исключение: `ponytail`, `perplexity-web-research` и `security-best-practices` в Claude Code не ставятся. Их назначение и порядок распространения описаны в `ai-md/skills.md`.

Два поведения хуков ставятся всем доступным агентам: проверка меток модели у шагов плана и напоминание о `model-routing` перед каждым запросом. Claude Code использует `PreToolUse` (`mcp__ccd_turn__update_plan`, метки `[Haiku]`/`[Opus]`) и `UserPromptSubmit` в `~/.claude/settings.json`. Codex использует `PreToolUse` (`update_plan`) и `UserPromptSubmit` в `~/.codex/hooks.json`; после установки новые хуки нужно просмотреть и доверить им через `/hooks` или Settings → Hooks. Gemini CLI использует `BeforeTool` (`write_todos`) и `BeforeAgent` в `~/.gemini/settings.json`; эти хуки начнут работать после установки CLI.

Сценарии находятся в `agent-skills/model-routing/plan-guard.py` и `remind.py`. Неверный план отклоняется с причиной: шаг без метки, а у Claude ещё и план из 3+ шагов только `[Opus]` без причины «(Opus: …)» в одном из шагов. Напоминание не блокирует запрос; оно одной строкой требует загрузить `model-routing` (а до правок — `best-practices` и `infosec`) и называет правило явной просьбой пользователя о подагентах; пороги и исключения — в самом навыке. Установщик сохраняет другие настройки, не дублирует записи и делает резервную копию JSON перед изменением; при отсутствии `python3` или ошибке JSON сообщает об ошибке.

```bash
./install_agent_skills.sh --dry-run          # план для хостов из HOSTS, на хостах только чтение
./install_agent_skills.sh --apply local      # записать только на этом устройстве
```

- Хосты — массив `HOSTS` в `conf/install_agent_skills.conf` (шаблон `.example`): `local` — это устройство,
  остальные — имена из `~/.ssh/config` (вход по ключу, `BatchMode`). Недоступный хост пропускается, код 1.
- `SKILLS_SRC_DIR` — каталог источников навыка, по умолчанию `agent-skills` рядом со скриптом.
- Повторный запуск идемпотентен: копии файлов индекса ai-md и файлы навыков записываются атомарно, только если отличаются; файлы агентов не изменяются.
- Агент ставится там, где есть его каталог (`~/.claude`, `~/.codex`, `~/.gemini`, `~/.agents`).
- Постоянно — `agent-skills-sync.timer` (задание `check_mytasks.sh`): через 6 мин после загрузки и раз в сутки.
- Тесты — `tests/install_agent_skills.bats`.
