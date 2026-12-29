---
name: pc-diagnostics
description: Диагностика рабочего компьютера (Garuda Linux, KDE Wayland) — журнал с последней загрузки, упавшие службы и таймеры, coredump, диски, NFS, память, нагрузка CPU/GPU, звук, принтер. Использовать по словам «проверь логи», «проверь систему», «почему упало / не работает / тормозит», «что грузит» о самом компьютере. Не для сервера esimych-cloud.
---

# Диагностика рабочего компьютера

Сначала только чтение. Правка системы — после названной причины и согласия пользователя, root — `sudo -A` одним вызовом.

## Общий осмотр

Независимые команды запускать параллельно; длинный вывод сворачивать по повторам, а не показывать целиком.

```bash
systemctl --failed --no-pager; systemctl --user --failed --no-pager
journalctl -b -p warning --no-pager -o cat | sort | uniq -c | sort -rn | head -40
journalctl -b -k -p err --no-pager -o short-iso | tail -40
coredumpctl list --since "-7 days" --no-pager | tail -15
journalctl --list-boots --no-pager | tail -5
systemctl list-timers --all --no-pager; systemctl --user list-timers --all --no-pager
df -h -x tmpfs -x devtmpfs -x efivarfs; free -h; swapon --show
```

Затем по каждой находке:

- **Служба упала** — `systemctl [--user] show <юнит> -p Result -p ExecMainStatus -p TriggeredBy` и её журнал за несколько
  запусков: разовый сбой или повторяется. Для скриптов mytasks причина — в `logs/<скрипт>-*.jsonl`; имена юнита и
  скрипта различаются дефисом и подчёркиванием.
- **Coredump** — `coredumpctl info <PID>`; сверить время с обновлением пакета в `/var/log/pacman.log`.
- **После обновления сломалось** — последние транзакции в `/var/log/pacman.log`, файлы `.pacnew`, снимки `snapper list`.
- **Нагрузка** — `ps -eo pid,comm,%cpu,%mem,etime --sort=-%cpu | head`; GPU — `nvidia-smi`; температуры — `sensors`.
  Локальная модель (`strata.service`) занимает видеопамять штатно.
- **Диски** — `btrfs device stats /`; SMART — `sudo -A smartctl -a <диск>`. История — в `system_monitor` (`system_reports/latest.html`).

## Известные ловушки

- **`/mnt/store` завис, «nfs: server … not responding», процесс в D** — диски обычно целы: зависло одно чтение на NFS.
  Лечится переподключением клиента (`ss -K`), команда и адрес — в `~/.config/ai-context/machine-notes.md`.
- **Нет звука сзади** — датчик переднего гнезда ложно показывает «вставлено»: порт «Линейный выход» и
  `Auto-Mute Mode` = Disabled. После перезапуска PipeWire Firefox молчит до паузы или перезагрузки вкладки, поэтому
  проверять тоном через `pw-play --target <sink>`.
- **Принтер P1005: задания висят** — в `journalctl -u cups` строка `Plugin version … mismatch`: после обновления `hplip`
  нужен плагин той же версии и повторная прошивка.
- **`/mnt/copy` — ntfs3**: предупреждения о томе проверять до записи на него, `ntfs-3g` намеренно удалён.
- **Swap** — основной zram, файлы в `/var/lib/swapspace` появляются только при нехватке памяти; это не утечка.

## Отчёт

Таблица: проблема, доказательство (строка журнала и время), разовая или повторяется, что предлагается. Отдельно —
шум, который можно не трогать, и почему. Чего проверить не удалось, назвать.
