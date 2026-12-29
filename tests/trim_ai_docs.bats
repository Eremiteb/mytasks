#!/usr/bin/env bats

# Тесты для agent-skills/trim-ai-docs (measure.py, split_md.py): журналы и md-файлы — временные.

setup() {
  REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
  MEASURE="$REPO_ROOT/agent-skills/trim-ai-docs/measure.py"
  SPLIT="$REPO_ROOT/agent-skills/trim-ai-docs/split_md.py"
  mkdir -p "$BATS_TEST_TMPDIR/projects/p" "$BATS_TEST_TMPDIR/docs/demo"
}

@test "--compare без потерь возвращает 0" {
  printf 'Запускать `run.sh --dry-run`, ждать 15 секунд.\n' > "$BATS_TEST_TMPDIR/old.md"
  printf '`run.sh --dry-run`, пауза 15 с.\n' > "$BATS_TEST_TMPDIR/new.md"
  run python3 -I "$MEASURE" --compare "$BATS_TEST_TMPDIR/old.md" "$BATS_TEST_TMPDIR/new.md"
  [ "$status" -eq 0 ]
  [[ "$output" == *"на месте"* ]]
}

@test "--compare находит пропавшую команду и число внутри другого числа" {
  printf 'Команда `git push`, не чаще 5 раз, окно 15.\n' > "$BATS_TEST_TMPDIR/old.md"
  printf 'Окно 15.\n' > "$BATS_TEST_TMPDIR/new.md"
  run python3 -I "$MEASURE" --compare "$BATS_TEST_TMPDIR/old.md" "$BATS_TEST_TMPDIR/new.md"
  [ "$status" -eq 1 ]
  [[ "$output" == *"Пропало (2)"* ]]
  [[ "$output" == *"git push"* ]]
  [[ "$output" == *"Слов-ограничений: 1 → 0"* ]]
}

@test "отчёт считает загрузки навыка по журналам и не меняет файлы" {
  printf 'текст\n' > "$BATS_TEST_TMPDIR/docs/demo/SKILL.md"
  printf '%s\n' '{"message":{"content":[{"type":"tool_use","name":"Skill","input":{"skill":"demo"}}]}}' \
    '{"message":{"content":[{"type":"tool_use","name":"Skill","input":{"skill":"demo"}}]}}' \
    'оборванная строка "tool_use"' > "$BATS_TEST_TMPDIR/projects/p/s.jsonl"
  before="$(sha256sum "$BATS_TEST_TMPDIR/docs/demo/SKILL.md")"
  run python3 -I "$MEASURE" --projects "$BATS_TEST_TMPDIR/projects" "$BATS_TEST_TMPDIR/docs"
  [ "$status" -eq 0 ]
  [[ "$output" =~ 6[[:space:]]+2[[:space:]]+.*demo/SKILL.md ]]
  [ "$before" = "$(sha256sum "$BATS_TEST_TMPDIR/docs/demo/SKILL.md")" ]
}

@test "несуществующий путь — код 2 и понятная ошибка" {
  run python3 -I "$MEASURE" "$BATS_TEST_TMPDIR/absent.md"
  [ "$status" -eq 2 ]
  [[ "$output" == *"нет файла или каталога"* ]]
}

write_split_fixture() {
  printf '%s\n' '# Проект' '' 'Введение, см. [API](#api).' '' '## Запуск' '' 'Команда.' '' '## API' '' \
    'Описание, [конфиг](conf/a.conf), [запуск](#запуск).' '' '```sh' '# не заголовок' '```' '' '### Ошибки' '' 'Код 409.' \
    > "$BATS_TEST_TMPDIR/README.md"
  printf '%s' '{"source":"README.md","before":"## Запуск","files":{"docs/api.md":{"title":"JSON API","sections":["API"]}}}' \
    > "$BATS_TEST_TMPDIR/plan.json"
}

@test "split_md --dry-run ничего не записывает" {
  write_split_fixture
  before="$(sha256sum "$BATS_TEST_TMPDIR/README.md")"
  run python3 -I "$SPLIT" "$BATS_TEST_TMPDIR/plan.json" --dry-run
  [ "$status" -eq 0 ]
  [[ "$output" == *"[dry-run] будет:"* ]]
  [ "$before" = "$(sha256sum "$BATS_TEST_TMPDIR/README.md")" ]
  [ ! -e "$BATS_TEST_TMPDIR/docs/api.md" ]
}

@test "split_md переносит раздел с подразделами и пересчитывает ссылки" {
  write_split_fixture
  run python3 -I "$SPLIT" "$BATS_TEST_TMPDIR/plan.json"
  [ "$status" -eq 0 ]
  grep -Fq '[API](docs/api.md#api)' "$BATS_TEST_TMPDIR/README.md"
  grep -Fq '| JSON API | [docs/api.md](docs/api.md) |' "$BATS_TEST_TMPDIR/README.md"
  run grep -c 'Код 409' "$BATS_TEST_TMPDIR/README.md"
  [ "$output" = "0" ]
  grep -Fq '[конфиг](../conf/a.conf)' "$BATS_TEST_TMPDIR/docs/api.md"
  grep -Fq '[запуск](../README.md#запуск)' "$BATS_TEST_TMPDIR/docs/api.md"
  grep -Fxq '### Ошибки' "$BATS_TEST_TMPDIR/docs/api.md"
  grep -Fxq '# не заголовок' "$BATS_TEST_TMPDIR/docs/api.md"
}

@test "split_md: неизвестный раздел или существующий файл — код 2, исходник не меняется" {
  write_split_fixture
  before="$(sha256sum "$BATS_TEST_TMPDIR/README.md")"
  sed -i 's/\["API"\]/["Нет такого"]/' "$BATS_TEST_TMPDIR/plan.json"
  run python3 -I "$SPLIT" "$BATS_TEST_TMPDIR/plan.json"
  [ "$status" -eq 2 ]
  write_split_fixture
  mkdir -p "$BATS_TEST_TMPDIR/docs"
  printf 'чужой файл\n' > "$BATS_TEST_TMPDIR/docs/api.md"
  run python3 -I "$SPLIT" "$BATS_TEST_TMPDIR/plan.json"
  [ "$status" -eq 2 ]
  [ "$before" = "$(sha256sum "$BATS_TEST_TMPDIR/README.md")" ]
  grep -Fxq 'чужой файл' "$BATS_TEST_TMPDIR/docs/api.md"
}

@test "split_md: подраздел, названный отдельно, уходит в свой файл без повторов" {
  write_split_fixture
  printf '%s' '{"source":"README.md","before":"## Запуск","files":{"docs/api.md":{"title":"JSON API","sections":["API"]},"docs/errors.md":{"title":"Коды","sections":["Ошибки"]}}}' \
    > "$BATS_TEST_TMPDIR/plan.json"
  run python3 -I "$SPLIT" "$BATS_TEST_TMPDIR/plan.json"
  [ "$status" -eq 0 ]
  grep -Fxq 'Код 409.' "$BATS_TEST_TMPDIR/docs/errors.md"
  grep -Fxq '## Ошибки' "$BATS_TEST_TMPDIR/docs/errors.md"
  run grep -c 'Код 409' "$BATS_TEST_TMPDIR/docs/api.md"
  [ "$output" = "0" ]
}
