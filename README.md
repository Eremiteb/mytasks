# mytasks — набор служебных скриптов

Коллекция bash/Python-скриптов для автоматизации повседневных задач.

## Содержание

| Что | Где описано |
|---|---|
| `check_mytasks.sh` — настройка новой машины, проверка служб и заданий | [docs/check_mytasks.md](docs/check_mytasks.md) |
| `cloud_backup_qnap.sh` — резервная копия сервера на QNAP | [docs/cloud_backup_qnap.md](docs/cloud_backup_qnap.md) |
| `check_backups.sh`, `check-store-mount.sh` — проверка бэкапов и точек монтирования | [docs/check_backups.md](docs/check_backups.md) |
| `system_monitor.sh`, `btrfs_monitor.sh` — диски, CPU, GPU, отчёты | [docs/system_monitor.md](docs/system_monitor.md) |
| `stratactl.sh` — локальная модель, веб-поиск, трей | [docs/stratactl.md](docs/stratactl.md) |
| `music_downloader.sh` — запуск загрузчика музыки | [docs/music_downloader.md](docs/music_downloader.md); сам загрузчик — [music_downloader/README.md](music_downloader/README.md) |
| `split_by_dash.sh` — раскладка музыки по исполнителям | [docs/split_by_dash.md](docs/split_by_dash.md) |
| `sources.sh` — синхронизация каталогов и архивы 7z | [docs/sources.md](docs/sources.md) |
| `books_library` — домашняя библиотека книг | раздел ниже и [books_library/README.md](books_library/README.md) |
| `install_agent_skills.sh` — доставка навыков и правил для ИИ | [docs/install_agent_skills.md](docs/install_agent_skills.md) |
| `all_to_mp3.sh`, `auto_delete_old_files.sh`, `delete_by_ext.sh`, `lowercase_ext.sh`, `getip.sh`, `hp_p1005_garuda.sh` | [docs/small_scripts.md](docs/small_scripts.md) |
| Формат скриптов и логов, зависимости, тесты и CI | [docs/development.md](docs/development.md) |

## Быстрый старт на новой машине

```sh
git clone git@github.com:Eremiteb/mytasks.git ~/esimych-docs/mytasks
~/esimych-docs/mytasks/check_mytasks.sh --dry-run   # сначала план
~/esimych-docs/mytasks/check_mytasks.sh             # вопросы в окне, создание
```

[`check_mytasks.sh`](docs/check_mytasks.md#check_mytaskssh) определяет семейство ОС (Arch, Debian,
Red Hat и др.), обязательно обновляет систему, прописывает себя в автозагрузку,
записывает каталог mytasks (тот,
откуда запущен) в `conf/check_mytasks.conf`, проводит мастер конфигов, ставит
зависимости и создаёт юниты и таймеры systemd, ссылки и автозапуск (cron скриптам
mytasks не нужен; оставшиеся от прежней установки строки crontab удаляются).
Таблица состояния — `check_mytasks.sh --status`.

Базы SQLite (`system_monitor/system_monitor.db`, `music_downloader/music_downloader.db`, `books_library/books_library.db`) создаёт `check_mytasks.sh` — задания «база данных» после venv — сразу в текущей схеме. При переносе с другой машины сначала на старой машине скопируйте прежние базы командой `sqlite3 <база> ".backup '<копия>'"` и положите копии по тем же путям ДО первого запуска `check_mytasks.sh` и таймеров; иначе создадутся пустые базы и история (опросы, список скачанного) начнётся заново. Существующую базу `check_mytasks.sh` приводит к текущей схеме теми же командами `--migrate-db`.

## Лицензия

Скрипты предоставляются **"AS IS"** («как есть»), без каких-либо гарантий.
Подробнее см. файл [LICENSE](LICENSE).

---

## Конфигурационные файлы

Конфигурационные файлы скриптов находятся в папке `conf/` в корне репозитория.

Скрипты, использующие конфигурацию, создают каталог `conf/` при первом запуске,
если его ещё нет. Рабочие `*.conf` содержат машинно-зависимые пути и параметры,
поэтому не коммитятся; в репозитории хранятся безопасные `*.conf.example`.

Актуальные шаблоны:

- `audio_to_mp3.conf.example`;
- `auto_delete_old_files.conf.example`;
- `btrfs_monitor.conf.example`;
- `check_backups.conf.example`;
- `check_mytasks.conf.example`;
- `cloud_backup_qnap.conf.example` (только для QNAP);
- `getip.conf.example`;
- `log_template.conf.example`;
- `music_downloader.conf.example`;
- `sources.conf.example`;
- `split_by_dash.conf.example`, `split_by_dash.keep.conf.example`;
- `stratactl.conf.example`;
- `system_monitor.conf.example`.

Рабочие конфиги создаёт мастер `check_mytasks.sh` (при первом запуске или
`check_mytasks.sh --configure`): для каждого отсутствующего конфига окно с
описанием из комментариев примера и значениями по умолчанию — принять всё,
настроить каждое значение или не создавать. Плейсхолдеры `@MYTASKS_DIR@`
(каталог репозитория) и `@HOME@` в примерах и шаблонах `systemd/` мастер
заменяет сам; при ручном копировании шаблона без суффикса `.example`
замените их локальными путями. `all_to_mp3.sh` при необходимости читает
`conf/audio_to_mp3.conf`; его параметры — в [docs/small_scripts.md](docs/small_scripts.md).

---

## Скрипты

### `books_library`

Домашняя библиотека книг `/mnt/copy/Books`: движок `books_library/books_library.py` (только
стандартная библиотека Python, без venv и без обёртки). `scan` индексирует каталог в SQLite (FTS5)
инкрементально, `serve` поднимает веб-интерфейс на `127.0.0.1:8090` (поиск, статусы чтения, читалка
fb2/epub/txt, OPDS). Просмотр всех форматов каталога в браузере: DjVu постранично (`djvulibre`), прочие через
EPUB (`calibre`, `ebook-convert`), ZIP — содержимое архива; кэш в `books_library/cache/`. Служебные режимы меняют файлы только с предварительным `-n` и JSON-отчётом в `books_library/reports/`:
`fix-encoding` (кодировка fb2 и txt), `unpack-fb2zip` (распаковка fb2.zip), `convert` (DOC/DOCX/RTF/ODT и MHT/MHTML → EPUB;
исходник переносится в карантин `replaced/` только с `--delete-source` после проверки результата).

```bash
python3 books_library/books_library.py scan -n                       # план индексации; база не создаётся
python3 books_library/books_library.py scan                          # индексация
python3 books_library/books_library.py fix-encoding -n --only all    # план исправления кодировки
python3 books_library/books_library.py unpack-fb2zip -n -p /книги    # план распаковки fb2.zip
python3 books_library/books_library.py convert -n -p /книги          # план конвертации в EPUB
python3 books_library/books_library.py serve                         # веб-интерфейс в переднем плане
```

**Замены прежних скриптов:** `unpack-fb2zip.sh` → `unpack-fb2zip`; `doc2fb2.sh` → `convert`;
`cp1251_to_utf8.sh` и `replace_encoding.sh` → `fix-encoding` (с проверкой содержимого); `mht_to_fb2.py` → `convert` (MHT/MHTML, по умолчанию EPUB; CHM не поддерживается).

**Настройки:** `books_library/books_library.json` (каталог книг, база, адрес и порт, авторизация,
`convert_timeout`). **Расписание и сервис:** `systemd/user/books-library-rework.timer` — ежедневно в 04:30 и через 10 мин после загрузки,
`Persistent=true`; `systemd/user/books-library.service` — постоянный веб-сервер (ставит `check_mytasks.sh`).
**JSON API** (`/api`): поиск, отметки, полки и фоновые задания; боевой запуск изменяющих режимов — только с `confirm` успешного dry-run (см. [JSON API](books_library/docs/api.md)).
**Логи:** `logs/books_library-*.jsonl`. Подробно — [README проекта](books_library/README.md), CI —
`.github/workflows/books-library.yml`.

---
