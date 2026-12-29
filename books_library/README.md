# books_library: домашняя библиотека книг

Веб-библиотека для каталога книг `/mnt/copy/Books`: каталог индексируется в SQLite (FTS5), интерфейс
открывается в браузере. Служебные режимы меняют файлы книг: исправляют кодировку (fb2, txt), конвертируют
fb2 в EPUB через Calibre и DOC/DOCX/RTF/ODT/MHT в EPUB или FB2, находят дубликаты, упаковывают книги в zip.
Движок на стандартной библиотеке Python 3, без зависимостей, venv и обёртки; внешние программы
(Calibre, poppler, djvulibre, pandoc) вызываются по необходимости. Общие правила mytasks — [AI.md](../ai-md/AI.md),
правила проекта — [mytasks.md](../ai-md/mytasks.md), справка по теме — [topics/books.md](../ai-md/topics/books.md).

## Содержание

| Тема | Файл |
|---|---|
| Все режимы, ключи, коды возврата, примеры, карантин, имена файлов | [docs/modes.md](docs/modes.md) |
| `fix-encoding`, `reflow`, `convert`, `reconvert-fb2`, `enrich-epub`, `unzip-books` | [docs/modes-convert.md](docs/modes-convert.md) |
| `dedup`, `dedup-folders`, `purge-quarantine` | [docs/modes-dedup.md](docs/modes-dedup.md) |
| `unpack-collections`, `sort-underscore`, `merge-authors`, `author-variants`, `misplaced`, `check-folders`, `fix-misplaced`, `export-decisions` | [docs/modes-authors.md](docs/modes-authors.md) |
| `merge-folder`, `strip-suffix`, `name-variants`, `windows-names`, `move-books` | [docs/modes-names.md](docs/modes-names.md) |
| Ночной конвейер, мониторинг каталога, юниты systemd | [docs/nightly.md](docs/nightly.md) |
| Пересборка библиотеки после восстановления из бэкапа | [docs/rebuild.md](docs/rebuild.md) |
| Веб-интерфейс, просмотр форматов, OPDS | [docs/web.md](docs/web.md) |
| JSON API | [docs/api.md](docs/api.md) |
| Настройки, схема базы, отчёты и журналы | [docs/data.md](docs/data.md) |
| Метаданные: спецификация схемы v6 | [docs/SPEC-meta-v6.md](docs/SPEC-meta-v6.md) |

## Состав

| Файл | Назначение |
|---|---|
| `books_library.py` | движок: сканирование, база, веб-сервер, OPDS, служебные режимы, карантин, журналы |
| `books_library.json.example` | пример настроек (рабочий `books_library.json` не попадает в Git) |
| `tests/test_books_library.py` | тесты pytest на синтетических данных во временных каталогах |
| `../systemd/user/books-library.service` | постоянный веб-сервер |
| `../systemd/user/books-library-rework.service`, `books-library-rework.timer` | юнит переделки библиотеки: ночная обработка и индексация |
| `reports/` | журналы и отчёты служебных режимов (в Git не попадают) |

Запуск — прямой вызов движка (файл исполняемый, интерпретатор — `python3`):

```bash
python3 books_library/books_library.py <режим> [ключи]
```

## Первый запуск

1. `python3 books_library/books_library.py scan -n` — проверить план (количество книг и ошибки обхода).
2. `python3 books_library/books_library.py scan` — создать базу и проиндексировать каталог.
3. `systemctl --user enable --now books-library.service` — запустить веб-интерфейс.
4. `systemctl --user enable --now books-library-rework.timer` — включить ночную обработку.
5. Открыть http://127.0.0.1:8090/ .

## Безопасность

- **Файлы книг меняют только служебные режимы** (ночной конвейер, ручной запуск после `-n` и задания API с `confirm`).
  Веб-интерфейс и `scan` файлы книг не меняют, кроме правки метаданных epub и fb2 (см. [«Редактирование метаданных»](docs/web.md#редактирование-метаданных);
прежняя версия — в карантине `edited/`). Удаляемое и заменяемое уходит в карантин, а не удаляется; `convert --delete-source` переносит исходник в карантин с отчётом. `unzip-books` архив не удаляет, а переносит в карантин `unzipped/`.
  Пути из запросов не принимаются: книга выбирается по `id` из базы, путь проверяется внутри `books_dir`.
- **Content-Security-Policy** для HTML-страниц: `default-src 'self'`, скрипты и картинки только со своего
  адреса, `frame-ancestors 'none'`, `form-action 'self'`, `base-uri 'none'`; `X-Content-Type-Options: nosniff`,
  `Cache-Control: no-store`.
- **Очистка содержимого книг.** При чтении в браузере из fb2/epub/txt удаляются скрипты, стили, `iframe`,
  `object` и все атрибуты, кроме картинок; картинки отдаются через сервер, только растровые типы (SVG нет).
- **Проверка Origin/Referer для POST.** Отметки, полки, сканирование и позиция чтения принимаются только с
  той же страницы (совпадение с `Host`), иначе 403. Размер тела POST — не более 100 КБ.
- **Сеть.** По умолчанию сервер слушает только `127.0.0.1`. Для доступа из сети задайте `host` и
  `auth.user` с паролем. Пароль — в переменной окружения (`auth.password_env`) или в файле с правами 600.
- **Конвертация и распаковка.** Внешние программы без оболочки, pandoc с `--sandbox`, тайм-аут, проверка
  результата, журналы и отчёты, карантин вместо удаления; zip-бомбы отсекаются пределами чтения записи.
- **Данные.** Книги и база не попадают в Git (`.gitignore` подпроекта): `books_library.json`,
  `books_library.db*`, lock-файл, `reports/`, `cache/`.

## Ограничения

- Правка метаданных pdf, djvu, txt и других форматов без записи в файл — только в базе (`meta_overrides`), см. [«Редактирование метаданных»](docs/web.md#редактирование-метаданных). Отметки пользователя хранятся отдельно в базе.
- Просмотр mobi, azw, djvu, chm и др. в браузере — через серверные инструменты (раздел [«Просмотр форматов»](docs/web.md#просмотр-форматов)), без
  поиска по тексту книги. `convert` переводит DOC/DOCX/RTF/ODT и MHT/MHTML в EPUB на диске; CHM он не переводит.
- Обход каталога читает заголовки fb2 (первые 512 КБ) и содержимое zip/epub. Книги больше
  `reader_max_mb` в браузере не открываются.
- Если каталог книг временно недоступен, `scan` завершается ошибкой без изменения базы; интерфейс
  показывает уже проиндексированное.
- `dedup` видит только текст, который можно извлечь (pdf — `pdftotext`, djvu — `djvutxt`, прочее — `ebook-convert`);
  решение по группам `similar` принимается вручную во вкладке «Дубликаты» или через API.
- Тесты и статический анализ выполняются только в CI (`.github/workflows/books-library.yml`): Ruff по
  `books_library/`, проверка `books_library.json.example`, pytest `books_library/tests`.
