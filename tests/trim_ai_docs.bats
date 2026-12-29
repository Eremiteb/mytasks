#!/usr/bin/env bats

# Тесты для agent-skills/trim-ai-docs/measure.py: журналы и md-файлы — временные.

setup() {
  REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
  MEASURE="$REPO_ROOT/agent-skills/trim-ai-docs/measure.py"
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
