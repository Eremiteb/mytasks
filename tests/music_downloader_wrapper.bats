#!/usr/bin/env bats

setup() {
  REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
  TMP_DIR="$(mktemp -d)"

  cp "$REPO_ROOT/music_downloader.sh" "$TMP_DIR/music_downloader.sh"
  chmod +x "$TMP_DIR/music_downloader.sh"

  mkdir -p "$TMP_DIR/music_downloader"

  cat > "$TMP_DIR/split_by_dash.sh" <<'EOF'
#!/usr/bin/env sh
touch "$(dirname "$0")/split_called"
EOF
  chmod +x "$TMP_DIR/split_by_dash.sh"
}

teardown() {
  rm -rf "$TMP_DIR"
}

@test "runs split_by_dash.sh after successful python run" {
  cat > "$TMP_DIR/music_downloader/music_downloader.py" <<'EOF'
import sys
sys.exit(0)
EOF

  run bash "$TMP_DIR/music_downloader.sh"

  [ "$status" -eq 0 ]
  [ -f "$TMP_DIR/split_called" ]
}

@test "returns python exit code and skips split script on failure" {
  cat > "$TMP_DIR/music_downloader/music_downloader.py" <<'EOF'
import sys
sys.exit(7)
EOF

  rm -f "$TMP_DIR/split_called"
  run bash "$TMP_DIR/music_downloader.sh"

  [ "$status" -eq 7 ]
  [ ! -e "$TMP_DIR/split_called" ]
}

@test "exit code 3 (folder full) is handled: sorter runs, warning is logged, status is 0" {
  cat > "$TMP_DIR/music_downloader/music_downloader.py" <<'EOF'
import sys
sys.exit(3)
EOF

  rm -f "$TMP_DIR/split_called"
  run env MYTASKS_LOG_DIR="$TMP_DIR/test_logs" bash "$TMP_DIR/music_downloader.sh"

  [ "$status" -eq 0 ]
  [ -e "$TMP_DIR/split_called" ]
  grep -q '"event":"folder_full","level":"warn"' "$TMP_DIR"/test_logs/music_downloader-*.jsonl
}

@test "exit code 2 (config error) is returned and skips split script" {
  cat > "$TMP_DIR/music_downloader/music_downloader.py" <<'EOF'
import sys
sys.exit(2)
EOF

  rm -f "$TMP_DIR/split_called"
  run bash "$TMP_DIR/music_downloader.sh"

  [ "$status" -eq 2 ]
  [ ! -e "$TMP_DIR/split_called" ]
}

@test "dry-run does not start downloader and runs sorter with --dry-run" {
  cat > "$TMP_DIR/music_downloader/music_downloader.py" <<'EOF2'
import pathlib
pathlib.Path(__file__).with_name("downloader_called").touch()
EOF2
  cat > "$TMP_DIR/split_by_dash.sh" <<'EOF2'
#!/usr/bin/env sh
echo "$*" > "$(dirname "$0")/split_args"
EOF2

  run bash "$TMP_DIR/music_downloader.sh" --dry-run

  [ "$status" -eq 0 ]
  [ ! -e "$TMP_DIR/music_downloader/downloader_called" ]
  [ "$(cat "$TMP_DIR/split_args")" = "--dry-run" ]
  [[ "$output" == *"[dry-run] будет: запуск загрузчика"* ]]
}

@test "CRON_LOG and PYTHON_BIN from the config are applied" {
  mkdir -p "$TMP_DIR/conf" "$TMP_DIR/bin"
  cat > "$TMP_DIR/bin/mypython" <<'EOF2'
#!/usr/bin/env bash
echo "mypython called"
EOF2
  chmod +x "$TMP_DIR/bin/mypython"
  touch "$TMP_DIR/music_downloader/music_downloader.py"
  printf 'PYTHON_BIN=%s\nCRON_LOG=%s\n' "$TMP_DIR/bin/mypython" "$TMP_DIR/my_cron.log" > "$TMP_DIR/conf/music_downloader.conf"

  run env MYTASKS_LOG_DIR="$TMP_DIR/logs" bash "$TMP_DIR/music_downloader.sh"

  [ "$status" -eq 0 ]
  grep -q "mypython called" "$TMP_DIR/my_cron.log"
}

@test "json_escape escapes backslash, quote, newline, CR, tab and control chars" {
  eval "$(sed -n '/^json_escape() {/,/^}/p' "$REPO_ROOT/music_downloader.sh")"

  run json_escape $'a\\b"c\nd\re\tf\001g Привет'
  [ "$status" -eq 0 ]
  [ "$output" = 'a\\b\"c\nd\re\tf\u0001g Привет' ]

  run json_escape 'plain text'
  [ "$output" = 'plain text' ]
}

write_dedup_conf() {
  mkdir -p "$TMP_DIR/conf"
  printf 'MUSIC_DEDUP_ROOT="%s"\nMUSIC_DEDUP_QUARANTINE="%s"\n' "$1" "$2" > "$TMP_DIR/conf/music_downloader.conf"
}

write_downloader_stub() {
  cat > "$TMP_DIR/music_downloader/music_downloader.py" <<EOF
import sys
sys.exit($1)
EOF
}

# Заглушка music_dedup.py: пишет свои аргументы (по одному на строку) и завершается с кодом $1
write_dedup_stub() {
  cat > "$TMP_DIR/music_downloader/music_dedup.py" <<EOF
import pathlib
import sys
pathlib.Path(__file__).with_name("dedup_args").write_text("\n".join(sys.argv[1:]) + "\n")
sys.exit($1)
EOF
}

@test "dedup runs after successful downloader with --root and --quarantine (paths with spaces)" {
  write_dedup_conf "$TMP_DIR/My Music" "$TMP_DIR/Music removed"
  write_downloader_stub 0
  write_dedup_stub 0

  run bash "$TMP_DIR/music_downloader.sh"

  [ "$status" -eq 0 ]
  [ -f "$TMP_DIR/music_downloader/dedup_args" ]
  grep -Fxq -- "--root" "$TMP_DIR/music_downloader/dedup_args"
  grep -Fxq -- "$TMP_DIR/My Music" "$TMP_DIR/music_downloader/dedup_args"
  grep -Fxq -- "--quarantine" "$TMP_DIR/music_downloader/dedup_args"
  grep -Fxq -- "$TMP_DIR/Music removed" "$TMP_DIR/music_downloader/dedup_args"
}

@test "dedup also runs after downloader exit code 3 (folder full)" {
  write_dedup_conf "$TMP_DIR/My Music" "$TMP_DIR/Music removed"
  write_downloader_stub 3
  write_dedup_stub 0

  run bash "$TMP_DIR/music_downloader.sh"

  [ "$status" -eq 0 ]
  [ -f "$TMP_DIR/music_downloader/dedup_args" ]
}

@test "dedup does not run after downloader failure (exit code 1)" {
  write_dedup_conf "$TMP_DIR/My Music" "$TMP_DIR/Music removed"
  write_downloader_stub 1
  write_dedup_stub 0

  run bash "$TMP_DIR/music_downloader.sh"

  [ "$status" -eq 1 ]
  [ ! -e "$TMP_DIR/music_downloader/dedup_args" ]
}

@test "dry-run passes --dry-run to dedup" {
  write_dedup_conf "$TMP_DIR/My Music" "$TMP_DIR/Music removed"
  write_downloader_stub 0
  write_dedup_stub 0

  run bash "$TMP_DIR/music_downloader.sh" --dry-run

  [ "$status" -eq 0 ]
  grep -Fxq -- "--dry-run" "$TMP_DIR/music_downloader/dedup_args"
  [[ "$output" == *"[dry-run] будет: поиск дубликатов"* ]]
}

@test "empty dedup variables disable dedup" {
  write_dedup_conf "" ""
  write_downloader_stub 0
  write_dedup_stub 0

  run bash "$TMP_DIR/music_downloader.sh"

  [ "$status" -eq 0 ]
  [ ! -e "$TMP_DIR/music_downloader/dedup_args" ]
  grep -q '"event":"dedup_disabled"' "$TMP_DIR"/logs/*.jsonl
}

@test "dedup failure (exit 1 of stub) does not change wrapper exit code" {
  write_dedup_conf "$TMP_DIR/My Music" "$TMP_DIR/Music removed"
  write_downloader_stub 0
  write_dedup_stub 1

  run bash "$TMP_DIR/music_downloader.sh"

  [ "$status" -eq 0 ]
  [ -e "$TMP_DIR/music_downloader/dedup_args" ]
  grep -q '"event":"dedup_failed"' "$TMP_DIR"/logs/*.jsonl
}
