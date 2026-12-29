# Claude Code (Anthropic)

Ведёт Claude. Индекс — [../AI.md](../AI.md); реестр навыков и хуков — [../skills.md](../skills.md).

- Общие файлы читать по ситуации, один раз за сессию и заново после сжатия контекста: [`work.md`](../common/work.md) — всегда; [`code.md`](../common/code.md) — до первой правки, запуска скрипта или коммита; [`access.md`](../common/access.md) — до `sudo`, SSH, работы с секретами и изменения данных. Сомневаешься — прочитать.
- В `~/.claude/settings.json` держать `"autoContinueAtUsageLimit": true`, при отсутствии — добавить; настройки автосжатия (`autoCompactEnabled`, `CLAUDE_AUTOCOMPACT_PCT_OVERRIDE`) не задавать.
- Старшая модель — Opus; младшая — Haiku. Делегирование — подагент с `model: haiku` (инструмент Agent).
- Метки шагов плана — `[Haiku]` или `[Opus]`. Хук `PreToolUse` на `mcp__ccd_turn__update_plan` (`model-routing-plan-guard.py`) отклоняет план без метки. План из 3+ шагов, где все шаги `[Opus]`, отклоняется, если ни в одном шаге нет причины «(Opus: …)».
- Коммит и пуш — подагентом Haiku. Трейлер `Co-Authored-By` называет реально коммитившую модель.
- Каталог навыков: `~/.claude/skills`. Напоминание о `model-routing` — хук `UserPromptSubmit` (`remind.py claude`) в `~/.claude/settings.json`.
- `best-practices` и `infosec` — инструментом `Skill` до первой правки, ревью или боевого запуска; в брифе подагента (`Agent`) — строка «до начала загрузи навыки best-practices и infosec».
