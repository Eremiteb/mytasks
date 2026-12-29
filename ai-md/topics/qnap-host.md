# QNAP: железо, ОС, cron, корень

Оглавление — [cloud_backup_qnap.NOTES.md](../cloud_backup_qnap.NOTES.md).

## QNAP: железо и ОС

- **4 ядра** (`/sys/devices/system/cpu/online` = `0-3`). `nproc` нет — `get_local_nproc()` считает `grep -c '^processor' /proc/cpuinfo`. Load ~2–3 на 4 ядрах — не насыщение CPU: узкое место искать в однопоточных участках (ssh/wireguard-go) и сети.
- Entware — минимальная сборка, arch `aarch64-k3.10`, bind-mount `/opt` ← `/share/CACHEDEV1_DATA/Public/entware` (= `/share/Public/entware`). Установлено: `ash bash egrep fgrep find grep nano ncat netstat opkg scp sh sqlite3 ssh ssh-agent ssh-keygen ssh-keyscan ssh-keysign stat unzstd wg wg-quick wireguard-go xargs xxd zstd zstdcat zstdgrep zstdmt`.
- **Нет:** `iostat`, `vmstat`, `top`, `sysstat`, **`timeout`** (ни пакетом, ни applet). Ограничения по времени — `ncat --idle-timeout`/`-w`, фоновый `sleep N && kill` или цикл с лимитом попыток. Внешний `timeout` даёт `rc=127` (так ломался `network_speed_test`). На удалённом сервере (Ubuntu, GNU coreutils) `timeout` есть.
- Entware не зарегистрирован как QPKG; после обновления прошивки bind-mount `/opt` может отвалиться → нет `/opt/bin/bash`, cron падает молча. `ensure_entware_mount()` без `/opt` не работает. Поэтому ежеминутную строку crontab, которая возвращает bind-mount ([docs/cloud_backup_qnap.md](../../docs/cloud_backup_qnap.md), «Планирование запуска на QNAP»), не удалять: она работает на чистом `/bin/sh`.
  Данные Entware не страдают; ручное восстановление — `mkdir -p /opt && mount --bind /share/Public/entware /opt`.

## Cron на QNAP

- `crond` (BusyBox, без `@reboot`; «При запуске» в QTS нет) запущен как `/usr/sbin/crond -d 9 -c /tmp/cron/crontabs` и читает live-файл `/tmp/cron/crontabs/admin` (tmpfs, обнуляется при перезагрузке), не `/etc/config/crontab`. Постоянные строки — **в оба места** (`/etc/config/crontab` пересоздаёт live-файл при загрузке). Применить: `crontab /etc/config/crontab`, затем `/etc/init.d/crond.sh restart`. «cron есть, а не работает» — сначала проверять это.

## Корень и `/root`

- Корень QNAP — `tmpfs` 205 МиБ, пересобирается при загрузке; штатно занято ~184 МиБ: 130 МиБ — `/opt/rfs_usr.img` (loop0 → `/usr`, под bind-mount Entware; `du` не видит — смотреть `mount --bind / <tmp>`), остальное — QTS. При переполнении LVM не пишет `/etc/lvm/cache`.
- Поверх `/root` — `tmpfs` 8 МиБ (`roottmp`). Переподключение — ежеминутная строка в crontab, идемпотентная по `/proc/mounts`:
  ```sh
  * * * * * grep -q '^roottmp /root ' /proc/mounts || { d=/tmp/.rootcopy; rm -rf "${d}"; mkdir "${d}" && cp -a /root/. "${d}/" && mount -t tmpfs -o size=8m,mode=0755 roottmp /root && cp -a "${d}/." /root/; rm -rf "${d}"; }
  ```
  Бэкап crontab до правки — `/etc/config/crontab.bak-rootguard`. Откат: удалить строку, `crontab /etc/config/crontab`, `umount /root`. Защищён только `/root`; `/etc` и `/var` закрыть нельзя — туда пишет QTS.
- DataVol1 (на 2026-11-20): пул `tp1` 5457,6 ГиБ (5,33 ТиБ), тонкий том `lv1` 5456,6 ГиБ — по размеру пула, ФС ~5,3 ТиБ. Моментальные снимки отключены по решению пользователя: резерв выключен (`snapshot_reserved_enable = -2` в `qlvm.conf`), расписание выключено, единственный снимок от 2026-11-16 удалён. Расширение через QTS («Хранилище и моментальные снимки» → Управлять → Действия → Изменить размер тома → «Задать емкость пула»); QTS при этом предупреждает о превышении физической ёмкости пула — том не уменьшить, заполнение пула контролировать. Включать снимки обратно не расширив пул нельзя: они делят пул с томом.

## IO-метрики без iostat

- Поле 13 `/proc/diskstats` (1-индексация) — мс с незавершёнными I/O; на нём `iostat` считает `%util`. `get_local_io_device()`/`get_local_io_raw()` читают напрямую.
- Устройство ФС — через `df -P` (BusyBox `df` без `-P` переносит длинное имя на отдельную строку).
- `/dev/mapper/cachedev1` в `/proc/diskstats` — `dm-N`; сопоставлять **по major:minor**, не по имени. `stat -c '%t %T'` даёт hex — переводить `$((16#...))` (пример: `fb 9` → `251 9 dm-9`).
