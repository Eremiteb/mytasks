#!/usr/bin/env bats

# Тесты stratactl.sh: systemctl, journalctl, curl, nvidia-smi, git, cmake, ldd и ss
# подменяются заглушками в временном PATH; конфиг движка, каталоги исходников и
# журнал вызовов — во временном каталоге. Сети и GPU нет. Свободная RAM — из
# MEMINFO_FILE (во временном каталоге: 8 ГиБ, если не сказано иначе).

setup() {
  export MYTASKS_LOG_DIR="$BATS_TEST_TMPDIR/logs"
  REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
  TMP_DIR="$(mktemp -d)"
  WORK_DIR="$TMP_DIR/work"
  STUB_DIR="$TMP_DIR/stubs"
  SRC="$TMP_DIR/strata-src"
  CFG="$TMP_DIR/cfg/strata-qwen4.json"
  CALLS="$TMP_DIR/calls.log"
  UNIT_STATE="$TMP_DIR/unit_state"
  HEAD_FILE="$TMP_DIR/head"
  FETCHED="$TMP_DIR/fetched"
  real_git="$(command -v git)"

  mkdir -p "$WORK_DIR/conf" "$WORK_DIR/stratactl" "$STUB_DIR" "$TMP_DIR/cfg" "$TMP_DIR/model" \
    "$SRC/build-q4lite" "$SRC/build-vision/bin" "$SRC/engine" "$SRC/terminal/tools/vision" "$SRC/.venv/bin"
  cp "$REPO_ROOT/stratactl/stratactl.sh" "$REPO_ROOT/stratactl/strata_bench.py" "$WORK_DIR/stratactl/"
  cp -r "$REPO_ROOT/stratactl/jq" "$WORK_DIR/stratactl/"
  chmod +x "$WORK_DIR/stratactl/stratactl.sh"
  : > "$CALLS"
  echo active > "$UNIT_STATE"

  # SHA из повторяющихся цифр: 40 знаков, допустимые для проверок ^[0-9a-f]{40}$
  sha() { printf "$1%.0s" {1..40}; }
  SHA_CUR="$(sha 1)"
  SHA_NEW="$(sha 2)"
  SHA_V12="$(sha a)"
  SHA_V19="$(sha 3)"
  SHA_V110_OBJ="$(sha 4)"
  SHA_V110="$(sha 5)"
  SHA_B1000="$(sha 6)"
  printf '%s\n' "$SHA_CUR" > "$HEAD_FILE"

  # Свободная RAM для doctor: 8 ГиБ (MemAvailable в КиБ)
  export MEMINFO_FILE="$TMP_DIR/meminfo"
  printf 'MemTotal: 16777216 kB\nMemAvailable: 8388608 kB\n' > "$MEMINFO_FILE"

  # Исходники: старые бинарники, .venv, каталоги engine и vision (проверка git-репозитория)
  git -C "$SRC" init -q
  printf '#!/usr/bin/env bash\necho "strata 1.0 (old)"\n' > "$SRC/build-q4lite/strata"
  printf '#!/usr/bin/env bash\necho "vision 1.0"\n' > "$SRC/build-vision/bin/strata-vision"
  chmod +x "$SRC/build-q4lite/strata" "$SRC/build-vision/bin/strata-vision"
  touch "$SRC/.venv/bin/python"
  chmod +x "$SRC/.venv/bin/python"

  # Файлы модели из конфига (содержимое не важно: проверяется только наличие)
  for f in tokenizer.json pack.bin native.bin dense.gguf ple.gguf expert.json mtp.bin mmproj.gguf vision.gguf; do
    : > "$TMP_DIR/model/$f"
  done

  cat > "$CFG" <<EOF
{
  "model_name": "qwen4",
  "exe": "$SRC/build-q4lite/strata",
  "tokenizer": "$TMP_DIR/model/tokenizer.json",
  "log": "$TMP_DIR/logs/engine.log",
  "args": ["--host", "127.0.0.1", "--port", "8083", "--pack", "$TMP_DIR/model/pack.bin", "--native", "$TMP_DIR/model/native.bin", "--native-dense-gguf", "$TMP_DIR/model/dense.gguf", "--ple-gguf", "$TMP_DIR/model/ple.gguf", "--expert-profile", "$TMP_DIR/model/expert.json", "--mtp", "$TMP_DIR/model/mtp.bin", "--kv-grow", "512", "--vision"],
  "vision": {"exe": "$SRC/build-vision/bin/strata-vision", "mmproj": "$TMP_DIR/model/mmproj.gguf", "model": "$TMP_DIR/model/vision.gguf"}
}
EOF

  cat > "$WORK_DIR/conf/stratactl.conf" <<EOF
STRATA_URL="http://127.0.0.1:18083"
STRATA_UNIT="strata.service"
STRATA_SRC="$SRC"
STRATA_CONFIG="$CFG"
STRATA_MODELS_DIR="$TMP_DIR/models"
HEALTH_TIMEOUT_SECS="2"
BENCH_TIMEOUT_SECS="5"
EOF

  # Заглушка curl: API на /v1/models; при $TMP_DIR/api_down — не отвечает
  cat > "$STUB_DIR/curl" <<EOF
#!/usr/bin/env bash
echo "curl \$*" >> "$CALLS"
url=""
for a in "\$@"; do
  case "\$a" in http*) url="\$a" ;; *) ;; esac
done
case "\$url" in
  */v1/models)
    [ -e "$TMP_DIR/api_down" ] && exit 7
    printf '%s\n' '{"object":"list","data":[{"id":"qwen4","object":"model"},{"id":"other","object":"model"}]}' ;;
  */health)
    [ -e "$TMP_DIR/api_down" ] && exit 7
    if [ -e "$TMP_DIR/health_json" ]; then cat "$TMP_DIR/health_json"; else printf '%s\n' '{"status":"ok","loaded":true}'; fi ;;
  */load|*/unload*)
    # Ответ POST: тело из model_reply, код HTTP из model_code (при model_curl_fails — сбой curl)
    [ -e "$TMP_DIR/model_curl_fails" ] && exit 28
    printf '%s\n%s\n' "\$(cat "$TMP_DIR/model_reply")" "\$(cat "$TMP_DIR/model_code")" ;;
  *) exit 22 ;;
esac
EOF

  # Заглушка systemctl --user: состояние юнита в файле; start при $TMP_DIR/start_fails — failed
  cat > "$STUB_DIR/systemctl" <<EOF
#!/usr/bin/env bash
echo "systemctl \$*" >> "$CALLS"
args=()
for a in "\$@"; do
  [ "\$a" = "--user" ] || args+=("\$a")
done
case "\${args[0]:-}" in
  is-active)
    st="\$(cat "$UNIT_STATE")"
    echo "\$st"
    [ "\$st" = active ] ;;
  is-enabled) echo enabled ;;
  show)
    case "\$*" in *LoadState*) echo loaded ;; *) ;; esac ;;
  start|restart)
    if [ -e "$TMP_DIR/start_fails" ]; then echo failed; else echo active; fi > "$UNIT_STATE" ;;
  stop) echo inactive > "$UNIT_STATE" ;;
  *) ;;
esac
EOF

  cat > "$STUB_DIR/journalctl" <<EOF
#!/usr/bin/env bash
echo "journalctl \$*" >> "$CALLS"
echo "journal-line-strata"
EOF

  cat > "$STUB_DIR/nvidia-smi" <<'EOF'
#!/usr/bin/env bash
case "$*" in
  *query-gpu*) echo "1300, 8192, 5" ;;
  *) ;;
esac
EOF

  cat > "$STUB_DIR/ldd" <<'EOF'
#!/usr/bin/env bash
printf '\tlinux-vdso.so.1\n'
EOF

  cat > "$STUB_DIR/ss" <<'EOF'
#!/usr/bin/env bash
echo 'LISTEN 0 128 127.0.0.1:18083 0.0.0.0:*'
EOF

  # Заглушка git: теги origin и HEAD — из файлов; fetch/checkout меняют HEAD_FILE;
  # остальные команды — настоящий git (status на пустом репозитории)
  cat > "$STUB_DIR/git" <<EOF
#!/usr/bin/env bash
echo "git \$*" >> "$CALLS"
case "\$*" in
  *ls-remote*--tags*)
    printf '%s\trefs/tags/v1.2.0\n' "$SHA_V12"
    printf '%s\trefs/tags/v1.9.0\n' "$SHA_V19"
    printf '%s\trefs/tags/v1.10.0\n' "$SHA_V110_OBJ"
    printf '%s\trefs/tags/v1.10.0^{}\n' "$SHA_V110"
    printf '%s\trefs/tags/b1000\n' "$SHA_B1000" ;;
  *"--short HEAD"*) cut -c1-7 "$HEAD_FILE" ;;
  *rev-parse*HEAD*) cat "$HEAD_FILE" ;;
  *" fetch "*) printf '%s\n' "\${@: -1}" > "$FETCHED" ;;
  *" checkout "*)
    if [[ "\$*" == *FETCH_HEAD* ]]; then
      cat "$FETCHED" > "$HEAD_FILE"
    else
      printf '%s\n' "\${@: -1}" > "$HEAD_FILE"
    fi ;;
  *) exec "$real_git" "\$@" ;;
esac
EOF

  # Заглушка cmake: configure создаёт каталог сборки; build — бинарник цели;
  # при $TMP_DIR/cmake_fails — ошибка
  cat > "$STUB_DIR/cmake" <<EOF
#!/usr/bin/env bash
echo "cmake \$*" >> "$CALLS"
[ -e "$TMP_DIR/cmake_fails" ] && exit 1
bin="" target="" build=0 prev=""
for a in "\$@"; do
  case "\$prev" in
    -B) bin="\$a" ;;
    --build) bin="\$a"; build=1 ;;
    --target) target="\$a" ;;
    *) ;;
  esac
  prev="\$a"
done
if [ "\$build" -eq 0 ]; then
  mkdir -p "\$bin"
  exit 0
fi
case "\$target" in
  strata)
    mkdir -p "\$bin"
    printf '#!/usr/bin/env bash\n[ -e "%s" ] && exit 1\necho "strata 2.0 (new)"\n' "$TMP_DIR/new_broken" > "\$bin/strata"
    chmod +x "\$bin/strata" ;;
  strata-vision)
    mkdir -p "\$bin/bin"
    printf '#!/usr/bin/env bash\necho "vision 2.0"\n' > "\$bin/bin/strata-vision"
    chmod +x "\$bin/bin/strata-vision" ;;
  ncx)
    printf '#!/usr/bin/env bash\necho "ncx 2.0"\n' > "\$bin/ncx"
    chmod +x "\$bin/ncx" ;;
  *) ;;
esac
EOF

  chmod +x "$STUB_DIR"/*
}

teardown() {
  rm -rf "$TMP_DIR"
}

# Запуск скрипта с заглушками в PATH
ctl() {
  env PATH="$STUB_DIR:$PATH" "$WORK_DIR/stratactl/stratactl.sh" "$@"
}

# Значение флага из .args конфига (первое вхождение)
arg_value() {
  jq -r --arg f "$1" '.args as $a | ([$a | keys[] | select($a[.] == $f)] | first) as $i
    | if $i == null then "<нет флага>" else ($a[$i + 1] // "<без значения>") end' "$CFG"
}

###############################################################################
# Справка и разбор команд
###############################################################################
@test "help и -h: печатают справку и завершаются с кодом 0" {
  run ctl help
  [ "$status" -eq 0 ]
  [[ "$output" == *"Использование:"* ]]
  run ctl -h
  [ "$status" -eq 0 ]
  [[ "$output" == *"Использование:"* ]]
}

@test "неизвестная команда: код 2" {
  run ctl nonsense
  [ "$status" -eq 2 ]
  [[ "$output" == *"неизвестная команда"* ]]
}

###############################################################################
# status
###############################################################################
@test "status: юнит активен, API отвечает, модель в списке, VRAM из nvidia-smi" {
  run ctl status
  [ "$status" -eq 0 ]
  [[ "$output" == *"Юнит strata.service: active"* ]]
  [[ "$output" == *"отвечает; модель «qwen4» в списке"* ]]
  [[ "$output" == *"GPU: 1300/8192 МиБ VRAM"* ]]
}

@test "status --json: валидный JSON с юнитом, API, моделью и версией движка" {
  run ctl status --json
  [ "$status" -eq 0 ]
  jq -e . <<<"$output" >/dev/null
  run jq -r '[.unit.active, .unit.enabled, (.api.up|tostring), .model.name, (.model.served|tostring), (.gpu.used_mib|tostring), .version] | join(" ")' <<<"$output"
  [ "$output" = "active enabled true qwen4 true 1300 strata 1.0 (old)" ]
}

@test "status --json: юнит остановлен и API не отвечает — up=false, движка нет" {
  echo inactive > "$UNIT_STATE"
  touch "$TMP_DIR/api_down"
  run ctl status --json
  [ "$status" -eq 0 ]
  jq -e . <<<"$output" >/dev/null
  run jq -r '[.unit.active, (.api.up|tostring), (.api.models|length|tostring), (.model.served|tostring), (.engine.pid|tostring)] | join(" ")' <<<"$output"
  [ "$output" = "inactive false 0 false null" ]
}

@test "status: модель выгружена (loaded=false) — строка «Модель: выгружена» вместо «процесс не найден», с выгрузкой по простою" {
  echo '{"status":"ok","loaded":false}' > "$TMP_DIR/health_json"
  jq '. + {lazy_load: true, idle_unload_s: 600}' "$CFG" > "$CFG.tmp" && mv "$CFG.tmp" "$CFG"
  run ctl status
  [ "$status" -eq 0 ]
  [[ "$output" == *"Модель: выгружена — загрузится при первом запросе (около минуты); выгрузка после 600 с простоя"* ]]
  [[ "$output" != *"процесс не найден"* ]]
}

@test "status --json: loaded=false и поля конфига lazy_load, idle_unload_s" {
  echo '{"status":"ok","loaded":false}' > "$TMP_DIR/health_json"
  jq '. + {lazy_load: true, idle_unload_s: 600}' "$CFG" > "$CFG.tmp" && mv "$CFG.tmp" "$CFG"
  run ctl status --json
  [ "$status" -eq 0 ]
  jq -e . <<<"$output" >/dev/null
  run jq -r '[(.api.loaded|tostring), (.api.up|tostring), (.model.lazy_load|tostring), (.model.idle_unload_s|tostring)] | join(" ")' <<<"$output"
  [ "$output" = "false true true 600" ]
}

@test "status --json: без /health (API не отвечает) — api.loaded=null" {
  touch "$TMP_DIR/api_down"
  run ctl status --json
  [ "$status" -eq 0 ]
  run jq -r '(.api.loaded | tostring)' <<<"$output"
  [ "$output" = "null" ]
}

@test "status: журнал запусков не пишется (окна статуса вызывают часто)" {
  run ctl status --json
  [ "$status" -eq 0 ]
  ! ls "$MYTASKS_LOG_DIR"/stratactl-*.jsonl >/dev/null 2>&1
}

@test "config show: пишет JSONL-журнал команды" {
  run ctl config show
  [ "$status" -eq 0 ]
  ls "$MYTASKS_LOG_DIR"/stratactl-*.jsonl >/dev/null
}

###############################################################################
# doctor
###############################################################################
@test "doctor: полный набор файлов, API, юнит, порт и RAM — код 0" {
  run ctl doctor
  [ "$status" -eq 0 ]
  [[ "$output" == *"✓ юнит активен"* ]]
  [[ "$output" == *"✓ API отвечает"* ]]
  [[ "$output" == *"✓ свободной RAM"* ]]
  [[ "$output" == *"Итог: всё в порядке"* ]]
  [[ "$output" != *"✗"* ]]
}

@test "doctor: свободной RAM меньше 2 ГиБ — ✗ и код 1" {
  printf 'MemAvailable: 1048576 kB\n' > "$MEMINFO_FILE"
  run ctl doctor
  [ "$status" -eq 1 ]
  [[ "$output" == *"✗ свободной RAM меньше 2 ГиБ"* ]]
}

@test "doctor: в конфиге нет .args — ✗ «в конфиге нет .args», код 1, без ошибок jq" {
  jq 'del(.args)' "$CFG" > "$TMP_DIR/cfg/noargs.json"
  mv "$TMP_DIR/cfg/noargs.json" "$CFG"
  run ctl doctor
  [ "$status" -eq 1 ]
  [[ "$output" == *"✗ в конфиге нет .args"* ]]
  [[ "$output" != *"jq: error"* ]]
}

@test "doctor: нет файла --ple-gguf — ✗ с путём и код 1" {
  rm -f "$TMP_DIR/model/ple.gguf"
  run ctl doctor
  [ "$status" -eq 1 ]
  [[ "$output" == *"✗ нет --ple-gguf: $TMP_DIR/model/ple.gguf"* ]]
  [[ "$output" == *"Итог: проблем"* ]]
}

@test "doctor: API не отвечает — ✗ и код 1" {
  touch "$TMP_DIR/api_down"
  run ctl doctor
  [ "$status" -eq 1 ]
  [[ "$output" == *"✗ API не отвечает"* ]]
}

###############################################################################
# config
###############################################################################
@test "config show: печатает конфиг как JSON" {
  run ctl config show
  [ "$status" -eq 0 ]
  run jq -r '.model_name' <<<"$output"
  [ "$output" = "qwen4" ]
}

@test "config без подкоманды и config edit без терминала: код 2" {
  run ctl config
  [ "$status" -eq 2 ]
  run ctl config edit
  [ "$status" -eq 2 ]
  [[ "$output" == *"требует терминал"* ]]
}

@test "config set-arg: существующий флаг — значение заменяется, резервная копия создаётся" {
  before="$(sha256sum "$CFG" | cut -d' ' -f1)"
  run ctl config set-arg --kv-grow 1024
  [ "$status" -eq 0 ]
  [ "$(arg_value --kv-grow)" = 1024 ]
  [[ "$output" == *"резервная копия:"* ]]
  [[ "$output" == *"изменения вступят после stratactl restart"* ]]
  bak=( "$CFG".bak-* )
  [ -f "${bak[0]}" ]
  [ "$(sha256sum "${bak[0]}" | cut -d' ' -f1)" = "$before" ]
}

@test "config set-arg: новый флаг с значением добавляется в конец .args" {
  run ctl config set-arg --threads 8
  [ "$status" -eq 0 ]
  [ "$(jq -c '.args[-2:]' "$CFG")" = '["--threads","8"]' ]
}

@test "config set-arg: флаг без значения — добавляется только флаг" {
  run ctl config set-arg --new-switch ""
  [ "$status" -eq 0 ]
  [ "$(jq -c '.args[-1]' "$CFG")" = '"--new-switch"' ]
}

@test "config set-arg: недопустимый флаг — код 2, конфиг не меняется" {
  before="$(sha256sum "$CFG" | cut -d' ' -f1)"
  run ctl config set-arg kv-grow 1
  [ "$status" -eq 2 ]
  run ctl config set-arg --KV 1
  [ "$status" -eq 2 ]
  run ctl config set-arg --kv-grow --evil
  [ "$status" -eq 2 ]
  [ "$(sha256sum "$CFG" | cut -d' ' -f1)" = "$before" ]
}

@test "config set-arg: значение с переводом строки — код 2, конфиг не меняется" {
  before="$(sha256sum "$CFG" | cut -d' ' -f1)"
  run ctl config set-arg --kv-grow $'1\n2'
  [ "$status" -eq 2 ]
  [[ "$output" == *"перевод строки"* ]]
  [ "$(sha256sum "$CFG" | cut -d' ' -f1)" = "$before" ]
}

@test "config set-arg: файл остаётся валидным JSON, временных файлов в каталоге нет" {
  run ctl config set-arg --kv-grow 2048
  [ "$status" -eq 0 ]
  jq -e . "$CFG" >/dev/null
  ! ls -A "$TMP_DIR/cfg" | grep -q '^\.stratactl-cfg\.'
}

@test "config unset-arg: флаг и его значение удаляются, остальные аргументы на месте" {
  run ctl config unset-arg --kv-grow
  [ "$status" -eq 0 ]
  [ "$(jq '[.args[] | select(. == "--kv-grow" or . == "512")] | length' "$CFG")" = 0 ]
  jq -e '.args | any(. == "--vision")' "$CFG" >/dev/null
  [ "$(arg_value --mtp)" = "$TMP_DIR/model/mtp.bin" ]
}

@test "-n config set-arg: конфиг не меняется (sha256), резервной копии нет" {
  before="$(sha256sum "$CFG" | cut -d' ' -f1)"
  run ctl -n config set-arg --kv-grow 4096
  [ "$status" -eq 0 ]
  [[ "$output" == *"[dry-run]"* ]]
  [[ "$output" == *"+"*"4096"* ]]
  [ "$(sha256sum "$CFG" | cut -d' ' -f1)" = "$before" ]
  ! ls "$CFG".bak-* >/dev/null 2>&1
}

@test "config set-arg: резервные копии ротируются — остаются CONFIG_BACKUP_KEEP (10) самых новых" {
  local i ts
  for i in $(seq 1 12); do
    printf -v ts '20200101-0000%02d' "$i"
    : > "$CFG.bak-$ts"
  done
  run ctl config set-arg --kv-grow 3072
  [ "$status" -eq 0 ]
  bak=( "$CFG".bak-* )
  [ "${#bak[@]}" -eq 10 ]
  [ ! -e "$CFG.bak-20200101-000003" ]
  [ -e "$CFG.bak-20200101-000004" ]
}

###############################################################################
# vision
###############################################################################
@test "vision off: секция переносится в .vision_disabled, --vision убирается" {
  run ctl vision off
  [ "$status" -eq 0 ]
  [ "$(jq -r 'has("vision")' "$CFG")" = false ]
  [ "$(jq -r 'has("vision_disabled")' "$CFG")" = true ]
  ! jq -e '.args | any(. == "--vision")' "$CFG" >/dev/null
}

@test "vision off → on: конфиг возвращается к исходному (с точностью до jq -S)" {
  orig="$(jq -S . "$CFG")"
  run ctl vision off
  [ "$status" -eq 0 ]
  run ctl vision on
  [ "$status" -eq 0 ]
  [ "$(jq -S . "$CFG")" = "$orig" ]
}

@test "vision off → on: позиция --vision в .args сохраняется (jq -S совпадает)" {
  jq '.args = ["--kv-grow", "1", "--vision", "--mtp", "m"]' "$CFG" > "$TMP_DIR/cfg/v.json"
  mv "$TMP_DIR/cfg/v.json" "$CFG"
  orig="$(jq -S . "$CFG")"
  run ctl vision off
  [ "$status" -eq 0 ]
  [ "$(jq -c '.args' "$CFG")" = '["--kv-grow","1","--mtp","m"]' ]
  [ "$(jq -r '.vision_disabled_args_index' "$CFG")" = 2 ]
  run ctl vision on
  [ "$status" -eq 0 ]
  [ "$(jq -S . "$CFG")" = "$orig" ]
}

@test "vision on: --vision уже есть в .args — не дублируется, индекс удаляется" {
  run ctl vision off
  run ctl config set-arg --vision ""
  [ "$status" -eq 0 ]
  run ctl vision on
  [ "$status" -eq 0 ]
  [ "$(jq '[.args[] | select(. == "--vision")] | length' "$CFG")" = 1 ]
  [ "$(jq -r 'has("vision_disabled_args_index")' "$CFG")" = false ]
}

@test "vision on: сохранённый индекс больше длины .args — флаг в конец" {
  run ctl vision off
  jq '.vision_disabled_args_index = 99' "$CFG" > "$TMP_DIR/cfg/i.json"
  mv "$TMP_DIR/cfg/i.json" "$CFG"
  run ctl vision on
  [ "$status" -eq 0 ]
  [ "$(jq -c '.args[-1]' "$CFG")" = '"--vision"' ]
}

@test "vision on без секции vision — код 1, конфиг не меняется" {
  jq 'del(.vision)' "$CFG" > "$TMP_DIR/cfg/novision.json"
  mv "$TMP_DIR/cfg/novision.json" "$CFG"
  before="$(sha256sum "$CFG" | cut -d' ' -f1)"
  run ctl vision on
  [ "$status" -eq 1 ]
  [[ "$output" == *"нет секции vision"* ]]
  [ "$(sha256sum "$CFG" | cut -d' ' -f1)" = "$before" ]
}

@test "vision с неверным аргументом: код 2" {
  run ctl vision maybe
  [ "$status" -eq 2 ]
}

###############################################################################
# start / stop / restart / logs / bench
###############################################################################
@test "restart: перезапуск и ожидание API до готовности" {
  run ctl restart
  [ "$status" -eq 0 ]
  [[ "$output" == *"API: отвечает"* ]]
  [[ "$output" == *"готово: strata.service (restart)"* ]]
  grep -q 'systemctl --user restart strata.service' "$CALLS"
}

@test "start: юнит в failed и API не отвечает — код 1 и последние строки журнала" {
  touch "$TMP_DIR/start_fails" "$TMP_DIR/api_down"
  run ctl start
  [ "$status" -eq 1 ]
  [[ "$output" == *"failed"* ]]
  [[ "$output" == *"journal-line-strata"* ]]
}

@test "stop: останавливает юнит без ожидания API" {
  run ctl stop
  [ "$status" -eq 0 ]
  [[ "$output" == *"остановлено: strata.service"* ]]
  grep -q 'systemctl --user stop strata.service' "$CALLS"
}

@test "-n load и -n unload: только план, API не вызывается" {
  run ctl -n load
  [ "$status" -eq 0 ]
  [[ "$output" == *"[dry-run] будет: POST http://127.0.0.1:18083/load"* ]]
  run ctl -n unload
  [ "$status" -eq 0 ]
  [[ "$output" == *"[dry-run] будет: POST http://127.0.0.1:18083/unload?wait=1"* ]]
  ! grep -q '/load\|/unload' "$CALLS"
}

@test "load: модель загружена — код 0, POST с JSON-телом" {
  echo '{"status":"loaded"}' > "$TMP_DIR/model_reply"
  echo 200 > "$TMP_DIR/model_code"
  run ctl load
  [ "$status" -eq 0 ]
  [[ "$output" == *"модель загружена"* ]]
  grep -q '18083/load$' "$CALLS"
}

@test "load: сервер вернул 503 с error.message — код 1 и текст ошибки" {
  echo '{"error":{"message":"не хватает VRAM для модели"}}' > "$TMP_DIR/model_reply"
  echo 503 > "$TMP_DIR/model_code"
  run ctl load
  [ "$status" -eq 1 ]
  [[ "$output" == *"загрузка не удалась: не хватает VRAM для модели"* ]]
}

@test "load: нет связи с движком (сбой curl) — код 1 с понятным сообщением" {
  touch "$TMP_DIR/model_curl_fails"
  run ctl load
  [ "$status" -eq 1 ]
  [[ "$output" == *"нет ответа от http://127.0.0.1:18083/load"* ]]
}

@test "unload: модель выгружена — код 0" {
  echo '{"status":"unloaded"}' > "$TMP_DIR/model_reply"
  echo 200 > "$TMP_DIR/model_code"
  run ctl unload
  [ "$status" -eq 0 ]
  [[ "$output" == *"модель выгружена"* ]]
  grep -q '18083/unload?wait=1$' "$CALLS"
}

@test "unload: модель занята запросом (409) — код 1 с сообщением «повторите позже»" {
  echo '{"status":"busy"}' > "$TMP_DIR/model_reply"
  echo 409 > "$TMP_DIR/model_code"
  run ctl unload
  [ "$status" -eq 1 ]
  [[ "$output" == *"модель занята запросом, повторите позже"* ]]
}

@test "unload: сервер вернул ошибку без status — код 1 и HTTP-код" {
  echo 'не json' > "$TMP_DIR/model_reply"
  echo 500 > "$TMP_DIR/model_code"
  run ctl unload
  [ "$status" -eq 1 ]
  [[ "$output" == *"выгрузка не удалась: HTTP 500"* ]]
}

# ---------------------------------------------------------------------------
# model: выбор модели
# ---------------------------------------------------------------------------

# Две модели (qwen4 — выбрана, nemochonk) и ссылка active.json вместо обычного конфига
two_models() {
  local name
  for name in qwen4 nemochonk; do
    mkdir -p "$TMP_DIR/models/$name"
    jq --arg n "$name" '.model_name = $n' "$CFG" > "$TMP_DIR/models/$name/strata-$name.json"
  done
  LINK="$TMP_DIR/models/active.json"
  ln -s "$TMP_DIR/models/qwen4/strata-qwen4.json" "$LINK"
  sed -i "s|^STRATA_CONFIG=.*|STRATA_CONFIG=\"$LINK\"|" "$WORK_DIR/conf/stratactl.conf"
  echo '{"loaded":true}' > "$TMP_DIR/model_reply"
  echo 200 > "$TMP_DIR/model_code"
}

linked_model() { basename "$(dirname "$(readlink -f "$LINK")")"; }

@test "model: список моделей, выбранная отмечена; status --json отдаёт profiles" {
  two_models
  run ctl model
  [ "$status" -eq 0 ]
  [[ "$output" == *"* qwen4 — qwen4"* ]]
  [[ "$output" == *"  nemochonk — nemochonk"* ]]
  run ctl status --json
  [ "$(jq -r '.profiles.active' <<<"$output")" = qwen4 ]
  [ "$(jq -c '.profiles.available' <<<"$output")" = '["nemochonk","qwen4"]' ]
}

@test "-n model use: план, ссылка и юнит не тронуты" {
  two_models
  run ctl -n model use nemochonk
  [ "$status" -eq 0 ]
  [[ "$output" == *"[dry-run] будет: выбрать модель «nemochonk»"* ]]
  [ "$(linked_model)" = qwen4 ]
  ! grep -qE 'systemctl .*restart|/unload|/load' "$CALLS"
}

@test "model use: выгрузка прежней, ссылка, перезапуск и загрузка новой" {
  two_models
  run ctl model use nemochonk
  [ "$status" -eq 0 ]
  [[ "$output" == *"готово: работает модель «nemochonk»"* ]]
  [ "$(linked_model)" = nemochonk ]
  [ -L "$LINK" ]
  [ "$(grep -oE '/unload|user restart|/load' "$CALLS" | tr '\n' ' ')" = "/unload user restart /load " ]
  [ -z "$(find "$TMP_DIR/models" -name '.stratactl-link*')" ]
}

@test "model use: модель занята запросом — код 1, ничего не переключено" {
  two_models
  echo 409 > "$TMP_DIR/model_code"
  run ctl model use nemochonk
  [ "$status" -eq 1 ]
  [[ "$output" == *"повторите позже"* ]]
  [ "$(linked_model)" = qwen4 ]
  ! grep -q 'systemctl .*restart' "$CALLS"
}

@test "model use: новая модель не загрузилась — возвращена прежняя, код 1" {
  two_models
  echo '{"loaded":false}' > "$TMP_DIR/health_json"
  echo 503 > "$TMP_DIR/model_code"
  run ctl model use nemochonk
  [ "$status" -eq 1 ]
  [[ "$output" == *"возврат прежней модели"* ]]
  [ "$(linked_model)" = qwen4 ]
  [ "$(grep -c 'systemctl .*restart' "$CALLS")" -eq 2 ]
}

@test "model use: юнит остановлен — меняется только ссылка, юнит не запускается" {
  two_models
  echo inactive > "$UNIT_STATE"
  run ctl model use nemochonk
  [ "$status" -eq 0 ]
  [ "$(linked_model)" = nemochonk ]
  ! grep -q 'systemctl .*start' "$CALLS"
}

@test "model use: нет файла модели — код 1 до переключения" {
  two_models
  jq '.tokenizer = "/нет/tokenizer"' "$TMP_DIR/models/nemochonk/strata-nemochonk.json" > "$TMP_DIR/x.json"
  mv "$TMP_DIR/x.json" "$TMP_DIR/models/nemochonk/strata-nemochonk.json"
  run ctl model use nemochonk
  [ "$status" -eq 1 ]
  [[ "$output" == *"не хватает файлов: tokenizer: /нет/tokenizer"* ]]
  [ "$(linked_model)" = qwen4 ]
}

@test "model use: неизвестное и недопустимое имя — код 2; обычный файл вместо ссылки — код 1" {
  two_models
  run ctl model use gpt
  [ "$status" -eq 2 ]
  run ctl model use ../qwen4
  [ "$status" -eq 2 ]
  rm "$LINK"
  cp "$TMP_DIR/models/qwen4/strata-qwen4.json" "$LINK"
  run ctl model use nemochonk
  [ "$status" -eq 1 ]
  [ ! -L "$LINK" ]
}

@test "config set-arg через ссылку: меняется файл модели, ссылка остаётся ссылкой" {
  two_models
  run ctl config set-arg --port 9
  [ "$status" -eq 0 ]
  [ -L "$LINK" ]
  [[ "$(jq -c .args "$TMP_DIR/models/qwen4/strata-qwen4.json")" == *'"--port","9"'* ]]
}

@test "vision off → on для NemoChonk: ключ nemochonk_vision, флаг --vision не добавляется" {
  jq '{model_name, exe, tokenizer, log, args: ["--ctx", "4096"], nemochonk_vision: "/m/v.strata"}' "$CFG" > "$TMP_DIR/n.json"
  cp "$TMP_DIR/n.json" "$CFG"
  run ctl vision off
  [ "$status" -eq 0 ]
  [ "$(jq -r '.nemochonk_vision // "нет"' "$CFG")" = нет ]
  run ctl vision on
  [ "$status" -eq 0 ]
  [ "$(jq -S . "$CFG")" = "$(jq -S . "$TMP_DIR/n.json")" ]
}

@test "-n restart: systemctl не вызывается, печатается план" {
  run ctl -n restart
  [ "$status" -eq 0 ]
  [[ "$output" == *"[dry-run] будет: systemctl --user restart strata.service"* ]]
  ! grep -q 'systemctl --user restart' "$CALLS"
}

@test "logs engine -n 2: последние строки файла лога из конфига" {
  mkdir -p "$TMP_DIR/logs"
  printf 'l1\nl2\nl3\n' > "$TMP_DIR/logs/engine.log"
  run ctl logs engine -n 2
  [ "$status" -eq 0 ]
  [ "$output" = $'l2\nl3' ]
}

@test "logs -n: не число — код 2" {
  run ctl logs -n abc
  [ "$status" -eq 2 ]
}

@test "-n bench: только план, API и python не вызываются" {
  run ctl -n bench
  [ "$status" -eq 0 ]
  [[ "$output" == *"[dry-run] будет: замер qwen4 через http://127.0.0.1:18083"* ]]
  [ ! -s "$CALLS" ]
}

###############################################################################
# update
###############################################################################
@test "-n update: план с последним релизным тегом (semver, аннотированный тег разыменован), без fetch и cmake" {
  run ctl -n update
  [ "$status" -eq 0 ]
  [[ "$output" == *"Установлено: 1111111; ставится последний релизный тег v1.10.0: 5555555"* ]]
  [[ "$output" == *"[dry-run] будет: git fetch --depth 1 origin refs/tags/v1.10.0"* ]]
  [[ "$output" == *"[dry-run] будет: cmake engine"* ]]
  ! grep -q 'fetch' "$CALLS"
  ! grep -q '^cmake' "$CALLS"
  [ "$(cat "$HEAD_FILE")" = "$SHA_CUR" ]
}

@test "update: уже актуальная версия — без --force ничего не собирается" {
  run ctl update --ref "$SHA_CUR"
  [ "$status" -eq 0 ]
  [[ "$output" == *"уже актуален"* ]]
  ! grep -q 'fetch' "$CALLS"
  ! grep -q '^cmake' "$CALLS"
}

@test "update --ref: недопустимое значение — код 2, git не вызывается" {
  run ctl update --ref '../../etc'
  [ "$status" -eq 2 ]
  [[ "$output" == *"недопустимое --ref"* ]]
  run ctl update --ref --upload-pack=evil
  [ "$status" -eq 2 ]
  [ ! -s "$CALLS" ]
}

@test "-n update --ref SHA: коммит ставится без запроса тегов" {
  run ctl -n update --ref "$SHA_NEW"
  [ "$status" -eq 0 ]
  [[ "$output" == *"ставится коммит 2222222: 2222222"* ]]
  ! grep -q 'ls-remote' "$CALLS"
}

@test "update: сборка и замена — новая версия в build-q4lite, старая в *.prev, юнит перезапущен" {
  run ctl update --ref "$SHA_NEW"
  [ "$status" -eq 0 ]
  [[ "$output" == *"== [5/5] Установлено"* ]]
  [ "$(cat "$HEAD_FILE")" = "$SHA_NEW" ]
  [[ "$("$SRC/build-q4lite/strata" --version)" == *"2.0"* ]]
  [[ "$("$SRC/build-q4lite.prev/strata" --version)" == *"1.0"* ]]
  [[ "$("$SRC/build-vision/bin/strata-vision" --version)" == *"2.0"* ]]
  [[ "$("$SRC/build-vision.prev/bin/strata-vision" --version)" == *"1.0"* ]]
  [ ! -e "$SRC/build-q4lite.new" ]
  grep -q 'systemctl --user stop strata.service' "$CALLS"
  grep -q 'systemctl --user start strata.service' "$CALLS"
}

@test "update: есть build-nemochonk — ncx пересобирается и заменяется вместе с остальными" {
  mkdir -p "$SRC/build-nemochonk"
  printf '#!/usr/bin/env bash\necho "ncx 1.0"\n' > "$SRC/build-nemochonk/ncx"
  chmod +x "$SRC/build-nemochonk/ncx"
  run ctl update --ref "$SHA_NEW"
  [ "$status" -eq 0 ]
  [[ "$("$SRC/build-nemochonk/ncx")" == *"2.0"* ]]
  [[ "$("$SRC/build-nemochonk.prev/ncx")" == *"1.0"* ]]
  [[ "$output" == *"build-nemochonk.prev"* ]]
}

@test "update: ошибка сборки — исходники возвращены на прежний коммит, каталоги не тронуты" {
  touch "$TMP_DIR/cmake_fails"
  run ctl update --ref "$SHA_NEW"
  [ "$status" -eq 1 ]
  [[ "$output" == *"сборка движка не удалась"* ]]
  grep -q "checkout --detach $SHA_CUR" "$CALLS"
  [ "$(cat "$HEAD_FILE")" = "$SHA_CUR" ]
  [[ "$("$SRC/build-q4lite/strata" --version)" == *"1.0"* ]]
  [ ! -e "$SRC/build-q4lite.prev" ]
  ! grep -q 'systemctl --user stop' "$CALLS"
}

@test "update: новая сборка не запускается — исходники на прежнем коммите, *.new удалены, рабочие не тронуты, код 1" {
  touch "$TMP_DIR/new_broken"
  run ctl update --ref "$SHA_NEW"
  [ "$status" -eq 1 ]
  [[ "$output" == *"новая сборка не прошла проверку"* ]]
  grep -q "checkout --detach $SHA_CUR" "$CALLS"
  [ "$(cat "$HEAD_FILE")" = "$SHA_CUR" ]
  [ ! -e "$SRC/build-q4lite.new" ]
  [ ! -e "$SRC/build-vision.new" ]
  [ ! -e "$SRC/build-q4lite.prev" ]
  [[ "$("$SRC/build-q4lite/strata" --version)" == *"1.0"* ]]
  [[ "$("$SRC/build-vision/bin/strata-vision" --version)" == *"1.0"* ]]
  ! grep -q 'systemctl --user stop' "$CALLS"
}

@test "update: вторая перестановка каталогов (vision) падает — оба каталога в исходном состоянии, юнит запущен, код 1" {
  real_mv="$(command -v mv)"
  cat > "$STUB_DIR/mv" <<EOF
#!/usr/bin/env bash
for a in "\$@"; do
  case "\$a" in *build-vision.new*) echo "mv \$*" >> "$CALLS"; exit 1 ;; *) ;; esac
done
exec "$real_mv" "\$@"
EOF
  chmod +x "$STUB_DIR/mv"
  run ctl update --ref "$SHA_NEW"
  [ "$status" -eq 1 ]
  [[ "$output" == *"замена каталогов не удалась"* ]]
  [[ "$("$SRC/build-q4lite/strata" --version)" == *"1.0"* ]]
  [[ "$("$SRC/build-vision/bin/strata-vision" --version)" == *"1.0"* ]]
  [ ! -e "$SRC/build-q4lite.prev" ]
  [ ! -e "$SRC/build-vision.prev" ]
  [ "$(cat "$UNIT_STATE")" = active ]
  grep -q 'systemctl --user start strata.service' "$CALLS"
}

@test "update: новая версия не отвечает по API после замены — откат *.prev, исходники на прежнем коммите, код 1" {
  touch "$TMP_DIR/api_down"
  run ctl update --ref "$SHA_NEW"
  [ "$status" -eq 1 ]
  [[ "$output" == *"откатано"* ]]
  [[ "$("$SRC/build-q4lite/strata" --version)" == *"1.0"* ]]
  [[ "$("$SRC/build-vision/bin/strata-vision" --version)" == *"1.0"* ]]
  [ ! -e "$SRC/build-q4lite.prev" ]
  [ ! -e "$SRC/build-vision.prev" ]
  [ "$(cat "$HEAD_FILE")" = "$SHA_CUR" ]
  grep -q 'systemctl --user start strata.service' "$CALLS"
}
