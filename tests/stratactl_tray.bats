#!/usr/bin/env bats
# Тесты трея Strata (stratactl/stratactl_tray.py) в режиме --print-menu: состояние
# и меню строятся по JSON-файлу, без графики, без PyQt6 и без вызова stratactl.

setup() {
  REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
  TRAY="$REPO_ROOT/stratactl/stratactl_tray.py"
  STATUS_FILE="$BATS_TEST_TMPDIR/status.json"
}

@test "трей --print-menu: работает — состояние ok, пункты запуска, vision и терминала" {
  cat > "$STATUS_FILE" <<'EOF'
{"unit":{"name":"strata.service","active":"active","enabled":"enabled"},
 "api":{"url":"http://127.0.0.1:8083","up":true,"models":["qwen4-35b-a3b-strata"]},
 "model":{"name":"qwen4-35b-a3b-strata","served":true},
 "engine":{"pid":1,"rss_bytes":1,"vram_process_mib":6302},
 "gpu":{"used_mib":7269,"total_mib":8192,"util_pct":33},
 "ram":{"available_bytes":5996220416},
 "version":"strata 0.1.92","commit":"715c2c3","vision":true}
EOF
  run python3 "$TRAY" --print-menu --status-file "$STATUS_FILE"
  [ "$status" -eq 0 ]
  [[ "$output" == *"state: ok"* ]]
  [[ "$output" == *"Strata: работает | VRAM 7.1/8.0 ГиБ"* ]]
  [[ "$output" == *"Запустить  <disabled; bg: stratactl start>"* ]]
  [[ "$output" == *"Остановить  <bg: stratactl stop>"* ]]
  [[ "$output" == *"Перезапустить  <bg: stratactl restart>"* ]]
  [[ "$output" == *"[x] Изображения (vision)  <bg: stratactl vision off>"* ]]
  [[ "$output" == *"Обновить Strata (в терминале)  <term: stratactl update>"* ]]
}

@test "трей --print-menu: остановлен — состояние stopped, запуск доступен, остановка нет" {
  cat > "$STATUS_FILE" <<'EOF'
{"unit":{"name":"strata.service","active":"inactive","enabled":"enabled"},
 "api":{"url":"http://127.0.0.1:8083","up":false,"models":[]},
 "model":{"name":"qwen4-35b-a3b-strata","served":false},
 "gpu":{"used_mib":0,"total_mib":8192},"ram":{"available_bytes":0},
 "version":"strata 0.1.92","vision":false}
EOF
  run python3 "$TRAY" --print-menu --status-file "$STATUS_FILE"
  [ "$status" -eq 0 ]
  [[ "$output" == *"state: stopped"* ]]
  [[ "$output" == *"Strata: остановлен"* ]]
  [[ "$output" == *"Запустить  <bg: stratactl start>"* ]]
  [[ "$output" == *"Остановить  <disabled; bg: stratactl stop>"* ]]
}

@test "трей --print-menu: vision выключен — пункт снят и предлагает включение" {
  cat > "$STATUS_FILE" <<'EOF'
{"unit":{"name":"strata.service","active":"active","enabled":"enabled"},
 "api":{"url":"http://127.0.0.1:8083","up":true,"models":["qwen4-35b-a3b-strata"]},
 "model":{"name":"qwen4-35b-a3b-strata","served":true},
 "gpu":{"used_mib":7000,"total_mib":8192},"ram":{"available_bytes":1073741824},
 "version":"strata 0.1.92","vision":false}
EOF
  run python3 "$TRAY" --print-menu --dry-run --status-file "$STATUS_FILE"
  [ "$status" -eq 0 ]
  [[ "$output" == *"state: ok"* ]]
  [[ "$output" == *"[ ] Изображения (vision)  <bg: stratactl vision on>"* ]]
  [[ "$output" == *"DRY-RUN"* ]]
}

@test "трей --print-menu: служба запускается — состояние starting" {
  cat > "$STATUS_FILE" <<'EOF'
{"unit":{"name":"strata.service","active":"activating","enabled":"enabled"},
 "api":{"up":false},"model":{"served":false},"vision":true}
EOF
  run python3 "$TRAY" --print-menu --status-file "$STATUS_FILE"
  [ "$status" -eq 0 ]
  [[ "$output" == *"state: starting"* ]]
  [[ "$output" == *"Strata: запускается"* ]]
}

@test "трей --print-menu: служба failed — состояние fail" {
  cat > "$STATUS_FILE" <<'EOF'
{"unit":{"name":"strata.service","active":"failed","enabled":"enabled"},"api":{"up":false}}
EOF
  run python3 "$TRAY" --print-menu --status-file "$STATUS_FILE"
  [ "$status" -eq 0 ]
  [[ "$output" == *"state: fail"* ]]
}

@test "трей --print-menu: нечитаемый статус — состояние fail" {
  echo 'не json' > "$STATUS_FILE"
  run python3 "$TRAY" --print-menu --status-file "$STATUS_FILE"
  [ "$status" -eq 0 ]
  [[ "$output" == *"state: fail"* ]]
  [[ "$output" == *"stratactl status не ответил"* ]]
}

@test "трей --print-menu: API отвечает, модель выгружена (loaded=false) — состояние idle, загрузка доступна" {
  cat > "$STATUS_FILE" <<'EOF2'
{"unit":{"name":"strata.service","active":"active","enabled":"enabled"},
 "api":{"url":"http://127.0.0.1:8083","up":true,"loaded":false,"models":["qwen4"]},
 "model":{"name":"qwen4","served":true,"lazy_load":true,"idle_unload_s":600},
 "gpu":{"used_mib":1000,"total_mib":8192},"ram":{"available_bytes":1073741824},
 "version":"strata 0.1.92","vision":true}
EOF2
  run python3 "$TRAY" --print-menu --status-file "$STATUS_FILE"
  [ "$status" -eq 0 ]
  [[ "$output" == *"state: idle"* ]]
  [[ "$output" == *"Strata: модель выгружена, ждёт запроса"* ]]
  [[ "$output" == *"Загрузить модель  <bg: stratactl load>"* ]]
  [[ "$output" == *"Выгрузить модель  <disabled; bg: stratactl unload>"* ]]
}

@test "трей --print-menu: модель загружена (loaded=true) — состояние ok, выгрузка доступна" {
  cat > "$STATUS_FILE" <<'EOF2'
{"unit":{"name":"strata.service","active":"active","enabled":"enabled"},
 "api":{"url":"http://127.0.0.1:8083","up":true,"loaded":true,"models":["qwen4"]},
 "model":{"name":"qwen4","served":true},
 "gpu":{"used_mib":7000,"total_mib":8192},"ram":{"available_bytes":1073741824},
 "version":"strata 0.1.92","vision":false}
EOF2
  run python3 "$TRAY" --print-menu --status-file "$STATUS_FILE"
  [ "$status" -eq 0 ]
  [[ "$output" == *"state: ok"* ]]
  [[ "$output" == *"Загрузить модель  <disabled; bg: stratactl load>"* ]]
  [[ "$output" == *"Выгрузить модель  <bg: stratactl unload>"* ]]
}

@test "трей --print-menu: две модели — подменю «Сменить модель», выбранная отмечена; одна — подменю нет" {
  cat > "$STATUS_FILE" <<'EOF2'
{"unit":{"active":"active","enabled":"enabled"},"api":{"up":true,"loaded":true},
 "model":{"name":"qwen4","served":true},
 "profiles":{"active":"qwen4","available":["nemochonk","qwen4"]},"vision":true}
EOF2
  run python3 "$TRAY" --print-menu --status-file "$STATUS_FILE"
  [ "$status" -eq 0 ]
  [[ "$output" == *"Сменить модель"* ]]
  [[ "$output" == *"  [ ] nemochonk  <bg: stratactl model use nemochonk>"* ]]
  [[ "$output" == *"  [x] qwen4  <disabled; bg: stratactl model use qwen4>"* ]]
  sed -i 's/"nemochonk",//' "$STATUS_FILE"
  run python3 "$TRAY" --print-menu --status-file "$STATUS_FILE"
  [[ "$output" != *"Сменить модель"* ]]
}
