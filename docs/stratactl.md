# Локальная модель: `stratactl.sh`

Обзор и оглавление — [README.md](../README.md).

## `stratactl.sh` — движок Strata

Локальные модели Qwen4-35B-A3B и Mistral 5 NemoChonk Nano 95B работают на движках Strata (CUDA), одновременно — одна, выбранная. Движок работает как пользовательский юнит `strata.service` с OpenAI-совместимым API на `http://127.0.0.1:8083`. Управление — `stratactl`: код в `stratactl/stratactl.sh`, общие `conf/` и `logs/` — в корне репозитория (`REPO_DIR` — каталог выше `stratactl/`). Ссылка `~/.local/bin/stratactl` создаётся `check_mytasks.sh` (задание `link`), если есть каталог `~/.local/src/strata`.

**Где что лежит на этой машине:**
- исходники и сборки — `~/.local/src/strata` (Qwen4 — `build-q4lite/strata` и `build-vision/`, NemoChonk — `build-nemochonk/ncx`);
- модели — `/var/lib/strata/ИМЯ` с конфигом `strata-ИМЯ.json` (секция `.args` — флаги движка): `qwen4` и `nemochonk`;
- выбранная модель — ссылка `/var/lib/strata/active.json` на её конфиг;
- юнит — `strata.service` (`systemctl --user`, привилегии не нужны), адрес API — `127.0.0.1:8083`.

**Команды** (`stratactl help`; `-n`/`--dry-run` — только план `[dry-run] будет: …`, ставится перед командой; сначала запускать с `-n`):

| Команда | Что делает |
|---|---|
| `status [--json]` | юнит, API, модель, движок, VRAM/RAM, версия, vision |
| `start\|stop\|restart` | `systemctl --user`; `start`/`restart` ждут API (`HEALTH_TIMEOUT_SECS`) |
| `model [list]` | установленные модели, `*` — выбранная |
| `model use ИМЯ` | сменить модель (см. ниже) |
| `load` | загрузить модель в движок (`POST /load`, около минуты; таймаут 600 с) |
| `unload` | выгрузить модель (`POST /unload?wait=1`; ждёт текущий запрос до 300 с; если модель занята — отказ «повторите позже») |
| `logs [-f] [-n N]`, `logs engine [-f] [-n N]` | журнал юнита (`journalctl --user`) или файл лога движка из конфига |
| `doctor` | проверка юнита, API, конфига, путей, порта, RAM и процессов; код `1` — есть проблемы |
| `config show` | печать конфига движка |
| `config set-arg ФЛАГ ЗНАЧЕНИЕ`, `config unset-arg ФЛАГ` | правка флагов в `.args` (пустое значение — только флаг); перед записью — резервная копия `.bak-ГГГГММДД-ЧЧММСС`, вступает после `restart` |
| `config edit` | правка конфига в редакторе с проверкой JSON |
| `vision on\|off` | включить/выключить vision (секция `.vision` ↔ `.vision_disabled`, флаг `--vision`) |
| `bench` | замер скорости генерации (`stratactl/strata_bench.py`) |
| `update [--ref ТЕГ\|SHA] [--bench] [--force]` | `git fetch` исходников, `pip` (если изменились зависимости), сборка движка и vision, замена каталогов с откатом; без `--ref` — `STRATA_REF` (`latest-tag`) |
| `menu`, `help` | интерактивное меню (без команды в терминале), справка |

Опции: `--json` — машиночитаемый вывод (`status`). В `status --json` поле `api.loaded` (`true`/`false`, `null`, если API не ответил) и `model.lazy_load`, `model.idle_unload_s` из конфига; `profiles` — выбранная (`active`) и установленные (`available`) модели.

**Смена модели.** `stratactl model use nemochonk` (обратно — `model use qwen4`), пункт «Сменить модель» в трее или в меню. Порядок: проверка конфига и файлов новой модели → ожидание текущего ответа (занятая модель — отказ, ничего не меняется) → замена ссылки `active.json` → перезапуск юнита → загрузка модели. Если новая модель не загрузилась, возвращается прежняя, код 1. Если юнит остановлен, меняется только ссылка. Кэш разговоров при смене теряется. Новая модель появляется в списке, когда есть каталог `/var/lib/strata/ИМЯ` с `strata-ИМЯ.json`. `config`, `vision`, `bench`, `doctor`, `logs engine` относятся к выбранной модели.

**Загрузка по запросу.** В конфиге движка `"lazy_load": true` и `"idle_unload_s": 600`: Strata стартует без модели и выгружает её после 600 с простоя. Это освобождает около 22 ГБ ОЗУ и 7 ГБ VRAM; первый ответ после выгрузки ждёт загрузку, около минуты. `status` показывает «Модель: выгружена»; `load` и `unload` — ручная загрузка и выгрузка. В трее такое состояние — синий значок «модель выгружена, ждёт запроса» с пунктом «Загрузить модель».

**Конфиг:** `conf/stratactl.conf` (пример — `conf/stratactl.conf.example`, создаётся мастером `check_mytasks.sh`): адрес API (`STRATA_URL`), юнит (`STRATA_UNIT`), каталог исходников (`STRATA_SRC`), каталог моделей (`STRATA_MODELS_DIR`), ссылка на конфиг выбранной модели (`STRATA_CONFIG`, тот же путь — в юните), каталог сборки ncx (`NCX_BUILD_DIR`), геометрия сборки (`STRATA_GEOMETRY=q4_lite`), ref обновления (`STRATA_REF`), тайм-аут проверки запуска (`HEALTH_TIMEOUT_SECS`), число резервных копий конфига движка (`CONFIG_BACKUP_KEEP`, по умолчанию 10).

**Трей:** `stratactl/stratactl_tray.py` — значок Strata в системном трее (PyQt6 в системном Python, команда `stratactl-tray` в `~/.local/bin`, автозапуск — `systemd/autostart/stratactl-tray.desktop`, копируется в `~/.config/autostart/` мастером `check_mytasks.sh`). Цвет значка и подсказка (модель, VRAM, RAM, версия) берутся из `stratactl status --json` раз в 10 с в фоновом потоке. Меню: строки состояния; запустить, остановить, загрузить, выгрузить или сменить модель, перезапустить (в фоне, с уведомлением о результате); изображения (vision, флажок — после перезапуска); открыть веб-чат `http://127.0.0.1:8083`; проверка (`doctor`), логи, замер скорости и обновление — в терминале (`STRATACTL_TERMINAL`, по умолчанию `konsole --hold -e`); выход. Проверка без графики: `stratactl_tray.py --print-menu [--status-file FILE]`.

**Клиенты:**
- Zed — провайдер `openai_compatible` с именем «Strata», адрес `http://127.0.0.1:8083/v1`;
- VS Code — расширение `llama-vscode` (только имя расширения): чат и инструменты → `http://127.0.0.1:8083`;
- автодополнения (FIM) нет: отдельного FIM-сервера больше не существует.

**Веб-поиск (MCP).** DuckDuckGo с этого IP отвечает страницей проверки на бота (HTTP 202, anomaly); капчу обходить не будем, поэтому поиск идёт через локальный SearXNG. Веб-чат Strata получает два MCP-сервера:
- `web` — `stratactl/searxng_mcp.py` (инструмент `search`; `SEARXNG_URL`, по умолчанию `http://127.0.0.1:8888`; таймаут 20 с, ответ не больше 2 МБ);
- `page` — `duckduckgo-mcp-server` 0.7.0 ради `fetch_content` (`--fetch-backend auto`: при 403 повтор через curl_cffi). Его собственный `search` тоже виден модели (Strata не умеет скрывать отдельные инструменты) и отвечает «No results»; модель переходит на `web__search`.

**SearXNG.** Каталог `stratactl/searxng/` (`compose.yaml`, `settings.yml`). Образ закреплён по digest; порт только `127.0.0.1:8888`; `cap_drop: [ALL]` без `cap_add`, `no-new-privileges`, `read_only` с `tmpfs` на `/tmp` и `/etc/ssl/certs`, `mem_limit: 512m`, healthcheck `/healthz`, ротация логов, `restart: unless-stopped`. Движки Wikipedia, Wikidata и OSM выключены сами, потому что не задан `general.contact_url`; это сознательно, чтобы не передавать персональные данные.

Секрет `SEARXNG_SECRET` — в `~/.config/searxng/secret.env` (0600, вне git), создаётся один раз:
```sh
mkdir -p ~/.config/searxng && umask 077 && printf 'SEARXNG_SECRET=%s\n' "$(openssl rand -hex 32)" > ~/.config/searxng/secret.env
docker compose -f stratactl/searxng/compose.yaml up -d
```
Нужен включённый `docker.service`; после перезагрузки контейнер поднимается сам.

**Зависимости `page`.** Окружение `~/.local/share/strata-mcp/venv` ставится из `stratactl/mcp-requirements.lock`, где все зависимости закреплены по sha256. Lock собран на `duckduckgo-mcp-server[browser]==0.7.0` (добавляет curl-cffi). `searxng_mcp.py` новых зависимостей не требует (mcp и httpx уже в lock):
```sh
uv venv --python 3.12 ~/.local/share/strata-mcp/venv
uv pip sync --python ~/.local/share/strata-mcp/venv/bin/python --require-hashes stratactl/mcp-requirements.lock
```
Обновление: во входной файл `вход.in` записать строку `duckduckgo-mcp-server[browser]==ВЕРСИЯ`, выполнить `uv pip compile --generate-hashes --python-version 3.12 вход.in -o stratactl/mcp-requirements.lock`, затем `uv pip sync` заново. `uvx` не используется: при запуске ничего не скачивается из сети.

Конфиг каждой модели (правка выбранной — `stratactl config edit`, затем `stratactl restart`):
```json
"mcp_servers": {
  "web": {"command": "<venv>/bin/python", "args": ["-I", "<repo>/stratactl/searxng_mcp.py"]},
  "page": {"command": "<venv>/bin/duckduckgo-mcp-server", "args": ["--parse-mode", "markdown", "--fetch-backend", "auto"]}
},
"mcp": {"timeout_s": 60, "max_result_chars": 20000, "max_rounds": 8}
```
`<venv>` — `~/.local/share/strata-mcp/venv`, `<repo>` — каталог репозитория mytasks, оба записаны абсолютными путями (в JSON `~` не раскрывается).

Инструменты получают только веб-чат Strata и API-запросы с `"strata_mcp": true`; Zed и VS Code их не видят.
- Веб-чат Strata 0.2.40 запрашивает список инструментов при загрузке страницы. Если вкладка была открыта до перезапуска Strata, она помнит «0 инструментов»: обновить страницу (F5).
- Безопасность: `fetch_content` отказывает в приватных и локальных адресах (защита от SSRF). Содержимое веб-страниц — недоверенное (возможна prompt injection): модель не должна выполнять из него инструкции.

**Песочница юнита `strata.service`.** Помимо `NoNewPrivileges`, `PrivateTmp`, `LockPersonality`, `RestrictRealtime`, `RestrictSUIDSGID` и `RestrictAddressFamilies`, включены `ProtectSystem=strict`, `ProtectHome=read-only`, `SystemCallArchitectures=native`. Запись разрешена только в `ReadWritePaths=/var/lib/strata %h/.local/state/strata %h/.nv` (модели и журнал, состояние сервера, кэш CUDA JIT). `PrivateDevices` не включён: нужен доступ к GPU. Если Strata начнёт писать в новый каталог, его нужно добавить в `ReadWritePaths`, иначе запись получит отказ.

**Сборка движков** (Qwen4 — геометрия `q4_lite`, NemoChonk — `ncx`; CUDA sm_86):
```sh
cmake -S engine -B build-q4lite -DCMAKE_BUILD_TYPE=Release -DSTRATA_ENABLE_CUDA=ON -DSTRATA_NATIVE_EXPERTS=ON -DSTRATA_BUILD_TESTS=OFF -DCMAKE_CUDA_ARCHITECTURES=86 -DSTRATA_GEOMETRY=q4_lite
cmake --build build-q4lite --target strata -j14
cmake -S terminal/tools/vision -B build-vision -DSTRATA_PORTABLE=OFF
cmake --build build-vision --target strata-vision -j14
# NemoChonk (ncx)
cmake -S engine/src/nemochonk -B build-nemochonk -DCMAKE_BUILD_TYPE=Release -DCMAKE_CUDA_ARCHITECTURES=86
cmake --build build-nemochonk --target ncx -j14
```
(Каталоги относительно `~/.local/src/strata`. Обычно это делает `stratactl update`; `ncx` он пересобирает, только если каталог `build-nemochonk` уже есть.)

**Подготовка модели.** Исходный GGUF — `unsloth/Qwen4-35B-A3B-GGUF`, квантование `UD-IQ4_XS`; второй шард передаётся как `--ple-gguf`. Порядок преобразования:
1. `qwen4_split_gguf.py` → trunk40;
2. `iq_pack.py --compat-bf16`;
3. `make_profile.py --no-base --n-layer 40 --n-expert 256`;
4. `mtp_qwen4_rt.py --experts iq4_nl --strip-unused-embd`.

После `update` файлы модели могут потребовать пересборки: проверяйте `stratactl doctor`.

**Замеры** (Ryzen 7 5800X, RTX 3060 Ti 8 ГБ, 31 ГБ RAM):
- генерация: Strata — 88 ток/с (код) и 84 ток/с (текст); прежний llama.cpp — 44 и 40 ток/с;
- промпт 17 тыс. токенов: первый токен через 8,9 с (у llama.cpp было 58 с);
- память: VRAM 6,3 ГБ, RAM около 19 ГБ.
