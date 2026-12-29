# Разработка: формат скриптов, логи, зависимости, проверки

Обзор и оглавление — [README.md](../README.md).

## Актуальный формат shell-скриптов

Shell-скрипты в корне репозитория используют общие соглашения:

- Единая структура секций: `SCRIPT ID / PATHS`, `HELPERS`, `ARGS`, `MAIN`
- Явные проверки параметров и зависимостей
- Безопасные режимы запуска shell (`set -eu` или `set -uo pipefail` в зависимости от логики скрипта)
- для скриптов с JSONL-логированием — каталог `logs/` (переопределяется переменной окружения `MYTASKS_LOG_DIR`; тесты направляют её во временный каталог) и одна JSON-запись на строку;
- ротация логов по параметру конкретного скрипта либо по встроенному лимиту.
- **обязательный режим `--dry-run`** (короткая форма `-n`, если она не занята): каждый скрипт (`.sh` и `.py`) принимает его, ничего не меняет (файлы, каталоги, БД, сервисы, систему, сеть) и печатает план действий строками `[dry-run] будет: …`; чтение и проверки выполняются как обычно. У скриптов, которые только опрашивают состояние (мониторы), режим не пишет в БД/отчёты и не шлёт уведомления. Эталонная реализация — `split_by_dash.sh` (`log_action`, `DRY_RUN`, обёртки над `mkdir`/`mv`/`rmdir`). Режим описывается в разделе скрипта и покрывается bats-тестом «состояние не изменилось». Режим реализован во всех корневых скриптах; служебные логи самого запуска (`logs/*.jsonl`) допускаются и в dry-run.
- **Порядок запуска: сначала `--dry-run`.** Любой скрипт, меняющий данные (файлы, каталоги, БД, сервисы, систему), перед боевым запуском всегда выполняется с `--dry-run` на тех же аргументах и том же конфиге; вывод плана просматривается (число и состав изменений, спорные и отклонённые операции, удаления) и только после этого запускается без `--dry-run`. Это обязательно для людей и для ИИ-агентов; агент сначала получает успешный dry-run и только потом предлагает пользователю решение с итогом dry-run; при ручной отладке на боевых данных (`/mnt/copy/Music`, `/mnt/copy/Books`, бэкапы, БД) — тоже. Если результат dry-run не совпадает с ожиданиями, боевой запуск не выполняется. Планируемые по расписанию запуски (cron, systemd) идут сразу в боевом режиме, поэтому новая логика сначала проверяется вручную.

### Единый шаблон логов

Шаблон — `conf/log_template.conf` (пример для коммита: `conf/log_template.conf.example`).
Shell-скрипты с JSONL-логированием читают его, если он доступен, и пишут
унифицированные поля, подходящие для ELK/OpenSearch, Loki, Graylog и Splunk
(`@timestamp`, `schema.version`, `compat.targets`, `log.level`, `message`,
`event.action`, `service.name`), плюс служебные поля совместимости
(`script`, `event`, `msg`, `detail`, `rc` и т.д.), чтобы не ломать
существующие разборщики.

Значения полей экранирует `json_escape` (во всех shell-скриптах с JSONL-логом): `\` и `"` — с обратной косой
чертой, табуляция — `\t`, перевод строки — `\n`, прочие управляющие символы, включая `\r`, — `\u00XX`.
Поэтому имя файла с переводом строки не ломает JSONL: одна запись остаётся одной строкой.

В том же файле задаётся `KEEP_LOGS` — сколько последних JSONL-логов каждого
скрипта хранить (по умолчанию 10); скрипт может переопределить значение в своём
`conf/<скрипт>.conf`.

## Зависимости

| Скрипт | Основные зависимости |
|---|---|
| `all_to_mp3.sh` | `ffmpeg`, `ffprobe`, `find`, `xargs` |
| `auto_delete_old_files.sh` | Bash, `find`, `sort`, `awk`, `sed` |
| `btrfs_monitor.sh` | Bash, `btrfs`, `findmnt`, `awk`; опц.: `notify-send` |
| `check-store-mount.sh` | Bash, `mountpoint`, `timeout`; опц.: `notify-send` |
| `check_backups.sh` | Bash, `find`, `sort`, `timeout`; опц.: `notify-send`, `zstd`/`gzip`/`unzip`/`7z`/`tar` (проверка целостности) |
| `check_mytasks.sh` | Bash, `systemctl`, `crontab`, `findmnt`, `pgrep`; `zenity`/`kdialog` (окна вопросов), `sudo -A`/`pkexec`, `notify-send`; пакеты — `pacman`/`apt-get`/`dnf`/`yum`/`rpm-ostree`/`zypper`/`apk`/`xbps-install`/`emerge`/`eopkg` |
| `cloud_backup_qnap.sh` | Entware Bash, `wireguard-go`, `ncat`, `xxd`, `ssh`; удалённо: `docker`, `tar`, `nc`, один из `zstd`/`pigz`/`gzip` |
| `delete_by_ext.sh` | `find` |
| `getip.sh` | `curl` |
| `hp_p1005_garuda.sh` | Arch/Garuda, `pacman`, `lsusb`, `systemctl`, CUPS (`lp`), `system-config-printer` |
| `stratactl/stratactl.sh` | Bash, `systemctl`, `journalctl`, `curl`, `jq`; опц.: `nvidia-smi` (VRAM), `git`+`cmake`+CUDA (`update`), `python3` (`bench`), `nano` (`config edit`) |
| `stratactl/strata_bench.py` | Python 3 (только стандартная библиотека), сервер с OpenAI-совместимым API (`stratactl bench`) |
| `stratactl/jq/*.jq` | `jq` 1.6+; фильтры правок конфига (`config set-arg/unset-arg`, `vision`) и `doctor`, подключаются через `jq -L stratactl/jq -f` |
| `books_library/books_library.py` | Python 3 (только стандартная библиотека, без venv); `djvulibre` (`ddjvu`, `djvused`, `djvutxt`) и `calibre` (`ebook-convert`) — просмотр DjVu и прочих форматов в браузере; `pandoc` и LibreOffice (`convert`, в т. ч. MHT; ставит `check_mytasks.sh`), `unrtf`, `antiword`, `catdoc`, `wvText` (запасные пути `convert`) |
| `lowercase_ext.sh` | Bash, `find`, `mv` |
| `music_downloader.sh` | Bash, Python 3, локальный проект `music_downloader/`; после успеха — `split_by_dash.sh` |
| `sources.sh` | POSIX shell, `rsync`, `xargs`, `7z` (для строк `7z`) |
| `split_by_dash.sh` | POSIX shell, `find`, `mv`, `sed`, `gawk` |
| `system_monitor.sh` | Bash, `smartctl` (root), `jq`, `sqlite3`, `lsblk`, `findmnt`; опц.: `sensors`, `nvidia-smi`, `notify-send` |

## Тесты и статический анализ

Тесты и проверки кода локально не запускаются — только в CI GitHub Actions
после пуша. Результат: `gh run list --limit 5`, лог упавших шагов — `gh run view <id> --log-failed`. Инструменты
проверки на рабочую машину не ставятся: `pytest` и `ruff` для загрузчика —
в `music_downloader/requirements-ci.txt` и `books_library/requirements-ci.txt`, которые использует только CI.

Состав: `tests/` — по Bats-файлу на актуальный корневой скрипт плюс общий
`all_scripts_syntax.bats` (синтаксис каждого корневого `*.sh` и `stratactl/*.sh` по шебангу); внешние
команды стабируются через временный `PATH` (для `system_monitor.sh`
настоящими остаются `sqlite3` и `jq`). CI — независимые workflow:
`.github/workflows/bats-tests.yml` (все Bats-тесты на каждый push/PR),
`.github/workflows/shellcheck.yml` (ShellCheck `error`+`style`+`-o all`, Ruff `stratactl/strata_bench.py` (`--line-length 130`), синтаксис
`bash -n`/`sh -n`, сканер небракетированных `$VAR`, `py_compile` (корневые и `stratactl/*.py`) — только
при изменении `*.sh`/`*.py`), `.github/workflows/music-downloader.yml` (Ruff и
pytest загрузчика на Python 3.14; тесты — временные каталоги и подменённые HTTP-ответы, реальная музыка не скачивается; запускается при изменении загрузчика, общих тестов или самого workflow), `.github/workflows/books-library.yml` (Ruff и pytest `books_library/`) и `.github/workflows/security-scan.yml`
(Semgrep, Trivy, OSV-Scanner, Gitleaks, CodeQL; еженедельно и на push/PR).

Версии инструментов CI закреплены: `shellcheck-py==0.11.0.1` из PyPI (ставится через `pipx`), `semgrep==1.183.0` (1.95.0 падала при импорте: protobuf и pkg_resources),
bats-core — тег `v1.11.1`; ruff в `shellcheck.yml` (для `stratactl`) — `ruff==0.17.0`, в `requirements-ci.txt`
загрузчика — `ruff>=0.17.0`. У всех workflows на верхнем уровне
`permissions: contents: read`.
