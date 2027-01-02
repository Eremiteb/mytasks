# Локальная модель: `stratactl.sh`

Обзор и оглавление — [README.md](../README.md).

## `stratactl.sh` — движок Strata

Локальные модели Qwen4-35B-A3B и Mistral 5 NemoChonk Nano 95B работают на движках Strata (CUDA), одновременно — одна, выбранная. Движок работает как пользовательский юнит `strata.service` с OpenAI-совместимым API на `http://127.0.0.1:8083`. Управление — `stratactl`: код в `stratactl/stratactl.sh`, общие `conf/` и `logs/` — в корне репозитория (`REPO_DIR` — каталог выше `stratactl/`). Ссылка `~/.local/bin/stratactl` создаётся `check_mytasks.sh` (задание `link`), если есть каталог `~/.local/src/strata`.

**Где что лежит на этой машине:**
- исходники и сборки — `~/.local/src/strata` (Qwen4 — `build-q4lite/strata` и `build-vision/`, NemoChonk — `build-nemochonk/ncx`);
- модели — `/var/lib/strata/ИМЯ` с конфигом `strata-ИМЯ.json` (секция `.args` — флаги движка): `qwen4`, `nemochonk` и их версии без цензуры `qwen4-uncensored`, `nemochonk-uncensored`;
- общие файлы моделей одного семейства — `/var/lib/strata/shared/qwen4` и `/var/lib/strata/shared/nemochonk` (см. «Общие файлы»); порядок установки, переноса и удаления — навык `strata-models`;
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

**Загрузка по запросу.** В конфиге движка `"lazy_load": true` и `"idle_unload_s": 1800`: Strata стартует без модели и выгружает её после 30 минут простоя. Это освобождает около 35 ГБ ОЗУ и 6 ГБ VRAM; первый ответ после выгрузки ждёт загрузку, 1–2 минуты. `status` показывает «Модель: выгружена»; `load` и `unload` — ручная загрузка и выгрузка. В трее такое состояние — синий значок «модель выгружена, ждёт запроса» с пунктом «Загрузить модель».

**Конфиг:** `conf/stratactl.conf` (пример — `conf/stratactl.conf.example`, создаётся мастером `check_mytasks.sh`): адрес API (`STRATA_URL`), юнит (`STRATA_UNIT`), каталог исходников (`STRATA_SRC`), каталог моделей (`STRATA_MODELS_DIR`), ссылка на конфиг выбранной модели (`STRATA_CONFIG`, тот же путь — в юните), каталог сборки ncx (`NCX_BUILD_DIR`), геометрия сборки (`STRATA_GEOMETRY=q4_lite`), ref обновления (`STRATA_REF`), тайм-аут проверки запуска (`HEALTH_TIMEOUT_SECS`), число резервных копий конфига движка (`CONFIG_BACKUP_KEEP`, по умолчанию 10).

**Трей:** `stratactl/stratactl_tray.py` — значок Strata в системном трее (PyQt6 в системном Python, команда `stratactl-tray` в `~/.local/bin`, автозапуск — `systemd/autostart/stratactl-tray.desktop`, копируется в `~/.config/autostart/` мастером `check_mytasks.sh`). Цвет значка и подсказка (модель, VRAM, RAM, версия) берутся из `stratactl status --json` раз в 10 с в фоновом потоке. Меню: строки состояния; запустить, остановить, загрузить, выгрузить или сменить модель, перезапустить (в фоне, с уведомлением о результате); изображения (vision, флажок — после перезапуска); открыть веб-чат `http://127.0.0.1:8083`; проверка (`doctor`), логи, замер скорости и обновление — в терминале (`STRATACTL_TERMINAL`, по умолчанию `konsole --hold -e`); выход. Проверка без графики: `stratactl_tray.py --print-menu [--status-file FILE]`.

**Клиенты:**
- VS Code — встроенный чат, поставщик «Custom Endpoint», см. ниже;
- автодополнения (FIM) нет: отдельного FIM-сервера больше не существует.

**Встроенный чат VS Code** (проверено на 1.151). Модель описана в `~/.config/Code/User/chatLanguageModels.json`:
```json
{"name": "Strata", "vendor": "customendpoint", "apiType": "chat-completions", "models": [{
  "id": "strata", "name": "Strata (выбранная в stratactl)", "url": "http://127.0.0.1:8083/v1/chat/completions",
  "toolCalling": true, "vision": true, "thinking": true, "contextWindow": 262144, "maxOutputTokens": 32768,
  "modelOptions": {"temperature": null, "top_p": null}}]}
```
Запись одна на все модели: имя в запросе сервер не учитывает, отвечает выбранная `stratactl model use`. `null` в `modelOptions` оставляет параметры генерации из конфига модели. Настройки в `settings.json`:

| Настройка | Значение | Зачем |
|---|---|---|
| `chat.defaultModel` | `strata` | модель новых бесед; нужен короткий `id`, полный путь `customendpoint/Strata/strata` не срабатывает |
| `chat.defaultToCopilotHarness`, `chat.editor.preferCopilotHarness` | `false` | иначе беседа открывается в режиме Copilot CLI со своей моделью |
| `chat.utilityModel`, `chat.utilitySmallModel` | `customendpoint/strata` | заголовки бесед и другие служебные запросы — тоже локально; действует и при выборе модели Copilot |
| `chat.byokUtilityModelDefault` | `mainAgent` | запасное значение; без двух строк выше первый заголовок уходил в Copilot |

Первый запрос к выгруженной модели ждёт загрузку около двух минут, VS Code его не обрывает. Режим агента отправляет около 35 тыс. токенов инструкций: первый шаг у NemoChonk занимает 20–40 с.

**Игры и видеопамять.** Модель и тяжёлая игра вместе не помещаются в 8 ГБ. Нехватка видеопамяти 02.01.2027 дважды подвесила драйвер nvidia-open 620.85.02: в `journalctl -k` — `GspRmAlloc failed`, у движка — «CUDA-capable device(s) is/are busy or unavailable». Перезапуск Strata не помогает, нужна перезагрузка. Поэтому на время игры службу выключает GameMode, `~/.config/gamemode.ini`, раздел `[custom]`:
```ini
start=systemctl --user stop strata.service
end=systemctl --user reset-failed strata.service
end=systemctl --user start strata.service
```
Это действует для игр, запущенных через GameMode: в Steam — параметр запуска `gamemoderun %command%`; `~/Games/vodka/linux/run.sh` регистрирует себя сам (`gamemoded -r$$`). Во время игры чат VS Code со Strata отвечает ошибкой соединения.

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

Инструменты получают только веб-чат Strata и API-запросы с `"strata_mcp": true`; VS Code их не видит.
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

**Настройки под 64 ГБ ОЗУ и 8 ГБ VRAM** (в `.args`, если не сказано иное):

| Модель | Параметр | Зачем |
|---|---|---|
| Qwen4 | `--ple-io ram` | таблица n-грамм (11 ГБ) целиком в ОЗУ. С `mmap` она читается с SSD по ходу ответа: на новом тексте 44 ток/с вместо 117, хотя повторный `bench` показывает около 100 |
| Qwen4 | `--max-context 262144` | KV лежит в ОЗУ (2,6 ГиБ), в VRAM — окно 20 480 ячеек |
| Qwen4 | `--conversation-cache-slots 12`, `--conversation-cache-mib 12288`, `--prompt-cache 12` | возврат к одному из чередующихся разговоров без перечитывания; по умолчанию хранятся только 4 |
| Qwen4 | `--conversation-cache-min-free-mib 6144` | кэш разговоров не занимает последние 6 ГиБ ОЗУ |
| NemoChonk | `--ctx 262144`, `--conversation-cache-mib 8192`, `--conversation-cache-slots 12` | то же; контекст 128K ускоряет лишь на 2 % |
| NemoChonk | без `--cpu-experts` и DMTP5 | эксперты на процессоре замедляют до 18–31 ток/с; черновик на картах 8 ГБ Strata для этой сборки не включает |
| обе | `"idle_unload_s": 1800` | вместе с моделью выгружается и кэш разговоров |

**Файлы NemoChonk:** `NemoChonk-Nano-95B-A7B-Preview-GSQ-RCO-IQ3_S.gguf` из `ISTA-DASLab/NemoChonk-Nano-95B-A7B-Preview-GSQ-RCO-GGUF` (`/var/lib/strata/nemochonk`); `NemoChonk-Nano-95B-A7B-Vision.strata` и каталог `tokenizer/` (`shared/nemochonk`) из `strata-engine/NemoChonk-Nano-95B-A7B-Preview-Strata`. Преобразование не нужно; sha256 — в `terminal/strata_control/nemochonk_family.py` исходников Strata.

**Версии без цензуры** (abliterated: из весов убран отказ отвечать; сборки сторонних авторов, настройки те же):

| Каталог | Источник | Файл и sha256 |
|---|---|---|
| `qwen4-uncensored` | `SC117/Qwen4-35B-A3B-abliterated-UD-GGUF`, ревизия `b54d4032` | `UD-IQ4_XS/…-00001-of-00002.gguf`, `7cfc30e5159a67346061c2084cf4e65f068b2b0ad17c12f255903767acdf317f` |
| `nemochonk-uncensored` | `onemunanoyo/NemoChonk-Nano-95B-A7B-Preview-GSQ-RCO-Abliterated-GGUF`, ревизия `e0b671c4` | `…-GSQ-RCO-IQ3_S-Abliterated.gguf`, `85dbc3df56e15bfd93f5a151cbd5b6e7fa67c4982ac4dc5ccff98be31acb6956` |

- `qwen4-uncensored`: шаги 1–2 из «Подготовки модели» (trunk40 и `iq_pack.py --compat-bf16`). Остальное — из `shared/qwen4`.
- `nemochonk-uncensored`: преобразование не нужно, vision и `tokenizer/` — из `shared/nemochonk`. В конфиге указана ссылка с обычным именем `…-GSQ-RCO-IQ3_S.gguf`: по имени с `-Abliterated` Strata не узнаёт сборку и неверно рассчитывает память.

**Общие файлы** (`/var/lib/strata/shared`; модели не зависят от каталогов друг друга, только от него):

| Каталог | Что внутри |
|---|---|
| `shared/qwen4` | второй шард (таблица n-грамм), `expert-profile.bin`, `mtp-rt-iq4nl/` и его исходник `mtp-Qwen4-35B-A3B-Q8_0.gguf`, `mmproj-F16.gguf`, `dense.bin` и `tokenizer/` (в `pack-trunk40` каждой модели — ссылки на них) |
| `shared/nemochonk` | `NemoChonk-Nano-95B-A7B-Vision.strata`, `tokenizer/`, `tokenizer-serve/` (его создаёт Strata), неиспользуемый DMTP5 |

Веса обычной версии и версии без цензуры — отдельные файлы, но одинаковые блоки хранятся на XFS один раз (`agent-skills/strata-models/share_blocks.py`): у NemoChonk 39,9 из 40,0 ГБ, у Qwen4 15,7 из 19,9 ГБ. Вместе с общими файлами это освободило 56 ГБ. `du` считает общие блоки у каждого файла, реальный расход показывает `df`; при копировании на другой раздел файлы снова займут полный размер.

**Замеры** (01.01.2027, Strata 0.2.48, Ryzen 7 5800X3D, RTX 3060 Ti 8 ГБ, 64 ГБ DDR4-3200):

| | Qwen4-35B UD-IQ4_XS | NemoChonk 95B IQ3_S |
|---|---|---|
| генерация на новом тексте, код / текст | 117 / 112 ток/с | 46 / 47 ток/с |
| чтение промпта | около 2900 ток/с | около 1800 ток/с |
| возврат к разговору, 6 по кругу | 0,3 с | 0,45 с |
| загрузка с SSD | 1–1,5 мин | 1,5–2 мин |
| ОЗУ движка / свободно | 35 / 20 ГиБ | 33 / 21 ГиБ |
| 13 задач с проверяемым ответом (код, расчёты, JSON, инструменты, длинный контекст) | 45 из 52 (4 прогона) | 26 из 26 (2 прогона) |
| время одного такого прогона | 5–6 мин | 14–15 мин |

Ошибки Qwen4 — в основном в сложном коде (разбор cron, калькулятор, bash). Выборка мала, но совпадает с индексом Artificial Analysis (33,3 у NemoChonk против 23,9).

**Обычные и без цензуры** (01.01.2027; `bench` сразу после загрузки, модели подряд в одних условиях; задачи те же 13):

| | Qwen4 | Qwen4 без цензуры | NemoChonk | NemoChonk без цензуры |
|---|---|---|---|---|
| код / текст, ток/с | 98 / 87–92 | 96–100 / 92–99 | 44 / 44 | 44 / 44 |
| решено задач | 45 из 52 | 22 из 26 | 26 из 26 | 24 из 26 |
| токенов на два прогона | 61 тыс. | 67 тыс. | 70 тыс. | 85 тыс. |

Скорость одинаковая. Разница в качестве в пределах случайной; одна из двух ошибок NemoChonk без цензуры спорная (количество «350 м» вместо числа 350). Результат 117 / 112 ток/с у Qwen4 из таблицы выше в этом замере не повторился, причина не выяснена.

`bench` повторяет одни и те же запросы: сравнивать первый прогон после загрузки, второй идёт по прогретым кэшам. На 31 ГБ ОЗУ (23.12.2026) Qwen4 давала 88 / 84 ток/с, llama.cpp — 44 / 40.
