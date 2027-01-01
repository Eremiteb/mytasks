#!/usr/bin/env bats

# Тесты для agent-skills/strata-models/share_blocks.py: файлы временные.

setup() {
  SHARE="$(cd "$BATS_TEST_DIRNAME/.." && pwd)/agent-skills/strata-models/share_blocks.py"
  A="$BATS_TEST_TMPDIR/a"
  B="$BATS_TEST_TMPDIR/b"
  # 4 блока по 64 КиБ, во втором файле отличается один байт третьего блока
  head -c 262144 /dev/urandom > "$A"
  cp --reflink=never "$A" "$B"
  printf '\x00\x01' | dd of="$B" bs=1 seek=140000 conv=notrunc status=none
  SUMS="$(sha256sum "$A" "$B")"
}

@test "--dry-run считает совпадающие блоки и не меняет файлы" {
  cp "$A" "$BATS_TEST_TMPDIR/same"
  run python3 -I "$SHARE" --dry-run "$A" "$BATS_TEST_TMPDIR/same"
  [ "$status" -eq 0 ]
  [[ "$output" == *"[dry-run] можно сделать общими"* ]]
  run python3 -I "$SHARE" --dry-run "$A" "$B"
  [ "$status" -eq 0 ]
  [ "$SUMS" = "$(sha256sum "$A" "$B")" ]
}

@test "compare не засчитывает отличающийся блок" {
  run python3 -I -c '
import importlib.util, os, sys
spec = importlib.util.spec_from_file_location("s", sys.argv[1])
m = importlib.util.module_from_spec(spec)
spec.loader.exec_module(m)
fds = [os.open(p, os.O_RDONLY) for p in sys.argv[2:4]]
print(m.compare(*fds, 0, 262144))
' "$SHARE" "$A" "$B"
  [ "$status" -eq 0 ]
  [ "$output" = "196608" ]
}

@test "запись не меняет содержимое, а без поддержки reflink даёт понятную ошибку" {
  run python3 -I "$SHARE" "$A" "$B"
  [ "$status" -eq 0 ] || [[ "$output" == *"ошибка:"*"reflink"* ]]
  [ "$SUMS" = "$(sha256sum "$A" "$B")" ]
}

@test "один и тот же файл и отсутствующий файл — отказ" {
  run python3 -I "$SHARE" "$A" "$A"
  [ "$status" -eq 1 ]
  [[ "$output" == *"один и тот же файл"* ]]
  run python3 -I "$SHARE" "$A" "$BATS_TEST_TMPDIR/нет"
  [ "$status" -eq 1 ]
  [[ "$output" == *"ошибка:"* ]]
}
