# JSON API

Обзор и оглавление — [README.md](../README.md).

## JSON API

Эндпоинты под `/api`, ответы — JSON. `GET /api` выдаёт список эндпоинтов (`API_HELP` в движке). API и CLI используют
одну и ту же логику: проверка параметров (`command_params`), запуск режима (`run_command`) и вывод плана. Поэтому
результат одинаков, и ошибки параметров одинаковы.

| Метод и путь | Что делает |
|---|---|
| `GET /api/books` | поиск: `q`, `author`, `series`, `genre`, `section`, `collection`, `subsection` (с `collection`), `fmt`, `lang`, `status`, `shelf`, `fav=1`, `dir`, `sort`, `page`, `per_page` (до 500). Ответ: `total`, `page`, `per_page`, `items`; у каждой книги `collections` — `section`, `collection`, `subsection`, `kind`, `source` |
| `GET /api/books/<id>` | книга с отметкой (`mark`), полками (`shelves`), сведениями (`details`: `key`, `label`, `values`) и ссылками (`links`: `page`, `file`, `read`, `raw` — для однокнижного zip) |
| `GET /api/books/<id>/file` | исходный файл книги как есть; для однокнижного zip — сам архив (распакованная книга — `/file/<id>`) |
| `POST /api/books/<id>/mark` | `{status?, rating?, favorite?, note?}` — частичное обновление отметки |
| `POST /api/books/<id>/shelves` | `{shelf_ids: [..]}` — заменить полки книги |
| `GET /api/authors`, `GET /api/series` | `q` (подстрока) или `l` (первая буква); до 1000 строк |
| `GET /api/genres`, `/api/sections`, `/api/shelves`, `/api/recent`, `/api/stats` | справочники и статистика (`watch` — состояние мониторинга) |
| `POST /api/watch` | `{action: start\|stop\|status}` — мониторинг каталога до перезапуска `serve` (см. [«Мониторинг каталога»](nightly.md#мониторинг-каталога)) |
| `POST /api/shelves` | `{name}` — создать полку (ответ 201) |
| `POST /api/shelves/<id>/delete` | удалить полку (книги не трогаются) |
| `POST /api/jobs` | фоновое задание (ответ 202, см. ниже) |
| `GET /api/jobs`, `GET /api/jobs/<id>` | список заданий и состояние одного: `state` (queued, running, done, failed), `output` (строки плана), `result`, `error` |
| `POST /api/progress` | позиция чтения (форма `id`, `ch`, `p`) — используется читалкой |

**Задания.** `POST /api/jobs` принимает `command` (`scan`, `migrate`, `fix-encoding`, `reflow`, `unpack-fb2zip`, `convert`,
`dedup`, `dedup-folders`, `unzip-books`, `author-variants`, `reconvert-fb2`, `fix-misplaced`, `merge-folder`,
`strip-suffix`, `name-variants`, `windows-names`, `enrich-epub`), `dry_run` (по умолчанию `true`), `confirm` и параметры режима — те же, что ключи CLI, в виде
полей JSON: `path`, `only`, `max_mb`, `workers`, `to`, `overwrite`, `skip_newer`, `exclude`, `author`, `title_mode`,
`toc`, `toc_depth`, `delete_source`, `allow_no_author` (только с `only: "html"`). Неизвестные параметры — 400. Задания хранятся в памяти сервера (последние ~100)
и при перезапуске сервиса теряются; отчёты и журналы записываются в `books_library/reports/`.

**Правило dry-run → боевой запуск.** Боевой запуск режимов, меняющих файлы (`fix-encoding`, `reflow`, `unpack-fb2zip`, `convert`,
`dedup`, `dedup-folders`, `unzip-books`, `author-variants`, `reconvert-fb2`, `fix-misplaced`, `merge-folder`, `strip-suffix`,
`name-variants`, `windows-names`, `enrich-epub`), требует `confirm` — id **завершённого успешного** dry-run того же режима с **теми же параметрами**.
Иначе 409. `scan` и `migrate` боевые без `confirm`: меняют только базу.

**Правила запросов.** GET — без изменений. POST принимается в двух случаях: с `Content-Type: application/json`
(кросс-сайтовая страница без CORS такой запрос не отправит) или с той же страницы (`Origin`/`Referer`
совпадает с `Host`). Иначе 403. Тело — не больше 100 КБ. Basic-авторизация — та же, что у интерфейса.
Кириллица в сыром URL понимается (например, `curl` без процент-кодирования), но надёжнее кодировать
параметры (`curl -G --data-urlencode`).

Примеры (`BASE=http://127.0.0.1:8090`; при включённой авторизации добавьте `-u user:password`):

```bash
# Поиск
curl -s -G "$BASE/api/books" --data-urlencode "q=тёмный"

# Отметка: прочитано, оценка 5, избранное
curl -s -X POST "$BASE/api/books/42/mark" -H 'Content-Type: application/json' \
     -d '{"status":"done","rating":5,"favorite":true}'

# Полка и назначение книге
curl -s -X POST "$BASE/api/shelves" -H 'Content-Type: application/json' -d '{"name":"Любимые"}'
curl -s -X POST "$BASE/api/books/42/shelves" -H 'Content-Type: application/json' -d '{"shelf_ids":[3]}'

# 1. Dry-run задания (по умолчанию dry_run=true): вернёт id в поле id
curl -s -X POST "$BASE/api/jobs" -H 'Content-Type: application/json' \
     -d '{"command":"dedup","workers":4}'

# 2. Состояние и план (output) — повторять, пока state не станет done или failed
curl -s "$BASE/api/jobs/<id>"

# 3. Боевой запуск с confirm = id успешного dry-run и теми же параметрами
curl -s -X POST "$BASE/api/jobs" -H 'Content-Type: application/json' \
     -d '{"command":"dedup","dry_run":false,"confirm":"<id>","workers":4}'
```

**Безопасность API.** Через API меняются отметки, полки и запускаются служебные режимы, поэтому по умолчанию
сервер слушает только `127.0.0.1`. При доступе из сети обязательны `host` и `auth` с паролем. Защита от
CSRF — два правила выше (JSON или тот же Origin). Боевой запуск без успешного dry-run с теми же параметрами
невозможен. Юнит `books-library.service` разрешает запись в каталог книг (`-/mnt/copy/Books`), в карантин
(`-/mnt/copy/Books-removed`) и в `books_library/` (отчёты — в `books_library/reports/`), потому что боевые задания API
пишут туда; `MemoryMax` — 8 ГБ.

Чтобы запретить запись в книги через сервис (тогда боевые служебные режимы через API завершатся ошибкой, а `serve`
и dry-run работают как прежде), переопределите юнит:

```bash
systemctl --user edit books-library.service
```

В открывшемся файле (подставьте свой путь вместо `/home/esimych/esimych-docs/mytasks`):

```ini
[Service]
ReadWritePaths=
ReadWritePaths=/home/esimych/esimych-docs/mytasks/books_library /home/esimych/esimych-docs/mytasks/logs
```

Затем `systemctl --user restart books-library.service`. Пустая строка `ReadWritePaths=` сбрасывает прежний
список, следующая строка задаёт новый. Чтобы вернуть прежнее поведение, удалите override
(`systemctl --user revert books-library.service`).
