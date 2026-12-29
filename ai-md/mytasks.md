# mytasks: правила проекта

Читать перед задачей в `/home/esimych/esimych-docs/mytasks` вместе с [AI.md](AI.md). Темы — в [topics/](topics/), по индексу ниже и только по теме задачи.

## Индекс тем

Перед действием по теме (установка пакета, удаление, юниты, режимы скриптов) тему обязательно открыть и следовать ей, а не действовать по памяти:

- [`topics/scripts.md`](topics/scripts.md) — перед правкой или созданием любого скрипта: формат, dry-run, конфиги, логи, `state/`;
- [`topics/ci-git.md`](topics/ci-git.md) — перед правкой тестов и workflow и перед коммитом;
- [`topics/qnap-backup.md`](topics/qnap-backup.md) — QNAP: `cloud_backup_qnap.sh`, `check_backups.sh`;
- [`topics/sources.md`](topics/sources.md) — `sources.sh`;
- [`topics/install-agent-skills.md`](topics/install-agent-skills.md) — `install_agent_skills.sh`: доставка индекса ai-md, навыков, хуков;
- [`topics/check-mytasks.md`](topics/check-mytasks.md) — `check_mytasks.sh`: настройка и проверка;
- [`topics/system-monitor.md`](topics/system-monitor.md) — `system_monitor.sh`, юниты systemd;
- [`topics/stratactl.md`](topics/stratactl.md) — `stratactl.sh`, движок Strata, локальная LLM;
- [`topics/music-downloader.md`](topics/music-downloader.md) — `music_downloader`: конфигурация, поведение;
- [`topics/books.md`](topics/books.md) — библиотека `/mnt/copy/Books`; решения о раскладке — [`topics/books-decisions.md`](topics/books-decisions.md).

Новые требования проекта — сюда или в файл темы; новая тема — отдельный файл в `topics/` со ссылкой в этом индексе.

## Область работы

- Сессии и чаты — только с `/home/esimych/esimych-docs/mytasks`.
- Группа `tasks` (QNAP): каталог `/mnt/store/tasks` (NFS `/share/Public/tasks`) — боевая копия `cloud_backup_qnap.sh`, `conf/`, `logs/` (JSONL), `state/`. Исходник и git — `mytasks`: правки здесь, затем копия в `/mnt/store/tasks/cloud_backup_qnap.sh`. `conf/cloud_backup_qnap.conf` — только на QNAP, не в git. `/mnt/store/tasks` — не git-репозиторий.
- esimych-cloud (`root@<сервер в туннеле WG>:/opt/esimych-cloud`, адрес — `~/.config/ai-context/machine-notes.md`) — только по прямому указанию пользователя в текущем запросе: не подключаться для сверки, диагностики, открытых вопросов. Скрипты, работающие с сервером (`cloud_backup_qnap.sh`), правятся здесь как обычно.

## Язык

- Ответы, промежуточные сообщения, пояснения — по-русски.
- Новые и изменяемые комментарии, docstring, документация — по-русски; иноязычные пояснения в правимых файлах переводить без потери смысла и точности.
- Идентификаторы, команды, пути, ключи конфига, имена API и директивы не переводить. Ошибки и цитаты — оригинал с русским пояснением.

## Graphify

Обязательно для агентов через `.cursorrules`, `AGENTS.md`, `CLAUDE.md`, `GEMINI.md`, `.github/copilot-instructions.md`.

- Граф — `graphify-out/` (вне Git, не добавлять принудительно). Перед ручным поиском проверять `graphify-out/graph.json`, навигация и связи — через Graphify.
- Граф есть: вопросы о кодовой базе сначала `graphify query "<вопрос>"`; без нужды не перестраивать. Графа нет, а анализ нужен — из корня `graphify .`. После изменения кода или конфига — `graphify update .` из корня.
- Ключи не нужны: не запрашивать `GEMINI_API_KEY`/`GOOGLE_API_KEY`, не останавливаться из-за их отсутствия; использовать локальное или агентское извлечение.
