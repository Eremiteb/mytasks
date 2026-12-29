# Резервное копирование на QNAP: `cloud_backup_qnap.sh`

Обзор и оглавление — [README.md](../README.md).

## `cloud_backup_qnap.sh`

Резервное копирование `/opt/esimych-cloud` с удалённого сервера через WireGuard VPN. Скрипт запускается **на самом QNAP NAS** (Entware cron / Task Scheduler) без `sudo`; вокруг копирования выполняет на `REMOTE_HOST` `docker compose down`/`up -d`. Подключение к серверу — по SSH-ключу (`REMOTE_SSH_KEY`); пароль используется только при наличии `sshpass`.

**Особенности:**
- Shebang `#!/opt/bin/bash` — Entware bash напрямую (штатный `/bin/sh` на QTS не поддерживает массивы/`local`/`${!var}`)
- `PATH` дополняется `/opt/sbin:/opt/bin` (Entware), т.к. QTS не содержит `wg-quick`, `wg`, `zstd`
- Нет sudo-кода — Task Scheduler/cron на QNAP и так выполняют скрипт от root
- **WireGuard поднимается в обход `wg`/`wg-quick`** — на части моделей QTS (проверено на ядре 4.2.8 aarch64) консольная утилита `wg(8)` не работает в принципе (`Protocol not supported`), поэтому туннель поднимается напрямую через userspace UAPI-сокет `wireguard-go` (см. `wg_up_userspace`/`wg_conf_get` в коде)
- Основной способ аутентификации — SSH-ключ (`REMOTE_SSH_KEY`); пароль
  используется только если одновременно заданы `REMOTE_PASSWORD` и доступен
  `sshpass`
- Автоматически переподключает bind-mount `/opt` → `ENTWARE_DATA_DIR`, если он слетел после перезагрузки NAS (`ensure_entware_mount`)
- Очистка корзины и версий Nextcloud (`occ trashbin:cleanup`, `occ versions:cleanup`) пропускается полностью: приложения `files_trashbin` и `files_versions` отключены (`occ app:disable`), в логе — события `occ_trashbin_skipped` и `occ_versions_skipped`
- При доступном `zstd` удалённый поток сжимается командой `zstd -5 --threads=0 -c`: уровень 5 выбран как компромисс между дополнительным сжатием и нагрузкой на удалённый сервер; при отсутствии `zstd` сохраняется автоматический переход на `pigz -1` или `gzip -1`

**Предварительная настройка на QNAP** (разово, вручную) подробно описана в шапке самого скрипта: установка Entware, пакетов (`opkg install bash wireguard-tools wireguard-go ncat xxd zstd coreutils-stat`), создание конфига WireGuard-клиента с отдельным peer/IP, проверка userspace UAPI-сокета, копирование SSH-ключа на сервер, заполнение `conf/cloud_backup_qnap.conf` и (опционально, только для `RAW_TRANSFER_ENABLED="1"`) открытие порта передачи в фаерволе удалённого сервера — см. шаг 8 в шапке скрипта.

**Конфигурация** (`conf/cloud_backup_qnap.conf`, см. `.example`):

| Параметр          | По умолчанию               | Описание                                       |
|-------------------|-----------------------------|------------------------------------------------|
| `WG_INTERFACE`    | *(обязательно)*             | Имя WireGuard-интерфейса (напр. `wg0-qnap`)    |
| `WG_CONF_FILE`    | `/opt/etc/wireguard/<WG_INTERFACE>.conf` | Путь к конфигу WireGuard на QNAP |
| `WG_SOCK`         | `/var/run/wireguard/<WG_INTERFACE>.sock` | UAPI-сокет `wireguard-go` (его же подменяют тесты) |
| `WG_ENDPOINT`     | *(пусто)*                   | Необязательное переопределение публичного endpoint WireGuard в формате `IPv4:port`; если пусто, берётся `Endpoint` из `/opt/etc/wireguard/<WG_INTERFACE>.conf` |
| `ENTWARE_DATA_DIR`| `/share/Public/entware`     | Постоянный каталог Entware, который скрипт при необходимости подключает в `/opt` |
| `REMOTE_HOST`     | *(обязательно)*             | Внутренний VPN-адрес удалённого сервера; при смене публичного IP не меняется |
| `REMOTE_USER`     | *(обязательно)*             | Логин SSH                                      |
| `REMOTE_PASSWORD` | *(необязательно, пусто)*    | Пароль SSH (используется только если найден `sshpass`) |
| `REMOTE_SSH_KEY`  | *(рекомендуется)*           | Путь к приватному SSH-ключу                    |
| `REMOTE_SSH_PORT` | `22`                        | Порт SSH                                       |
| `REMOTE_PATH`     | `/opt/esimych-cloud`        | Путь к папке на удалённой системе              |
| `BACKUP_DIR`      | *(обязательно)*             | Папка на QNAP для резервных копий (напр. `/share/Public/backups`) |
| `WG_KEEP_UP`      | `0`                         | Оставить WireGuard активным после завершения   |
| `BACKUP_KEEP_COUNT` | `5`                       | Сколько последних резервных копий и логов хранить |
| `NEXTCLOUD_SERVICE_NAME`         | `nextcloud` | Имя Nextcloud-сервиса в `docker compose` для команд `occ` |
| `SERVICES_START_RETRIES`         | `3`       | Число попыток запуска и проверки сервисов после бэкапа |
| `SERVICES_START_RETRY_DELAY_SEC` | `15`      | Пауза между повторными попытками запуска сервисов |
| `OPTIMIZE_MARIADB_BEFORE_BACKUP` | `0`       | Выполнить оптимизацию MariaDB перед архивом    |
| `MARIADB_SERVICE_NAME`           | `mariadb` | Имя MariaDB-сервиса в `docker compose`         |
| `MARIADB_PURGE_BINLOGS`          | `0`       | Очистить старые binary logs                    |
| `MARIADB_TRUNCATE_GENERAL_LOG`   | `1`       | Очистить `general.log` перед архивом           |
| `DB_OPTIMIZE_INTERVAL_DAYS`      | `7`       | Интервал выполнения включённой оптимизации MariaDB; дата последнего запуска хранится в `state/cloud_backup_qnap-db-optimize.state` |
| `SSH_CIPHERS`                    | `chacha20-poly1305@openssh.com,aes128-gcm@openssh.com,aes256-gcm@openssh.com,aes128-ctr` | Приоритет SSH-шифров; `chacha20-poly1305` первым, т.к. на слабых ARM-чипах без аппаратного AES он обычно быстрее программного AES-GCM/CTR, а расшифровку входящего потока бэкапа выполняет именно QNAP |
| `RAW_TRANSFER_ENABLED`           | `0`       | Передавать поток бэкапа через сырой TCP (`nc`/`ncat`) внутри WireGuard-туннеля в обход дополнительного слоя SSH-шифрования — см. раздел «Передача в обход SSH-шифрования» ниже. `0` — обычная передача через SSH (без изменений) |
| `RAW_TRANSFER_PORT`              | `8873`    | TCP-порт для приёма потока на удалённом сервере (нужно один раз открыть в фаерволе, см. шаг 8 в шапке скрипта) |
| `RAW_TRANSFER_CONNECT_RETRIES`   | `10`      | Число попыток подключения к листенеру (по 2 сек между попытками) |
| `RAW_TRANSFER_REMOTE_TIMEOUT_SEC`| `21600`   | Потолок времени жизни удалённого листенера (защита от зависшего процесса, если QNAP так и не подключился) |
| `RAW_TRANSFER_STATUS_POLL_RETRIES` | `5`     | Число попыток получить статус завершения удалённого пайплайна после приёма данных |
| `NETWORK_SPEED_TEST_MB`          | `50`      | Размер тестовой передачи (МБ) для замера реальной скорости сети QNAP↔REMOTE_HOST перед началом бэкапа (событие `network_speed_test`) |
| `BACKUP_DEGRADATION_MIBS_THRESHOLD` | `4`    | Порог средней скорости, ниже которого создаётся `backup_degradation` |
| `SERVICES_SETTLE_SECS`           | `5`       | Пауза после остановки сервисов, с              |
| `WG_UP_WAIT_SECS`                | `2`       | Пауза после подъёма WireGuard, с               |
| `WG_PING_ATTEMPTS`               | `3`       | Число попыток проверки связи через VPN         |
| `WG_PING_TIMEOUT_SECS`           | `5`       | Тайм-аут одной попытки проверки связи, с       |
| `WG_PING_RETRY_SECS`             | `5`       | Пауза между попытками проверки связи, с        |
| `SSH_CONNECT_TIMEOUT_SECS`       | `30`      | Тайм-аут SSH-подключения, с                    |
| `COMP_ZSTD_CMD`                  | `zstd -5 --threads=0 -c` | Команда сжатия на удалённом сервере при наличии `zstd`; флаг `-c` обязателен |
| `COMP_PIGZ_CMD`                  | `pigz -1` | Команда сжатия на удалённом сервере при наличии `pigz` |
| `COMP_GZIP_CMD`                  | `gzip -1` | Команда сжатия на удалённом сервере (запасной вариант) |

**Безопасность:**
- `NEXTCLOUD_SERVICE_NAME`, `MARIADB_SERVICE_NAME` проверяются по шаблону `A-Za-z0-9._-`; `REMOTE_HOST` — по `A-Za-z0-9._:-` (двоеточие для IPv6); `REMOTE_PATH` — абсолютный путь из `A-Za-z0-9._/-`. Значения, которые не подходят, останавливают скрипт до начала работы.
- `umask 022`: архивы и логи читаются всеми (их читает `check_backups.sh` по NFS), но записывает только владелец. Временные файлы raw-transfer на удалённом сервере создаются через `mktemp`.

**Логи:** JSONL-файл `logs/cloud_backup_qnap-YYYY-MM-DD-HH-MM-SS.jsonl` на QNAP. Хранится `BACKUP_KEEP_COUNT` последних файлов (см. `cleanup_logs`, тот же параметр, что и для архивов).

**Диагностика скорости:** перед передачей и во время неё скрипт фиксирует
сетевой тест, RTT, load average, доступную память и IO QNAP. Итоговое событие
`backup_metrics` содержит размер, длительность, среднюю скорость и агрегированные
ресурсные показатели. При скорости ниже
`BACKUP_DEGRADATION_MIBS_THRESHOLD` создаётся `backup_degradation` с вероятной
причиной. Ошибки raw-transfer дополняются снимком состояния удалённого сервера.

После бэкапа `docker compose up -d` и состояние контейнеров проверяются до `SERVICES_START_RETRIES` раз. Сбоем считаются контейнеры в состоянии `unhealthy`, `dead`, `restarting` или `Exited` с ненулевым кодом; `Exited (0)` (контейнеры-сироты удалённых из compose сервисов, одноразовые init-контейнеры) сбоем не считается. Если после всех попыток сбойные контейнеры остаются, в лог записывается `docker compose ps -a`, а сам скрипт завершается с ненулевым кодом.

**Передача в обход SSH-шифрования (`RAW_TRANSFER_ENABLED`):** при значении
`1` сжатый поток передаётся через сырой TCP внутри WireGuard-туннеля, без
дополнительного SSH-шифрования. WireGuard продолжает обеспечивать
конфиденциальность и целостность; SSH используется для управляющих команд и
запуска листенера.

Для корректного завершения потока используются:
- удалённая сторона: **`nc -N -l ...`** — без флага `-N` OpenBSD nc не закрывает сокет по EOF своего stdin и висит до `RAW_TRANSFER_REMOTE_TIMEOUT_SEC` (часы) вместо того, чтобы завершиться сразу после отправки всех данных;
- сторона QNAP: **`ncat --recv-only ... < /dev/null`** — флаг запрещает
  отправку локального stdin, а перенаправление позволяет процессу завершиться
  после получения EOF от сервера.

Порт `RAW_TRANSFER_PORT` нужно открыть в фаерволе удалённого сервера. При
недоступности `nc` или исчерпании попыток подключения скрипт автоматически
переходит на SSH-передачу.

Raw TCP не имеет собственного шифрования и аутентификации: защиту даёт только WireGuard. Включайте
`RAW_TRANSFER_ENABLED=1`, только если все пиры WireGuard доверенные; правило фаервола в шапке скрипта
ограничивает порт подсетью WireGuard. Файлы статуса и ошибок на удалённом сервере создаются через `mktemp`
(`/tmp/.<имя>-raw-status.XXXXXX`); если это не удалось, передача идёт через SSH (`raw_transfer_mktemp_failed`).

**Имя архива:** `cloud_backup_qnap-YYYY-MM-DD.tar.zst` или `cloud_backup_qnap-YYYY-MM-DD.tar.gz`.

**Поведение при существующем архиве:**
- `tar.gz` и `tar.zst` проверяются на целостность перед дозаписью (`gzip -t` / `zstd -t`)
- валидный архив за текущую дату дополняется новым сжатым потоком
- битый или пустой архив удаляется и пересоздаётся
- если утилита проверки (`gzip` или `zstd`) недоступна, скрипт не дозаписывает, а создаёт архив заново

**Встроенные исключения при архивировании (всегда включены):**
- `tmp/*`, `cache/*`, `.cache/*` в корне `REMOTE_PATH`
- `data/*/uploads/*`
- `data/*/files_trashbin/uploads/*`
- `data/*/cache/*`
- `data/appdata_*/preview/*`
- `data/appdata_*/thumbnails/*`
- `data/appdata_*/css/*`
- `data/appdata_*/js/*`

Эти excludes жёстко заданы в скрипте и не настраиваются через `conf/cloud_backup_qnap.conf`.

**Планирование запуска на QNAP** — `crontab` QNAP. `crond` (BusyBox) читает live-файл `/tmp/cron/crontabs/admin` на tmpfs, а постоянная копия `/etc/config/crontab` пересоздаёт его при загрузке, поэтому строки добавляются в `/etc/config/crontab` и применяются `crontab`:
```sh
vi /etc/config/crontab
# бэкап каждый день в 04:00:
0 4 * * * /opt/bin/bash /share/Public/tasks/cloud_backup_qnap.sh >/dev/null 2>&1
# Entware не поднимается автозапуском QTS — возвращать bind-mount /opt раз в минуту:
* * * * * [ -x /opt/bin/opkg ] || mount --bind /share/Public/entware /opt
crontab /etc/config/crontab
/etc/init.d/crond.sh restart
```

**Важно:** не вызывайте скрипт через `sh`: системный `/bin/sh` QTS — не bash, а явный `sh …` игнорирует шебанг `#!/opt/bin/bash`.

**Режим dry-run:** `-n, --dry-run` — печатает план без изменений: `/opt` Entware не монтируется, WireGuard не поднимается (если интерфейс неактивен, проверки удалённого сервера пропускаются), замер скорости сети и диагностика нагрузки не запускаются, сервисы не останавливаются, архив не создаётся, файл состояния оптимизации БД не обновляется; показываются компрессор, режим дозаписи и старые копии, которые были бы удалены.
