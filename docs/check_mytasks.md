# Настройка и проверка машины: `check_mytasks.sh`

Обзор и оглавление — [README.md](../README.md).

## `check_mytasks.sh`

Стартовая настройка mytasks на машине и регулярная проверка его сервисов и заданий.

**Порядок работы:**
1. Определяет семейство ОС по `/etc/os-release` (сначала `ID`, затем `ID_LIKE`):

   | Семейство | Дистрибутивы (примеры) | Пакеты | Обновление системы |
   |---|---|---|---|
   | `arch` | Arch, Garuda, Manjaro, EndeavourOS, CachyOS, Artix, ArcoLinux, SteamOS | `pacman` | Garuda — `garuda-update --noconfirm`, иначе `pacman -Syu` |
   | `debian` | Debian, Ubuntu (и *buntu), Mint/LMDE, Pop!_OS, elementary, Zorin, KDE neon, MX, Kali, Deepin, Devuan, Raspberry Pi OS | `apt-get` | `apt-get update && apt-get -y full-upgrade` |
   | `redhat` | Fedora, RHEL, CentOS Stream, Rocky, Alma, Oracle, Amazon, Nobara, Mageia; Fedora Atomic (Silverblue, Kinoite, Bazzite) | `dnf`/`yum`; Atomic — `rpm-ostree` | `dnf -y upgrade --refresh` / `yum -y update` / `rpm-ostree upgrade` |
   | `suse` | openSUSE Leap/Tumbleweed/Slowroll, SLES; MicroOS — `transactional-update` | `zypper` | Tumbleweed/Slowroll — `zypper dup`, Leap/SLES — `zypper update` |
   | `alpine` | Alpine, postmarketOS (без systemd) | `apk` | `apk update && apk upgrade` |
   | `void` | Void (runit) | `xbps-install` | `xbps-install -Syu xbps && xbps-install -Syu` |
   | `gentoo` | Gentoo, Funtoo, Calculate | `emerge` | `emaint sync -a && emerge -uDN @world` (может идти часы) |
   | `solus` | Solus | `eopkg` | `eopkg upgrade -y` |
   | `nixos` | NixOS — пакеты и службы объявляются в `configuration.nix`, автоустановка пакетов отключена | — | `nixos-rebuild switch --upgrade` |

   Нераспознанная ОС — явное предупреждение с её `ID`/`ID_LIKE`: пакеты ставятся вручную либо семейство задаётся в `OS_FAMILY`. Без systemd юниты не создаются (службы включаются средствами своего init).

   **Alpine / postmarketOS:** скрипты mytasks на Bash, а в Alpine по умолчанию только busybox — перед первым запуском выполните `apk add bash`; GNU `find`/`coreutils` (нужны `find -printf`, `stat -c` и т.п.) скрипт проверит как зависимости `gnu:find`/`gnu:stat` и предложит `findutils`/`coreutils`. **NixOS:** нет `/bin/bash`, `/usr/bin/python3`, `/usr/bin/sleep` — шебанги и юниты mytasks используют `/usr/bin/env`; пакеты объявляйте в `configuration.nix`.
2. **Обязательно обновляет систему** штатной командой своего семейства (столбец «Обновление системы»; одно повышение прав) — до любых изменений. Если обновление не удалось или для ОС не поддерживается, пакеты в этом запуске не ставятся (в rolling-дистрибутивах установка без обновления — неподдерживаемое частичное обновление), остальные проверки идут. После обновления ядра или при флаге `/run/reboot-required` скрипт напоминает о перезагрузке. В режимах `--status`, `--no-create` и без терминала/окон без `--yes` обновление не выполняется; `GARUDA_UPDATE="no"` — на Garuda чистый `pacman -Syu` вместо `garuda-update`.
3. Затем прописывает себя в автозагрузку: user-юнит `check-mytasks.service` при входе в графический сеанс первым шагом запускает `check-store-mount.sh` (проверка точек монтирования из `/etc/fstab`), затем `check_mytasks.sh --no-create --notify` (таблица в журнале и уведомление о проблемах).
4. Записывает каталог mytasks — каталог, откуда запущен скрипт, — в `conf/check_mytasks.conf` (`MYTASKS_DIR`). Если репозиторий перенесён и каталог в конфиге другой, предупреждает и предлагает обновить его, а затем и все юниты.
5. При первом запуске (нет `conf/check_mytasks.conf`) проводит мастер всех отсутствующих конфигов по `conf/*.conf.example`, `music_downloader/*.json.example` и `books_library/*.json.example` (кроме `cloud_backup_qnap.conf`): окна `zenity` (без него — `kdialog`), без графики — вопросы в терминале. Описание каждого значения берётся из комментариев примера, значения по умолчанию — из примера с подстановкой `@MYTASKS_DIR@`/`@HOME@`. Строки примера без изменений копируются как есть (`${HOME}` и т.п. сохраняются).
6. Проверяет зависимости — все обязательные, ставятся без вопросов, в том числе с `--yes` (неприменимые к машине отсекают условия `family:`/`fs:`/`cmd:`) — и ставит пакеты менеджером своего семейства одним запросом прав.
7. Проверяет задания и для каждого отсутствующего или неработающего выводит предупреждение с описанием и вопрос «создать?»: «да» — создаёт, «нет» — ничего не меняет и в этом запуске больше не спрашивает.

Кнопки окон: **«Отмена»** относится только к текущему окну (конфиг не создаётся, поле остаётся со значением по умолчанию); **«Стоп»** (в терминале — ответ «стоп») прерывает весь процесс — дальше ничего не спрашивается и не меняется, уже сделанное остаётся, выводится итоговая таблица; продолжить — запустить скрипт снова. «Стоп» есть во всех окнах `zenity`; у `kdialog` — кнопкой в вопросах «да/нет» и пунктом «■ Стоп» в списках (в полях ввода kdialog третьей кнопки нет), поэтому `zenity` выбирается первым (`UI="kdialog"` — принудительно kdialog). Значение по умолчанию, которое можно определить на машине, мастер подставляет сам: `OS_FAMILY` — семейство по `/etc/os-release`.
8. Печатает таблицу состояния в начале и (если что-то менялось) итоговую.

**Задания по умолчанию** (массив `JOBS` в начале скрипта, переопределяется в конфиге):

| Задание | Вид | Что делает |
|---|---|---|
| `check-mytasks.service` | user-юнит | при входе в сеанс: `check-store-mount.sh` (точки монтирования из `/etc/fstab`), затем сам скрипт |
| `conf/check_mytasks.conf` | конфиг | каталог mytasks, семейство ОС, способ повышения прав |
| `system-monitor.timer` | системный юнит | `system_monitor.sh` каждые 6 ч: запускает root-копию из `ROOT_LIB_DIR` в песочнице systemd |
| `system_monitor.sh`, `system_monitor.conf` | root-file | root-копии (`root:root`) в `ROOT_LIB_DIR` и настройки в `ROOT_CONF_DIR`; «отличается» — содержимое или права не совпадают с исходником, обновление с подтверждением |
| `check-backups.timer` | user-юнит | `check_backups.sh` раз в сутки |
| `sources.timer` | user-юнит | `sources.sh` ежедневно в 21:30, пропущенный запуск — после загрузки; ждёт окончания скачивания музыки, блокирует выключение до конца |
| `agent-skills-sync.timer` | user-юнит | `install_agent_skills.sh --apply` раз в сутки: индекс `ai-md`, навыки и хуки на всех устройствах |
| `beufm-recorder.service` | user-юнит | `music_downloader/beufm_recorder.py` постоянно: запись эфира Beu FM |
| `enable-linger` | linger | `loginctl enable-linger` пользователя: user-службы (запись эфира) работают с загрузки, без входа в сеанс |
| `beufm-recorder` | работа службы | запись эфира идёт: лог `logs/beufm_recorder-*.jsonl` обновлялся не позже 20 мин назад и без ошибок, иначе `systemctl --user restart` |
| `music-downloader.timer` | user-юнит | `music_downloader.sh` ежедневно в 21:00, пропущенный запуск — после загрузки |
| `books-library.service` | user-юнит | `books_library/books_library.py serve` постоянно: веб-интерфейс библиотеки книг на 127.0.0.1:8090 |
| `books-library-rework.timer` | user-юнит | `books_library/books_library.py scan` ежедневно в 04:30 и через 10 мин после каждой загрузки, пропущенный запуск — после загрузки: индексация каталога книг |
| `host-checks.timer` | user-юнит | `getip.sh` и `btrfs_monitor.sh` через 5 мин после загрузки и каждые 6 ч (00/06/12/18 ч), пропущенный — после загрузки; сбой одной проверки не мешает другой |
| `crontab` | старый cron | в crontab нет строк `music_downloader.sh`, `sources.sh`, `btrfs_monitor.sh`, `getip.sh` (иначе — второй, параллельный запуск); исправление — удаление строк вместе с комментарием `# mytasks:` |
| `conf/check_backups.conf`, `conf/sources.conf`, `music_downloader/music_downloader.json`, `books_library/books_library.json` | конфиг | создаются мастером |
| `music_downloader/venv` | venv | `music_downloader/setup_venv.sh` |
| `system_monitor/system_monitor.db`, `music_downloader/music_downloader.db`, `books_library/books_library.db` | база данных (`db`) | проверка — `<команда> --dry-run` (`system_monitor.sh --migrate-db`, `music_downloader.py --migrate-db`, `books_library/books_library.py --migrate-db`): строка `[dry-run] будет:` — база отсутствует или устарела (ВНИМАНИЕ), иначе OK со «схема vN»; исправление — `<команда>` от пользователя; нет исполняемого файла — ВНИМАНИЕ, при исправлении «не создана: нет …» |
| `strata.service`, `stratactl` | user-юнит, ссылка | движок Strata: `strata.service` на 127.0.0.1:8083 (если есть `~/.local/src/strata/build-q4lite/strata`); ссылка `~/.local/bin/stratactl` — если есть каталог `~/.local/src/strata` |

Шаблоны юнитов и автозапуска лежат в `systemd/` (`systemd/*.service|timer` — системные, `systemd/user/` — пользовательские, `systemd/autostart/` — XDG autostart) и содержат плейсхолдер `@MYTASKS_DIR@`; установленный файл, отличающийся от отрисованного шаблона (старая версия или другой каталог), отмечается «отличается» и предлагается к обновлению. Порядок между заданиями задан `After=`: `sources.service` начинается после `music-downloader.service`, `check-backups.service` — после `sources.service` (действует и когда оба таймера догоняют пропуск сразу после загрузки). Таймеры включаются с `--now`, сервисы входа в сеанс — только `enable`.

**Таблица состояния** (`--status`): вид, задание, установлено (есть/нет/отличается/другой путь), автозапуск (включён), состояние (ожидает/работает/при событии/ошибка/не запущен), итог (`OK`, `ВНИМАНИЕ`, «не требуется») и описание; ниже — все зависимости с пакетом для текущего семейства.

**Требования стека к машине:** `conf/check_mytasks.requirements` — в Git, единый источник `JOBS` и `DEPS` (подключается `source`, в том числе root-шагами). При изменении стека (скрипт, юнит, зависимость, системная настройка) правится этот файл, а не сам скрипт. Машинные дополнения (имена устройств, личные службы) — `JOBS+=(…)` в `conf/check_mytasks.conf` (образец — в `conf/check_mytasks.conf.example`); под root этот файл не читается, поэтому там — проверки без root (`sys-check`) и рекомендуемые (`opt`).

Виды заданий для системных условий:
- `system-off|ЮНИТ||условие|описание` — юнит ОС должен быть выключен: не установлен — OK; включён или работает — ВНИМАНИЕ, исправление `systemctl disable --now` (root-шаг `__root-disable`, только юниты из `JOBS`);
- `sys-key|ФАЙЛ|КЛЮЧ = значение|условие|описание` — настройка в системном файле (сравнение без пробелов и кавычек): совпадает — OK; есть действующая или закомментированная строка — ВНИМАНИЕ, исправление заменой строки (`__root-set-key`) с копией `ФАЙЛ.bak-ГГГГММДД-ЧЧММСС`; ключа нет совсем — ВНИМАНИЕ с просьбой добавить строку вручную (не исправляется);
- `sys-check|ИМЯ|ПРИЗНАКИ|условие|описание` — только проверка признаков условия, без исправления;
- `root-file` с каталогом `abs` — системный файл по полному пути назначения (`/etc/…`): имя задания — путь, параметр `ИСТОЧНИК:abs:РЕЖИМ` (источник — относительно каталога mytasks, шаблоны лежат в `etc/` репозитория); прежний файл сохраняется как `ИМЯ.bak-ГГГГММДД-ЧЧММСС`, в каталогах `*/systemd/*` выполняется `systemctl daemon-reload`.

Новые признаки условий: `nopath:ПУТЬ` (пути нет), `link:ССЫЛКА=ЦЕЛЬ` (символьная ссылка с такой целью), `swap:zram` (подкачка на zram). Признак `opt` в условии задания: проблема выводится как «рекомендуется», код возврата не меняется, с `--yes` не исправляется (только по вопросу «да»). В `DEPS` команда `file:ПУТЬ` считается установленной, если файл существует.

Системные требования стека (в `conf/check_mytasks.requirements`):
- обязательные: запрет сна (`/etc/systemd/sleep.conf.d/no-sleep.conf`); zram (проверка `swap:zram`; пакет `zram-generator` и `/etc/systemd/zram-generator.conf`, если у дистрибутива нет своей настройки);
- рекомендуемые: `fstrim.timer`; выключенный `btrfs-trim.timer` (корень на Btrfs); выключенный `cronie`; `paccache.timer` с override `paccache -k 1` / `-uk0`; `ParallelDownloads = 10` (Arch).

**Повышение прав** (обновление системы, системные юниты, пакеты): `SUDO_CMD="auto"` — `sudo -A` при заданном `SUDO_ASKPASS`, иначе `pkexec` в графическом сеансе, иначе `sudo` в терминале. Скрипт перезапускает сам себя с внутренними командами `__root-update`, `__root-install-units`, `__root-install-file`, `__root-enable`, `__root-linger`, `__root-pkg` — один запрос пароля на действие; эти вызовы логов не пишут. Root-шаги разбираются до пользовательского конфига и проверяют аргументы (пакеты — из `DEPS`, юниты и файлы — из `JOBS`, каталоги назначения принадлежат root, linger — только для вызвавшего пользователя). Root-копии (`root-file`: `system_monitor.sh` и его конфиг) ставятся в `ROOT_LIB_DIR` (`/usr/local/lib/mytasks`) и `ROOT_CONF_DIR` (`/etc/mytasks`); сам `check_mytasks.sh` запускается от root из домашнего каталога, как `sudo make install` — это осознанный компромисс. Правила обновления root-копий — в `ai-md/AI.md`.

**Конфигурация:** `conf/check_mytasks.conf` (пример `conf/check_mytasks.conf.example`, создаётся мастером): `MYTASKS_DIR`, `OS_FAMILY` (пусто — автоопределение), `SUDO_CMD`, `UI` (`auto`/`kdialog`/`tty`/`none`), каталоги `SYSTEM_UNIT_DIR`, `ROOT_LIB_DIR` (`/usr/local/lib/mytasks`, root-копии скриптов; подставляется в `@ROOT_LIB_DIR@`), `ROOT_CONF_DIR` (`/etc/mytasks`, root-копии настроек; `@ROOT_CONF_DIR@`), `USER_UNIT_DIR`, `AUTOSTART_DIR`, `BIN_DIR`, `KEEP_LOGS`, `SYSTEM_PYTHON` (пусто — `/usr/bin/python3`, где его нет — `python3` из PATH), `KERNEL_MODULES_DIR` (`/usr/lib/modules`, по нему определяется, что нужна перезагрузка после обновления ядра), параметры уведомления; при необходимости — свои массивы `JOBS` и `DEPS` (формат описан в начале скрипта). Если конфига нет, скрипт предупреждает и использует каталог запуска.

**Коды возврата:** `0` — всё на месте, `1` — есть незапущенные или не прописанные задания, конфиги или обязательные зависимости, `2` — ошибка аргументов.

**Использование:**
```sh
./check_mytasks.sh --status       # только таблица
./check_mytasks.sh --dry-run      # план: «[dry-run] будет: …»
./check_mytasks.sh                # предупреждения и вопросы «создать?» в окне
./check_mytasks.sh --yes          # создать всё без вопросов (конфиги по умолчанию, только обязательные пакеты)
./check_mytasks.sh --configure    # мастер для всех отсутствующих конфигов
./check_mytasks.sh --no-create --notify   # как в автозагрузке: без вопросов, уведомление о проблемах
```
Дополнительно: `--ask` — вопросы в терминале, даже если stdin не терминал; `--no-gui` — без окон `kdialog`/`zenity`.

**Режим dry-run:** `-n, --dry-run` — проверки и таблица как обычно; юниты, crontab, ссылки, автозапуск, конфиги и пакеты не меняются, окна не открываются; печатаются строки `[dry-run] будет: …` (для конфигов — со списком значений по умолчанию), в лог пишутся события `dry_<event>`.
