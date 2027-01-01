#!/usr/bin/env bash
# stratactl.sh — управление локальным движком Strata (юнит strata.service,
# OpenAI-совместимый API на 127.0.0.1:8083): статус, запуск/остановка,
# выбор модели, её загрузка/выгрузка, логи, проверка окружения, правка конфига движка, переключение vision,
# замер скорости и обновление исходников с пересборкой и откатом.
#
# Юнит пользовательский (systemctl --user): привилегий и sudo не требуется.
# Без аргументов в терминале открывает интерактивное меню.
# Шаги, меняющие систему, поддерживают -n/--dry-run: только план, без записи.
set -Eeuo pipefail
# Подстановки $(...) наследуют set -e: ошибка функции внутри них не теряется молча
shopt -s inherit_errexit

###############################################################################
# SCRIPT ID / PATHS
###############################################################################
SCRIPT_NAME="$(basename -- "$0")"
SCRIPT_BASE="stratactl"
SCRIPT_PATH="$(readlink -f -- "$0")"
SCRIPT_DIR="$(dirname -- "${SCRIPT_PATH}")"
# Код — в подкаталоге stratactl/, а conf/ и logs/ общие и лежат в корне репозитория
REPO_DIR="$(dirname -- "${SCRIPT_DIR}")"
# jq-фильтры правок конфига и doctor — файлы рядом с этим скриптом (путь через readlink -f)
JQ_DIR="${SCRIPT_DIR}/jq"
CONF_DIR="${REPO_DIR}/conf"
CONF_FILE="${CONF_DIR}/stratactl.conf"
LOG_DIR="${MYTASKS_LOG_DIR:-${REPO_DIR}/logs}"
TIMESTAMP="$(date '+%Y-%m-%d-%H-%M-%S')"
LOG_FILE="${LOG_DIR}/${SCRIPT_BASE}-${TIMESTAMP}.jsonl"
LOG_TEMPLATE_FILE="${CONF_DIR}/log_template.conf"

# Значения по умолчанию (переопределяются conf/stratactl.conf)
STRATA_URL="http://127.0.0.1:8083"
STRATA_UNIT="strata.service"
STRATA_SRC="${HOME}/.local/src/strata"
# Модели: ${STRATA_MODELS_DIR}/ИМЯ/strata-ИМЯ.json; STRATA_CONFIG — ссылка на конфиг выбранной (model use)
STRATA_MODELS_DIR="/var/lib/strata"
STRATA_CONFIG="/var/lib/strata/active.json"
ENGINE_BUILD_DIR="build-q4lite"
VISION_BUILD_DIR="build-vision"
# Движок ncx (NemoChonk): update пересобирает его, только если каталог уже есть
NCX_BUILD_DIR="build-nemochonk"
STRATA_GEOMETRY="q4_lite"
CUDA_ARCH="86"
BUILD_JOBS="14"
# latest-tag — последний тег vX.Y.Z из origin; иначе имя тега или полный SHA
STRATA_REF="latest-tag"
HEALTH_TIMEOUT_SECS="600"
LOG_KEEP="10"
CONFIG_BACKUP_KEEP="10"
BENCH_TIMEOUT_SECS="1200"
# Файл с MemAvailable; переопределяется только в тестах (env)
MEMINFO_FILE="${MEMINFO_FILE:-/proc/meminfo}"

if [[ -r "${CONF_FILE}" ]]; then
    # shellcheck source=/dev/null
    source "${CONF_FILE}"
fi
if [[ -r "${LOG_TEMPLATE_FILE}" ]]; then
    # shellcheck source=/dev/null
    source "${LOG_TEMPLATE_FILE}"
fi
# Дальше STRATA_CONFIG — сам файл: правка через mv не должна заменить ссылку обычным файлом
STRATA_CONFIG_LINK="${STRATA_CONFIG}"
if [[ -L "${STRATA_CONFIG}" ]]; then
    STRATA_CONFIG="$(readlink -m -- "${STRATA_CONFIG}")"
fi
LOG_SCHEMA_VERSION="${LOG_SCHEMA_VERSION:-1.0}"
LOG_COMPAT_TARGETS="${LOG_COMPAT_TARGETS:-elk,opensearch,loki,graylog,splunk}"

DRY_RUN=0
JSON_OUT=0
NO_LOG=0
CUR_SHA=""
UPD_FETCH=""
UPD_SHA=""
UPD_LABEL=""
BENCH_LAST_CODE=""
BENCH_LAST_SUMMARY=""
DOCTOR_PROBLEMS=0
DEPS_CHANGED=0
# Имена каталогов, переставленных в текущем update: " имя имя " (для отката)
SWAP_MOVED=""
SWAP_INSTALLED=""
# Каталоги сборок, которые меняет текущий update
UPD_DIRS=()
TMP_FILES=()
cleanup_tmp() {
    if ((${#TMP_FILES[@]} > 0)); then
        rm -f -- "${TMP_FILES[@]}"
    fi
}
trap cleanup_tmp EXIT

###############################################################################
# HELPERS
###############################################################################
ts() { date '+%Y-%m-%dT%H:%M:%S%z'; }

json_escape() {
    printf '%s' "$1" | sed 's/\\/\\\\/g; s/"/\\"/g; s/\r//g' | tr '\n' ' '
}

log_json() {
    local level="$1" event="$2" msg="$3" detail="${4:-}"
    if [[ "${NO_LOG}" -eq 1 ]]; then return 0; fi
    local msg_esc detail_esc level_norm timestamp
    msg_esc="$(json_escape "${msg}")"
    detail_esc="$(json_escape "${detail}")"
    level_norm="$(printf '%s' "${level}" | tr '[:upper:]' '[:lower:]')"
    timestamp="$(ts)"
    mkdir -p "${LOG_DIR}" 2>/dev/null || return 0
    printf '{"@timestamp":"%s","schema.version":"%s","compat.targets":"%s","log.level":"%s","message":"%s","event.action":"%s","service.name":"%s","script":"%s","event":"%s","level":"%s","msg":"%s","detail":"%s","dry_run":%s}\n' \
        "${timestamp}" "${LOG_SCHEMA_VERSION}" "${LOG_COMPAT_TARGETS}" "${level_norm}" "${msg_esc}" "${event}" \
        "${SCRIPT_BASE}" "${SCRIPT_NAME}" "${event}" "${level_norm}" "${msg_esc}" "${detail_esc}" "${DRY_RUN}" \
        >>"${LOG_FILE}" 2>/dev/null || true
}

cleanup_logs() {
    if [[ "${NO_LOG}" -eq 1 || ! -d "${LOG_DIR}" ]]; then return 0; fi
    local old_logs=() listing old
    listing="$(find "${LOG_DIR}" -maxdepth 1 -type f -name "${SCRIPT_BASE}-*.jsonl" -printf '%T@|%p\n' 2>/dev/null || true)"
    old="$(sort -nr <<<"${listing}" | awk -F'|' -v keep="${LOG_KEEP}" 'NR > keep { print $2 }')"
    if [[ -n "${old}" ]]; then
        mapfile -t old_logs <<<"${old}"
        rm -f -- "${old_logs[@]}"
    fi
}

info() { printf '%s\n' "$*"; }
warn() { printf 'ВНИМАНИЕ: %s\n' "$*" >&2; }
die() {
    local rc="${2:-1}"
    printf 'Ошибка: %s\n' "$1" >&2
    log_json "ERROR" "fail" "$1"
    exit "${rc}"
}

# Действие, меняющее систему: в dry-run печатает план и пишет dry_<event>.
# Возвращает 0, если действие нужно выполнить, и 1 в dry-run.
act() {
    local event="$1" desc="$2"
    if [[ "${DRY_RUN}" -eq 1 ]]; then
        printf '[dry-run] будет: %s\n' "${desc}"
        log_json "INFO" "dry_${event}" "${desc}"
        return 1
    fi
    log_json "INFO" "${event}" "${desc}"
    return 0
}

need_cmd() {
    local c
    for c in "$@"; do
        command -v "${c}" >/dev/null 2>&1 || die "не найдена программа «${c}»" 2
    done
}

human_bytes() {
    local b="${1:-0}"
    awk -v b="${b}" 'BEGIN {
        split("Б КиБ МиБ ГиБ ТиБ", u, " "); i = 1
        while (b >= 1024 && i < 5) { b /= 1024; i++ }
        printf (i == 1 ? "%d %s" : "%.1f %s"), b, u[i]
    }'
}

# Абсолютный путь из конфига: относительный — от cwd движка
abs_path() {
    local p="$1" cwd
    cwd="$(cfg_value '.cwd // ""')"
    if [[ "${p}" == /* || -z "${cwd}" ]]; then
        printf '%s' "${p}"
    else
        printf '%s/%s' "${cwd}" "${p}"
    fi
}

###############################################################################
# СОСТОЯНИЕ СЕРВИСА И ПРОЦЕССОВ
###############################################################################
api_up() {
    curl -fsS --max-time "${1:-3}" "${STRATA_URL}/v1/models" >/dev/null 2>&1
}

# Поле loaded из GET /health: true | false; пусто, если ответа нет или поля нет
api_loaded() {
    local raw
    raw="$(curl -fsS --max-time 3 "${STRATA_URL}/health" 2>/dev/null || true)"
    if [[ -z "${raw}" ]]; then return 0; fi
    jq -r 'if (.loaded | type) == "boolean" then (.loaded | tostring) else "" end' <<<"${raw}" 2>/dev/null || true
}

unit_state() {
    local st
    st="$(systemctl --user is-active "${STRATA_UNIT}" 2>/dev/null || true)"
    printf '%s' "${st:-unknown}"
}

unit_enabled() {
    local st
    st="$(systemctl --user is-enabled "${STRATA_UNIT}" 2>/dev/null || true)"
    printf '%s' "${st:-unknown}"
}

unit_cgroup() {
    systemctl --user show -p ControlGroup --value "${STRATA_UNIT}" 2>/dev/null || true
}

# Движок выбранной модели — .exe её конфига; без конфига — основной движок
engine_path() {
    local exe
    exe="$(cfg_value '.exe // ""')"
    if [[ -n "${exe}" ]]; then
        abs_path "${exe}"
    else
        printf '%s/%s/strata' "${STRATA_SRC}" "${ENGINE_BUILD_DIR}"
    fi
}

# Процесс принадлежит юниту, если его cgroup совпадает с cgroup юнита
pid_in_unit() {
    local pid="$1" cg="$2" line
    if [[ -z "${cg}" || ! -r "/proc/${pid}/cgroup" ]]; then return 1; fi
    while IFS= read -r line; do
        if [[ "${line}" == "0::${cg}" ]]; then return 0; fi
    done <"/proc/${pid}/cgroup"
    return 1
}

# PID движка (процесс с путём из engine_path): сначала из юнита
engine_pid() {
    local want cg pid args first="" rc
    want="$(engine_path)"
    cg="$(unit_cgroup)"
    while read -r pid args; do
        if [[ "${args}" != "${want}" && "${args}" != "${want} "* ]]; then continue; fi
        pid_in_unit "${pid}" "${cg}"
        rc=$?
        if ((rc == 0)); then
            printf '%s' "${pid}"
            return 0
        fi
        if [[ -z "${first}" ]]; then first="${pid}"; fi
    done < <(ps -eo pid=,args= 2>/dev/null || true)
    printf '%s' "${first}"
}

rss_kib() {
    local pid="$1"
    [[ -n "${pid}" ]] || return 0
    ps -o rss= -p "${pid}" 2>/dev/null | tr -d ' ' || true
}

# VRAM процесса в МиБ по nvidia-smi (пусто, если процесса нет в списке)
gpu_proc_mib() {
    local pid="$1"
    [[ -n "${pid}" ]] && command -v nvidia-smi >/dev/null 2>&1 || return 0
    nvidia-smi --query-compute-apps=pid,used_memory --format=csv,noheader,nounits 2>/dev/null \
        | awk -F', *' -v p="${pid}" '$1 == p { print $2; exit }' || true
}

# Загрузка всей карты: «used,total,util» без пробелов
gpu_totals() {
    command -v nvidia-smi >/dev/null 2>&1 || return 0
    nvidia-smi --query-gpu=memory.used,memory.total,utilization.gpu --format=csv,noheader,nounits 2>/dev/null \
        | head -1 | tr -d ' ' || true
}

mem_available_kib() {
    awk '/^MemAvailable:/ { print $2; exit }' "${MEMINFO_FILE}" 2>/dev/null || true
}

disk_avail_bytes() {
    local dir
    dir="$(dirname -- "${STRATA_CONFIG}")"
    df -B1 --output=avail -- "${dir}" 2>/dev/null | tail -1 | tr -d ' ' || true
}

# Версия движка: исполняется только exe из конфига, с --version и тайм-аутом
engine_version() {
    local exe="$1"
    if [[ -z "${exe}" || ! -x "${exe}" ]]; then return 0; fi
    timeout 20 "${exe}" --version 2>&1 | head -1 || true
}

# Ожидание API после start/restart: прогресс раз в 10 с, при failed — выход
wait_api() {
    local t=0 state rc
    while ((t < HEALTH_TIMEOUT_SECS)); do
        api_up 3
        rc=$?
        if ((rc == 0)); then
            info "  API: отвечает (${t} с)"
            return 0
        fi
        state="$(unit_state)"
        if [[ "${state}" == "failed" ]]; then
            warn "юнит ${STRATA_UNIT} в состоянии failed; последние строки журнала:"
            journalctl --user -u "${STRATA_UNIT}" -n 15 --no-pager >&2 2>/dev/null || true
            return 1
        fi
        sleep 2
        t=$((t + 2))
        if ((t % 10 == 0)); then info "  ожидание API: ${t} с"; fi
    done
    warn "API не ответил за ${HEALTH_TIMEOUT_SECS} с"
    return 1
}

# Значение из конфига по фильтру (фильтр — константа в коде); при ошибке — пусто
cfg_value() {
    jq -r "$1" "${STRATA_CONFIG}" 2>/dev/null || true
}

cfg_require() {
    [[ -f "${STRATA_CONFIG}" ]] || die "нет конфига ${STRATA_CONFIG}; выбрать модель: stratactl model use ИМЯ" 1
    jq empty "${STRATA_CONFIG}" >/dev/null 2>&1 || die "конфиг ${STRATA_CONFIG} — не корректный JSON" 1
}

###############################################################################
# КОМАНДЫ: статус
###############################################################################
cmd_status() {
    local ustate uen model api_ok=0 models_raw="" models_csv="" served=0 loaded=""
    local epid rss rss_b vram_pid gline used total util ram_kib ram_b disk_b
    local exe version commit vision_state="off" json_out has_vision disk_h
    local lazy_load idle_s idle_note="" profile profiles
    ustate="$(unit_state)"
    uen="$(unit_enabled)"
    model="$(cfg_value '.model_name // ""')"
    exe="$(cfg_value '.exe // ""')"
    [[ -n "${exe}" ]] && exe="$(abs_path "${exe}")"
    has_vision="$(cfg_value 'if has("vision") or has("nemochonk_vision") then "1" else "0" end')"
    if [[ "${has_vision}" == "1" ]]; then vision_state="on"; fi
    lazy_load="$(cfg_value '.lazy_load // false')"
    idle_s="$(cfg_value '.idle_unload_s // 0')"
    profile="$(model_active)"
    profiles="$(model_names)"

    models_raw="$(curl -fsS --max-time 5 "${STRATA_URL}/v1/models" 2>/dev/null || true)"
    if [[ -n "${models_raw}" ]] && jq -e . <<<"${models_raw}" >/dev/null 2>&1; then
        api_ok=1
        models_csv="$(jq -r '[.data[]?.id] | join(",")' <<<"${models_raw}")"
        if [[ -n "${model}" && ",${models_csv}," == *",${model},"* ]]; then served=1; fi
    fi
    if [[ "${api_ok}" -eq 1 ]]; then loaded="$(api_loaded)"; fi

    epid="$(engine_pid)"
    rss="$(rss_kib "${epid}")"
    vram_pid="$(gpu_proc_mib "${epid}")"
    gline="$(gpu_totals)"
    used=""; total=""; util=""
    if [[ -n "${gline}" ]]; then IFS=',' read -r used total util <<<"${gline}"; fi
    ram_kib="$(mem_available_kib)"
    disk_b="$(disk_avail_bytes)"
    version="$(engine_version "${exe}")"
    commit="$(git -C "${STRATA_SRC}" rev-parse --short HEAD 2>/dev/null || true)"

    if [[ "${JSON_OUT}" -eq 1 ]]; then
        json_out="$(ST_UNIT="${STRATA_UNIT}" ST_UNIT_ACTIVE="${ustate}" ST_UNIT_ENABLED="${uen}" \
            ST_URL="${STRATA_URL}" ST_API_UP="${api_ok}" ST_MODELS="${models_csv}" \
            ST_MODEL="${model}" ST_MODEL_SERVED="${served}" ST_EPID="${epid}" ST_RSS_KIB="${rss}" \
            ST_VRAM_PID="${vram_pid}" ST_GPU_USED="${used}" ST_GPU_TOTAL="${total}" ST_GPU_UTIL="${util}" \
            ST_RAM_KIB="${ram_kib}" ST_DISK="${disk_b}" ST_VERSION="${version}" ST_COMMIT="${commit}" \
            ST_VISION="${vision_state}" ST_LOADED="${loaded}" ST_LAZY="${lazy_load}" ST_IDLE="${idle_s}" \
            ST_PROFILE="${profile}" ST_PROFILES="${profiles}" \
            jq -n '
            def num: if . == null or . == "" then null else (tonumber? // null) end;
            {
              unit: {name: env.ST_UNIT, active: env.ST_UNIT_ACTIVE, enabled: env.ST_UNIT_ENABLED},
              api: {url: env.ST_URL, up: (env.ST_API_UP == "1"),
                    loaded: (if env.ST_LOADED == "true" then true elif env.ST_LOADED == "false" then false else null end),
                    models: (env.ST_MODELS | split(",") | map(select(length > 0)))},
              model: {name: env.ST_MODEL, served: (env.ST_MODEL_SERVED == "1"),
                      lazy_load: (env.ST_LAZY == "true"), idle_unload_s: (env.ST_IDLE | num)},
              profiles: {active: env.ST_PROFILE, available: (env.ST_PROFILES | split("\n") | map(select(length > 0)))},
              engine: {pid: (env.ST_EPID | num),
                       rss_bytes: ((env.ST_RSS_KIB | num) | if . == null then null else . * 1024 end),
                       vram_process_mib: (env.ST_VRAM_PID | num)},
              gpu: {used_mib: (env.ST_GPU_USED | num), total_mib: (env.ST_GPU_TOTAL | num),
                    util_pct: (env.ST_GPU_UTIL | num)},
              ram: {available_bytes: ((env.ST_RAM_KIB | num) | if . == null then null else . * 1024 end)},
              disk: {config_dir_avail_bytes: (env.ST_DISK | num)},
              version: env.ST_VERSION, commit: env.ST_COMMIT,
              vision: (env.ST_VISION == "on")
            }')"
        printf '%s\n' "${json_out}"
        return 0
    fi

    info "Юнит ${STRATA_UNIT}: ${ustate}, автозапуск: ${uen}"
    if [[ "${api_ok}" -eq 1 ]]; then
        if [[ "${served}" -eq 1 ]]; then
            info "API ${STRATA_URL}: отвечает; модель «${model}» в списке"
        else
            info "API ${STRATA_URL}: отвечает; модели «${model}» в списке нет (${models_csv:-пусто})"
        fi
    else
        info "API ${STRATA_URL}: не отвечает"
    fi
    if [[ "${loaded}" == "false" ]]; then
        if [[ "${idle_s}" =~ ^[0-9]+$ ]] && ((idle_s > 0)); then idle_note="; выгрузка после ${idle_s} с простоя"; fi
        info "Модель: выгружена — загрузится при первом запросе (около минуты)${idle_note}"
    fi
    if [[ -n "${epid}" ]]; then
        rss_b="$(human_bytes "$((${rss:-0} * 1024))")"
        info "Движок: PID ${epid}, RSS ${rss_b}, VRAM процесса ${vram_pid:-?} МиБ"
    elif [[ -z "${loaded}" ]]; then
        info "Движок: процесс не найден"
    fi
    if [[ -n "${used}" ]]; then
        info "GPU: ${used}/${total} МиБ VRAM, загрузка ${util}%"
    fi
    if [[ -n "${ram_kib}" ]]; then
        ram_b="$(human_bytes "$((ram_kib * 1024))")"
        info "RAM: доступно ${ram_b}"
    fi
    disk_h="$(human_bytes "${disk_b:-0}")"
    info "Диск каталога конфига: свободно ${disk_h}"
    info "Версия движка: ${version:-?}; коммит исходников: ${commit:-?}; vision: ${vision_state}"
    return 0
}

###############################################################################
# КОМАНДЫ: сервис и логи
###############################################################################
cmd_service() {
    local action="$1" rc
    need_cmd systemctl
    act "service_${action}" "systemctl --user ${action} ${STRATA_UNIT}"
    rc=$?
    if ((rc != 0)); then return 0; fi
    if ! systemctl --user "${action}" "${STRATA_UNIT}"; then
        warn "systemctl --user ${action} ${STRATA_UNIT} завершился ошибкой; последние строки журнала:"
        journalctl --user -u "${STRATA_UNIT}" -n 15 --no-pager >&2 2>/dev/null || true
        die "systemctl --user ${action} ${STRATA_UNIT} не выполнен" 1
    fi
    if [[ "${action}" == "stop" ]]; then
        info "остановлено: ${STRATA_UNIT}"
        return 0
    fi
    wait_api
    rc=$?
    if ((rc != 0)); then return 1; fi
    info "готово: ${STRATA_UNIT} (${action})"
}

cmd_logs() {
    local target="unit" follow=0 lines=60 file
    while (($# > 0)); do
        case "$1" in
            engine) target="engine" ;;
            unit) target="unit" ;;
            -f|--follow) follow=1 ;;
            -n)
                (($# >= 2)) || die "logs -n: нужно число строк" 2
                lines="$2"
                shift
                ;;
            *) die "неизвестный аргумент logs: $1" 2 ;;
        esac
        shift
    done
    [[ "${lines}" =~ ^[0-9]+$ ]] || die "logs -n: «${lines}» — не число" 2
    if [[ "${target}" == "engine" ]]; then
        cfg_require
        file="$(cfg_value '.log // ""')"
        [[ -n "${file}" ]] || die "в конфиге не задан .log" 1
        [[ -r "${file}" ]] || die "лог движка не читается: ${file}" 1
        if [[ "${follow}" -eq 1 ]]; then
            tail -n "${lines}" -f -- "${file}"
        else
            tail -n "${lines}" -- "${file}"
        fi
        return 0
    fi
    if [[ "${follow}" -eq 1 ]]; then
        journalctl --user -u "${STRATA_UNIT}" -n "${lines}" -f
    else
        journalctl --user -u "${STRATA_UNIT}" -n "${lines}" --no-pager
    fi
}

###############################################################################
# КОМАНДЫ: загрузка и выгрузка модели (API движка)
###############################################################################
# Ответ последнего запроса: MODEL_HTTP — код HTTP, MODEL_BODY — тело
MODEL_HTTP=""
MODEL_BODY=""

# POST с JSON-телом (без Content-Type: application/json сервер отвечает 415).
# Пока идёт запрос, печатает прогресс раз в 10 с. Код возврата: 0 — ответ получен, 1 — сбой curl
model_post() {
    local path="$1" max="$2" out pid rc=0 t=0 raw
    out="$(mktemp -- "${TMPDIR:-/tmp}/stratactl-model.XXXXXX")"
    TMP_FILES+=("${out}")
    curl -sS -X POST --max-time "${max}" -H 'Content-Type: application/json' -d '{}' \
        -w $'\n%{http_code}' "${STRATA_URL}${path}" >"${out}" 2>/dev/null &
    pid=$!
    while kill -0 "${pid}" 2>/dev/null; do
        sleep 1
        t=$((t + 1))
        if ((t % 10 == 0)); then info "  ожидание ответа движка: ${t} с"; fi
    done
    wait "${pid}" || rc=$?
    raw="$(cat -- "${out}")"
    MODEL_HTTP="${raw##*$'\n'}"
    MODEL_BODY="${raw%$'\n'*}"
    return "${rc}"
}

# Текст ошибки из ответа API (error.message), иначе — код HTTP
model_error() {
    local msg
    msg="$(jq -r '.error.message // empty' <<<"${MODEL_BODY}" 2>/dev/null || true)"
    printf '%s' "${msg:-HTTP ${MODEL_HTTP}}"
}

cmd_load() {
    local rc=0 err
    act "load" "POST ${STRATA_URL}/load: загрузка модели (таймаут 600 с)"
    rc=$?
    if ((rc != 0)); then return 0; fi
    info "загрузка модели (обычно около минуты)"
    model_post /load 600
    rc=$?
    if ((rc != 0)); then die "нет ответа от ${STRATA_URL}/load (таймаут 600 с или связь)" 1; fi
    if [[ "${MODEL_HTTP}" != "200" ]]; then
        err="$(model_error)"
        die "загрузка не удалась: ${err}" 1
    fi
    info "модель загружена"
}

cmd_unload() {
    local rc=0 err
    act "unload" "POST ${STRATA_URL}/unload?wait=1: выгрузка модели (таймаут 330 с)"
    rc=$?
    if ((rc != 0)); then return 0; fi
    info "выгрузка модели (ждёт текущий запрос, до 300 с)"
    model_post "/unload?wait=1" 330
    rc=$?
    if ((rc != 0)); then die "нет ответа от ${STRATA_URL}/unload (таймаут 330 с или связь)" 1; fi
    case "${MODEL_HTTP}" in
        200) info "модель выгружена" ;;
        409) die "модель занята запросом, повторите позже" 1 ;;
        *)
            err="$(model_error)"
            die "выгрузка не удалась: ${err}" 1
            ;;
    esac
}

###############################################################################
# КОМАНДЫ: выбор модели
###############################################################################
model_config() { printf '%s/%s/strata-%s.json' "${STRATA_MODELS_DIR}" "$1" "$1"; }

# Имена установленных моделей, по одному в строке
model_names() {
    local dir name cfg
    for dir in "${STRATA_MODELS_DIR}"/*/; do
        name="$(basename -- "${dir}")"
        cfg="$(model_config "${name}")"
        if [[ -f "${cfg}" ]]; then printf '%s\n' "${name}"; fi
    done
}

# Имя выбранной модели; пусто, если STRATA_CONFIG — не одна из установленных
model_active() {
    local names name cfg
    names="$(model_names)"
    while IFS= read -r name; do
        cfg="$(model_config "${name}")"
        if [[ "${cfg}" -ef "${STRATA_CONFIG}" ]]; then
            printf '%s' "${name}"
            return 0
        fi
    done <<<"${names}"
}

cmd_model_list() {
    local names name active cfg title mark
    names="$(model_names)"
    [[ -n "${names}" ]] || die "в ${STRATA_MODELS_DIR} нет моделей (ИМЯ/strata-ИМЯ.json)" 1
    active="$(model_active)"
    while IFS= read -r name; do
        cfg="$(model_config "${name}")"
        title="$(jq -r '.model_name // "?"' "${cfg}" 2>/dev/null || true)"
        mark=" "
        if [[ "${name}" == "${active}" ]]; then mark="*"; fi
        info "${mark} ${name} — ${title:-конфиг не читается}"
    done <<<"${names}"
}

# Чего не хватает модели с конфигом $1: строки «метка: путь»; пусто — всё на месте.
# Вызывать только в $(...): STRATA_CONFIG подменяется в подоболочке
model_missing() {
    local items label p
    STRATA_CONFIG="$1"
    items="$(jq -r -f "${JQ_DIR}/config_paths.jq" "${STRATA_CONFIG}")"
    while IFS=$'\t' read -r label p; do
        p="$(abs_path "${p}")"
        if [[ ! -e "${p}" ]]; then printf '%s: %s\n' "${label}" "${p:-не задан}"; fi
    done <<<"${items}"
}

# Атомарно направить ссылку STRATA_CONFIG_LINK на файл $1
model_link() {
    local dir tmp
    dir="$(dirname -- "${STRATA_CONFIG_LINK}")"
    tmp="$(mktemp -d -- "${dir}/.stratactl-link.XXXXXX")" || return 1
    if ln -s -- "$1" "${tmp}/link" && mv -Tf -- "${tmp}/link" "${STRATA_CONFIG_LINK}"; then
        rmdir -- "${tmp}"
        return 0
    fi
    rm -rf -- "${tmp}"
    return 1
}

# Перезапустить юнит и загрузить модель: при lazy_load ответ API ещё не значит, что движок работает
model_activate() {
    local rc err
    # Переключения подряд не должны упираться в StartLimitBurst юнита
    systemctl --user reset-failed "${STRATA_UNIT}" 2>/dev/null
    systemctl --user restart "${STRATA_UNIT}" || return 1
    wait_api
    rc=$?
    if ((rc != 0)); then return 1; fi
    info "загрузка модели (с диска — до нескольких минут)"
    model_post /load 600
    rc=$?
    if ((rc != 0)) || [[ "${MODEL_HTTP}" != "200" ]]; then
        err="$(model_error)"
        warn "модель не загрузилась: ${err}"
        return 1
    fi
}

cmd_model_use() {
    local name="${1:-}" cfg active missing state loaded old="" rc
    (($# == 1)) || die "использование: model use ИМЯ (список — stratactl model)" 2
    [[ "${name}" =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ ]] || die "недопустимое имя модели: «${name}»" 2
    cfg="$(model_config "${name}")"
    [[ -f "${cfg}" ]] || die "нет модели «${name}»: ${cfg} (список — stratactl model)" 2
    if [[ -e "${STRATA_CONFIG_LINK}" && ! -L "${STRATA_CONFIG_LINK}" ]]; then
        die "STRATA_CONFIG (${STRATA_CONFIG_LINK}) — обычный файл, а для выбора модели нужна ссылка" 1
    fi
    active="$(model_active)"
    if [[ "${name}" == "${active}" && -L "${STRATA_CONFIG_LINK}" ]]; then
        info "модель «${name}» уже выбрана"
        return 0
    fi
    jq empty "${cfg}" >/dev/null 2>&1 || die "конфиг ${cfg} — не корректный JSON" 1
    missing="$(model_missing "${cfg}")"
    [[ -z "${missing}" ]] || die "модели «${name}» не хватает файлов: ${missing//$'\n'/; }" 1

    state="$(unit_state)"
    act "model_use" "выбрать модель «${name}»: ${STRATA_CONFIG_LINK} → ${cfg}"
    rc=$?
    if ((rc != 0)); then
        if [[ "${state}" == "active" ]]; then
            act "model_restart" "дождаться текущего запроса, перезапустить ${STRATA_UNIT}, загрузить модель; при сбое — вернуть «${active:-прежнюю}»"
        fi
        return 0
    fi
    # Перезапуск оборвал бы текущий ответ: unload ждёт его, а занятая модель — отказ до переключения
    loaded="$(api_loaded)"
    if [[ "${state}" == "active" && "${loaded}" == "true" ]]; then cmd_unload; fi

    if [[ -L "${STRATA_CONFIG_LINK}" ]]; then old="${STRATA_CONFIG}"; fi
    model_link "${cfg}"
    rc=$?
    if ((rc != 0)); then die "не удалось обновить ссылку ${STRATA_CONFIG_LINK}" 1; fi
    STRATA_CONFIG="${cfg}"
    if [[ "${state}" != "active" ]]; then
        info "выбрана модель «${name}»; ${STRATA_UNIT} не запущен — начнёт с неё после stratactl start"
        return 0
    fi
    model_activate
    rc=$?
    if ((rc == 0)); then
        info "готово: работает модель «${name}»"
        return 0
    fi
    [[ -n "${old}" ]] || die "модель «${name}» не запустилась, прежней модели для отката нет" 1
    warn "возврат прежней модели: ${old}"
    model_link "${old}"
    rc=$?
    if ((rc != 0)); then die "не удалось вернуть ссылку ${STRATA_CONFIG_LINK} на ${old}" 1; fi
    STRATA_CONFIG="${old}"
    model_activate
    rc=$?
    if ((rc != 0)); then die "модель «${name}» не запустилась, прежняя тоже не отвечает: stratactl doctor" 1; fi
    die "модель «${name}» не запустилась; работает прежняя" 1
}

cmd_model() {
    local sub="${1:-list}"
    if (($# > 0)); then shift; fi
    case "${sub}" in
        list) cmd_model_list ;;
        use) cmd_model_use "$@" ;;
        *) die "использование: model [list] | model use ИМЯ" 2 ;;
    esac
}

###############################################################################
# КОМАНДЫ: проверка (doctor)
###############################################################################
doctor_check() {
    local ok="$1" text="$2"
    if [[ "${ok}" -eq 1 ]]; then
        info "  ✓ ${text}"
    else
        info "  ✗ ${text}"
        DOCTOR_PROBLEMS=$((DOCTOR_PROBLEMS + 1))
    fi
}

doctor_summary() {
    if ((DOCTOR_PROBLEMS > 0)); then
        info "Итог: проблем ${DOCTOR_PROBLEMS}"
        return 1
    fi
    info "Итог: всё в порядке"
    return 0
}

cmd_doctor() {
    local load en st port listen local_addrs bad ram_kib ram_h exe items label p
    local libs cg pid args foreign="" n_foreign=0 ver rc
    DOCTOR_PROBLEMS=0
    info "Проверка strata:"

    load="$(systemctl --user show -p LoadState --value "${STRATA_UNIT}" 2>/dev/null || true)"
    if [[ "${load}" == "loaded" ]]; then doctor_check 1 "юнит ${STRATA_UNIT} установлен"; else doctor_check 0 "юнит ${STRATA_UNIT} не установлен (${load:-?})"; fi
    en="$(unit_enabled)"
    if [[ "${en}" == "enabled" ]]; then doctor_check 1 "юнит включён (автозапуск)"; else doctor_check 0 "юнит не включён: ${en}"; fi
    st="$(unit_state)"
    if [[ "${st}" == "active" ]]; then doctor_check 1 "юнит активен"; else doctor_check 0 "юнит не активен: ${st}"; fi
    api_up 3
    rc=$?
    if ((rc == 0)); then doctor_check 1 "API отвечает (${STRATA_URL})"; else doctor_check 0 "API не отвечает (${STRATA_URL})"; fi

    if [[ ! -f "${STRATA_CONFIG}" ]] || ! jq empty "${STRATA_CONFIG}" >/dev/null 2>&1; then
        doctor_check 0 "конфиг нет или не JSON: ${STRATA_CONFIG}"
        doctor_summary
        return 1
    fi
    doctor_check 1 "конфиг — валидный JSON: ${STRATA_CONFIG}"
    if jq -e '(.args | type) == "array"' "${STRATA_CONFIG}" >/dev/null 2>&1; then
        doctor_check 1 "в конфиге есть .args"
    else
        doctor_check 0 "в конфиге нет .args"
    fi

    # Пути из конфига: исполняемые и данные; значения после флагов из .args
    items="$(jq -r -f "${JQ_DIR}/config_paths.jq" "${STRATA_CONFIG}")"
    exe="$(cfg_value '.exe // ""')"
    while IFS=$'\t' read -r label p; do
        if [[ -z "${p}" ]]; then
            doctor_check 0 "${label}: не задан в конфиге"
            continue
        fi
        p="$(abs_path "${p}")"
        if [[ -e "${p}" ]]; then
            doctor_check 1 "${label}: ${p}"
        else
            doctor_check 0 "нет ${label}: ${p}"
        fi
    done <<<"${items}"

    if [[ -n "${exe}" ]]; then
        exe="$(abs_path "${exe}")"
        if [[ -x "${exe}" ]]; then
            ver="$(timeout 20 "${exe}" --version 2>&1 | head -1 || true)"
            if timeout 20 "${exe}" --version >/dev/null 2>&1; then
                doctor_check 1 "exe --version запускается: ${ver}"
            else
                doctor_check 0 "exe --version не запускается: ${exe}"
            fi
            need_cmd ldd
            libs="$(ldd "${exe}" 2>&1 || true)"
            if [[ "${libs}" == *"not found"* ]]; then
                doctor_check 0 "ldd exe: есть библиотеки «not found» (ldd ${exe})"
            else
                doctor_check 1 "ldd exe: все библиотеки найдены"
            fi
        else
            doctor_check 0 "exe не исполняемый: ${exe}"
        fi
    fi

    if [[ -x "${STRATA_SRC}/.venv/bin/python" ]]; then
        doctor_check 1 "Python окружения: ${STRATA_SRC}/.venv/bin/python"
    else
        doctor_check 0 "нет ${STRATA_SRC}/.venv/bin/python"
    fi

    # Порт: слушать только 127.0.0.1 (или ::1)
    port="${STRATA_URL##*:}"
    if [[ "${port}" =~ ^[0-9]+$ ]] && command -v ss >/dev/null 2>&1; then
        listen="$(ss -ltnH "sport = :${port}" 2>/dev/null || true)"
        local_addrs="$(awk '{ print $4 }' <<<"${listen}")"
        bad="$(grep -v -E '^(127\.0\.0\.1|\[::1\]):' <<<"${local_addrs}" || true)"
        if [[ -z "${local_addrs}" ]]; then
            doctor_check 0 "порт ${port} не слушается"
        elif [[ -n "${bad}" ]]; then
            doctor_check 0 "порт ${port} слушается не только на 127.0.0.1: ${bad//$'\n'/, }"
        else
            doctor_check 1 "порт ${port} слушается только на 127.0.0.1"
        fi
    else
        doctor_check 0 "не удалось проверить порт ${port} (нужна ss и числовой порт в STRATA_URL)"
    fi

    ram_kib="$(mem_available_kib)"
    if [[ -n "${ram_kib}" ]] && ((ram_kib >= 2 * 1024 * 1024)); then
        ram_h="$(human_bytes "$((ram_kib * 1024))")"
        doctor_check 1 "свободной RAM ${ram_h} (не меньше 2 ГиБ)"
    else
        doctor_check 0 "свободной RAM меньше 2 ГиБ: закройте приложения или выгрузите модели"
    fi

    # Посторонние процессы движка: путь в ${STRATA_SRC}/, но не из cgroup юнита
    cg="$(unit_cgroup)"
    while read -r pid args; do
        if [[ "${args}" != "${STRATA_SRC}/"* ]]; then continue; fi
        pid_in_unit "${pid}" "${cg}"
        rc=$?
        if ((rc == 0)); then continue; fi
        foreign+="pid ${pid}: ${args:0:90}"$'\n'
        n_foreign=$((n_foreign + 1))
    done < <(ps -eo pid=,args= 2>/dev/null || true)
    if ((n_foreign == 0)); then
        doctor_check 1 "посторонних процессов strata нет"
    else
        doctor_check 0 "посторонних процессов strata: ${n_foreign} (не PID юнита):"
        printf '%s' "${foreign}" | sed 's/^/      /'
    fi

    doctor_summary
}

###############################################################################
# КОМАНДЫ: конфиг движка (запись с резервной копией, атомарно)
###############################################################################
# Фильтры jq — файлы в ${JQ_DIR} (set_arg.jq, unset_arg.jq, vision_on.jq, vision_off.jq);
# значения передаются через env (CFG_*), не подставляются в текст. Общие функции — lib.jq.

# Оставить CONFIG_BACKUP_KEEP самых новых копий ${STRATA_CONFIG}.bak-ГГГГММДД-ЧЧММСС
prune_config_backups() {
    local f i listing
    local -a found=() sorted=()
    shopt -s nullglob
    found=("${STRATA_CONFIG}".bak-*)
    shopt -u nullglob
    ((${#found[@]} > CONFIG_BACKUP_KEEP)) || return 0
    listing="$(printf '%s\n' "${found[@]}" | sort -r)"
    mapfile -t sorted <<<"${listing}"
    for ((i = CONFIG_BACKUP_KEEP; i < ${#sorted[@]}; i++)); do
        f="${sorted[i]}"
        rm -f -- "${f}" || warn "не удалось удалить старую резервную копию ${f}"
    done
}

# Запись нового содержимого конфига: diff в dry-run; иначе резервная копия и атомарная замена
cfg_commit() {
    local new="$1" desc="$2" cfg_dir bak target_tmp rc
    [[ "${CONFIG_BACKUP_KEEP}" =~ ^[0-9]+$ ]] || die "CONFIG_BACKUP_KEEP должен быть целым числом: «${CONFIG_BACKUP_KEEP}»" 2
    cfg_dir="$(dirname -- "${STRATA_CONFIG}")"
    if cmp -s -- "${STRATA_CONFIG}" "${new}"; then
        info "без изменений: ${desc}"
        return 0
    fi
    if [[ "${DRY_RUN}" -eq 1 ]]; then
        info "[dry-run] изменения конфига (${desc}):"
        diff -u --label "${STRATA_CONFIG} (сейчас)" --label "${STRATA_CONFIG} (после)" "${STRATA_CONFIG}" "${new}" || true
        act "config_write" "${desc}: ${STRATA_CONFIG} (резервная копия .bak-ГГГГММДД-ЧЧММСС)"
        return 0
    fi
    act "config_write" "${desc}: ${STRATA_CONFIG}"
    rc=$?
    if ((rc != 0)); then return 0; fi
    bak="${STRATA_CONFIG}.bak-$(date '+%Y%m%d-%H%M%S')"
    install -m 0600 -- "${STRATA_CONFIG}" "${bak}" || die "не удалось создать резервную копию ${bak}" 1
    prune_config_backups
    target_tmp="$(mktemp -- "${cfg_dir}/.stratactl-cfg.XXXXXX")" || die "не удалось создать временный файл в ${cfg_dir}" 1
    TMP_FILES+=("${target_tmp}")
    cp -- "${new}" "${target_tmp}"
    chmod --reference="${STRATA_CONFIG}" -- "${target_tmp}"
    mv -f -- "${target_tmp}" "${STRATA_CONFIG}"
    info "записано: ${desc}"
    info "резервная копия: ${bak}"
    info "изменения вступят после stratactl restart"
}

# Применить jq-фильтр (файл в ${JQ_DIR}) к конфигу: результат во временный файл, затем cfg_commit
cfg_apply() {
    local desc="$1" filter_file="$2" new
    new="$(mktemp -- "${TMPDIR:-/tmp}/stratactl-cfg.XXXXXX")"
    TMP_FILES+=("${new}")
    jq -L "${JQ_DIR}" -f "${filter_file}" "${STRATA_CONFIG}" >"${new}" || die "jq не смог применить правку (${desc})" 1
    cfg_commit "${new}" "${desc}"
}

cmd_set_arg() {
    local flag="${1:-}" val hasval=0
    (($# == 2)) || die "использование: config set-arg ФЛАГ ЗНАЧЕНИЕ (пустое значение — только флаг)" 2
    val="$2"
    [[ "${flag}" =~ ^--[a-z0-9-]+$ ]] || die "флаг должен быть вида --имя-с-дефисами: «${flag}»" 2
    [[ "${val}" != *$'\n'* ]] || die "значение не может содержать перевод строки" 2
    if [[ -n "${val}" ]]; then
        [[ "${val}" != --* ]] || die "значение не может начинаться с --" 2
        hasval=1
    fi
    cfg_require
    export CFG_FLAG="${flag}" CFG_VAL="${val}" CFG_HASVAL="${hasval}"
    cfg_apply "set-arg ${flag}${val:+ ${val}}" "${JQ_DIR}/set_arg.jq"
}

cmd_unset_arg() {
    local flag="${1:-}"
    (($# == 1)) || die "использование: config unset-arg ФЛАГ" 2
    [[ "${flag}" =~ ^--[a-z0-9-]+$ ]] || die "флаг должен быть вида --имя-с-дефисами: «${flag}»" 2
    cfg_require
    export CFG_FLAG="${flag}"
    cfg_apply "unset-arg ${flag}" "${JQ_DIR}/unset_arg.jq"
}

cmd_config_edit() {
    local before now tmp editor_cmd=()
    cfg_require
    if [[ "${DRY_RUN}" -eq 1 ]]; then
        act "config_edit" "открыть ${STRATA_CONFIG} в редакторе, проверить JSON и записать с резервной копией"
        return 0
    fi
    [[ -t 0 ]] || die "config edit требует терминал" 2
    read -r -a editor_cmd <<<"${EDITOR:-${VISUAL:-vi}}"
    before="$(sha256sum -- "${STRATA_CONFIG}" | awk '{ print $1 }')"
    tmp="$(mktemp -- "${TMPDIR:-/tmp}/stratactl-edit.XXXXXX.json")"
    cp -- "${STRATA_CONFIG}" "${tmp}"
    "${editor_cmd[@]}" "${tmp}" || die "редактор завершился с ошибкой; конфиг не изменён (копия: ${tmp})" 1
    if ! jq empty "${tmp}" >/dev/null 2>&1; then
        die "правка — не корректный JSON; конфиг не изменён (копия: ${tmp})" 1
    fi
    now="$(sha256sum -- "${STRATA_CONFIG}" | awk '{ print $1 }')"
    if [[ "${now}" != "${before}" ]]; then
        die "конфиг изменился за время правки; конфиг не изменён (правки: ${tmp})" 1
    fi
    cfg_commit "${tmp}" "config edit"
    rm -f -- "${tmp}"
}

cmd_config() {
    local sub="${1:-}"
    if (($# > 0)); then shift; fi
    case "${sub}" in
        show)
            cfg_require
            jq . "${STRATA_CONFIG}"
            ;;
        set-arg) cmd_set_arg "$@" ;;
        unset-arg) cmd_unset_arg "$@" ;;
        edit) cmd_config_edit ;;
        *) die "использование: config show | set-arg ФЛАГ ЗНАЧЕНИЕ | unset-arg ФЛАГ | edit" 2 ;;
    esac
}

cmd_vision() {
    local mode="${1:-}" has_sec
    (($# == 1)) || die "использование: vision on|off" 2
    cfg_require
    case "${mode}" in
        on)
            has_sec="$(cfg_value 'if has("vision") or has("vision_disabled") or has("nemochonk_vision") or has("nemochonk_vision_disabled") then "1" else "0" end')"
            if [[ "${has_sec}" != "1" ]]; then
                die "в конфиге нет секции vision (ни .vision, ни .nemochonk_vision, в том числе выключенных)" 1
            fi
            cfg_apply "vision on" "${JQ_DIR}/vision_on.jq"
            ;;
        off) cfg_apply "vision off" "${JQ_DIR}/vision_off.jq" ;;
        *) die "использование: vision on|off" 2 ;;
    esac
}

###############################################################################
# КОМАНДЫ: замер скорости
###############################################################################
cmd_bench() {
    local model out rc=0
    model="$(cfg_value '.model_name // ""')"
    [[ -n "${model}" ]] || die "в конфиге нет model_name" 1
    need_cmd python3 timeout
    if [[ "${DRY_RUN}" -eq 1 ]]; then
        act "bench" "замер ${model} через ${STRATA_URL} (таймаут ${BENCH_TIMEOUT_SECS} с)"
        return 0
    fi
    api_up 5
    rc=$?
    if ((rc != 0)); then die "API ${STRATA_URL} не отвечает; сначала stratactl start" 1; fi
    log_json "INFO" "bench" "${model}"
    out="$(timeout "${BENCH_TIMEOUT_SECS}" python3 -I "${SCRIPT_DIR}/strata_bench.py" --json "${STRATA_URL}" "${model}")" || rc=$?
    if ((rc != 0)); then
        die "замер не удался (код ${rc})" 1
    fi
    BENCH_LAST_CODE="$(jq -r '.code_tps' <<<"${out}")"
    BENCH_LAST_SUMMARY="$(jq -r '"код \(.code_tps * 10 | round / 10), текст \(.prose_tps * 10 | round / 10), длинный запрос \(.long_tps * 10 | round / 10) ток/с, первый токен \(.long_ttft_s * 10 | round / 10) с"' <<<"${out}")"
    info "Замер ${model}: ${BENCH_LAST_SUMMARY}"
    log_json "INFO" "bench_done" "${model}" "${BENCH_LAST_SUMMARY}"
}

###############################################################################
# КОМАНДЫ: обновление исходников и пересборка
###############################################################################
validate_ref() {
    local ref="$1"
    if [[ "${ref}" == "latest-tag" ]]; then return 0; fi
    if [[ "${ref}" =~ ^[A-Za-z0-9][A-Za-z0-9._-]{0,99}$ && "${ref}" != *..* ]]; then return 0; fi
    die "недопустимое --ref «${ref}»: тег (например v1.2.3), полный SHA коммита из 40 знаков или latest-tag" 2
}

# Последний релизный тег vX.Y.Z в origin: печатает «ТЕГ SHA_КОММИТА»
latest_release_tag() {
    local listing
    listing="$(git -C "${STRATA_SRC}" ls-remote --tags origin 'refs/tags/v*')" \
        || die "не удалось получить список тегов origin" 1
    awk '
        { sha = $1; ref = $2
          peeled = sub(/\^\{\}$/, "", ref)
          tag = ref; sub(/^refs\/tags\//, "", tag)
          if (tag !~ /^v[0-9]+\.[0-9]+\.[0-9]+$/) next
          if (peeled || !(tag in shas)) shas[tag] = sha }
        END { for (t in shas) print t, shas[t] }' <<<"${listing}" | sort -V -k1,1 | tail -n 1
}

# Что ставить: UPD_FETCH (что запрашивать у origin), UPD_SHA (ожидаемый коммит), UPD_LABEL
resolve_update_ref() {
    local ref="$1" line
    UPD_FETCH=""
    UPD_SHA=""
    UPD_LABEL=""
    if [[ "${ref}" == "latest-tag" ]]; then
        line="$(latest_release_tag)"
        [[ -n "${line}" ]] || die "в origin нет релизных тегов vX.Y.Z" 1
        UPD_FETCH="refs/tags/${line%% *}"
        UPD_SHA="${line##* }"
        UPD_LABEL="последний релизный тег ${line%% *}"
    elif [[ "${ref}" =~ ^[0-9a-f]{40}$ ]]; then
        UPD_FETCH="${ref}"
        UPD_SHA="${ref}"
        UPD_LABEL="коммит ${ref:0:7}"
    else
        line="$(git -C "${STRATA_SRC}" ls-remote --tags origin "refs/tags/${ref}" "refs/tags/${ref}^{}")" \
            || die "не удалось получить список тегов origin" 1
        # Аннотированный тег: коммит — в строке «тег^{}»
        UPD_SHA="$(T="refs/tags/${ref}" awk '
            $2 == ENVIRON["T"] "^{}" { p = $1 }
            $2 == ENVIRON["T"] && s == "" { s = $1 }
            END { print (p != "" ? p : s) }' <<<"${line}")"
        [[ -n "${UPD_SHA}" ]] || die "тега ${ref} нет в origin" 2
        UPD_FETCH="refs/tags/${ref}"
        UPD_LABEL="тег ${ref}"
    fi
    [[ "${UPD_SHA}" =~ ^[0-9a-f]{40}$ ]] || die "origin вернул некорректный SHA для ${UPD_LABEL}" 1
}

req_hash() {
    local f="${STRATA_SRC}/terminal/requirements.txt"
    if [[ -f "${f}" ]]; then
        sha256sum -- "${f}" | awk '{ print $1 }'
    fi
}

# Возврат исходников на прежний коммит (если обновление прервано до замены каталогов)
restore_source() {
    if [[ -n "${CUR_SHA}" ]] && ! git -C "${STRATA_SRC}" checkout --detach "${CUR_SHA}" >/dev/null 2>&1; then
        warn "не удалось вернуть исходники на ${CUR_SHA}: проверьте ${STRATA_SRC} вручную"
    fi
    if [[ "${DEPS_CHANGED}" -eq 1 ]]; then
        warn "Python-зависимости .venv не откатываются: при проблемах — .venv/bin/pip install -r terminal/requirements.txt"
    fi
}

# Сборка одной цели: cmake configure + build с процентами; аргументы cmake — после каталогов
build_target() {
    local src="$1" bin="$2" target="$3"
    shift 3
    cmake -S "${src}" -B "${bin}" "$@" >/dev/null || return 1
    cmake --build "${bin}" --target "${target}" -j "${BUILD_JOBS}" 2>&1 \
        | { grep --line-buffered -E '^\[ *[0-9]+%\]' || true; } \
        | awk '{ p = $1 " " $2; if (p != last) { print "  " p; last = p } }'
}

# Проверка собранного бинарника: запускается, библиотеки на месте
# Возвращает 1 (с предупреждением), если сборка не проходит проверку; сам не завершает скрипт
check_binary() {
    local bin="$1" libs
    if [[ ! -x "${bin}" ]]; then
        warn "нет исполняемого ${bin}"
        return 1
    fi
    if ! timeout 20 "${bin}" --version >/dev/null 2>&1; then
        warn "новая сборка не запускается: ${bin} --version"
        return 1
    fi
    libs="$(ldd "${bin}" 2>&1 || true)"
    if [[ "${libs}" == *"not found"* ]]; then
        warn "у новой сборки не найдены библиотеки: ldd ${bin}"
        return 1
    fi
}

# Замена каталогов: текущие → *.prev (старый .prev удаляется), *.new → рабочие.
# Вызывается в «if !», где set -e не действует: каждый шаг проверяется явно.
# Что реально переставлено, пишется в SWAP_MOVED / SWAP_INSTALLED для отката.
swap_dirs() {
    local name cur prev new
    SWAP_MOVED=""
    SWAP_INSTALLED=""
    for name in "${UPD_DIRS[@]}"; do
        cur="${STRATA_SRC}/${name}"
        prev="${cur}.prev"
        new="${cur}.new"
        rm -rf -- "${prev}" || return 1
        if [[ -e "${cur}" ]]; then
            mv -- "${cur}" "${prev}" || return 1
            SWAP_MOVED+=" ${name} "
        fi
        mv -- "${new}" "${cur}" || return 1
        SWAP_INSTALLED+=" ${name} "
    done
}

# Запуск юнита и ожидание API: код возврата — итог обоих шагов
start_and_wait() {
    systemctl --user start "${STRATA_UNIT}" || return 1
    wait_api
}

# Откат только того, что swap_dirs сделал: поставленные новые каталоги удаляются,
# переставленные *.prev возвращаются на место. Ошибки — предупреждением.
rollback_dirs() {
    local name cur prev
    for name in "${UPD_DIRS[@]}"; do
        cur="${STRATA_SRC}/${name}"
        prev="${cur}.prev"
        if [[ "${SWAP_INSTALLED}" == *" ${name} "* ]]; then
            rm -rf -- "${cur}" || warn "не удалось удалить новый каталог ${cur}"
        fi
        if [[ "${SWAP_MOVED}" == *" ${name} "* ]]; then
            mv -- "${prev}" "${cur}" || warn "не удалось вернуть ${prev} на место ${cur}"
        fi
    done
}

cmd_update() {
    local ref="${STRATA_REF:-latest-tag}" bench=0 force=0 before="" after_req="" before_req
    local engine_new vision_new ncx_new="" rc_engine rc_vision rc_ncx=0 rc
    while (($# > 0)); do
        case "$1" in
            --ref)
                (($# >= 2)) || die "--ref: нужен тег или SHA" 2
                ref="$2"
                shift
                ;;
            --bench) bench=1 ;;
            --force) force=1 ;;
            *) die "неизвестный параметр update: $1" 2 ;;
        esac
        shift
    done
    validate_ref "${ref}"
    need_cmd git cmake sha256sum
    [[ -d "${STRATA_SRC}/.git" ]] || die "нет исходников ${STRATA_SRC}" 2
    [[ -d "${STRATA_SRC}/engine" && -d "${STRATA_SRC}/terminal/tools/vision" ]] \
        || die "в ${STRATA_SRC} нет каталогов engine/ или terminal/tools/vision" 2
    local dirty
    dirty="$(git -C "${STRATA_SRC}" status --porcelain --untracked-files=no)"
    [[ -z "${dirty}" ]] || die "в ${STRATA_SRC} есть незакоммиченные изменения — обновление прервано" 1
    CUR_SHA="$(git -C "${STRATA_SRC}" rev-parse HEAD)"
    resolve_update_ref "${ref}"
    info "Установлено: ${CUR_SHA:0:7}; ставится ${UPD_LABEL}: ${UPD_SHA:0:7}"
    if [[ "${UPD_SHA}" == "${CUR_SHA}" && "${force}" -eq 0 ]]; then
        info "strata уже актуален (повторить сборку: --force)"
        return 0
    fi

    engine_new="${STRATA_SRC}/${ENGINE_BUILD_DIR}.new"
    vision_new="${STRATA_SRC}/${VISION_BUILD_DIR}.new"
    UPD_DIRS=("${ENGINE_BUILD_DIR}" "${VISION_BUILD_DIR}")
    # Сервер и движки — из одних исходников: собранный ncx обновляется вместе с ними
    if [[ -d "${STRATA_SRC}/${NCX_BUILD_DIR}" ]]; then
        UPD_DIRS+=("${NCX_BUILD_DIR}")
        ncx_new="${STRATA_SRC}/${NCX_BUILD_DIR}.new"
    fi
    if [[ "${DRY_RUN}" -eq 1 ]]; then
        act "fetch" "git fetch --depth 1 origin ${UPD_FETCH} и checkout ${UPD_SHA:0:7} (${UPD_LABEL})"
        act "deps" "pip install -r terminal/requirements.txt, если файл изменился"
        act "build" "cmake engine → ${engine_new} (target strata) и terminal/tools/vision → ${vision_new} (target strata-vision)${ncx_new:+, engine/src/nemochonk → ${ncx_new} (target ncx)}, CUDA sm_${CUDA_ARCH}; проверка --version и ldd"
        act "swap" "остановить ${STRATA_UNIT}; ${UPD_DIRS[*]} → *.prev (старый .prev удалить), *.new → рабочие; запустить и дождаться API; при сбое — откат"
        if ((bench == 1)); then
            act "bench" "замер до и после обновления"
        fi
        info "откат: каталоги *.prev (${UPD_DIRS[*]/%/.prev})"
        return 0
    fi

    if ((bench == 1)); then
        info "== Замер до обновления"
        cmd_bench
        before="${BENCH_LAST_CODE}"
    fi

    info "== [1/5] Получение исходников: ${UPD_LABEL}"
    before_req="$(req_hash)"
    log_json "INFO" "fetch" "${UPD_LABEL} ${UPD_SHA}"
    git -C "${STRATA_SRC}" fetch --depth 1 origin "${UPD_FETCH}" || die "git fetch не удался" 1
    git -C "${STRATA_SRC}" checkout --detach FETCH_HEAD || die "git checkout не удался" 1
    local got
    got="$(git -C "${STRATA_SRC}" rev-parse 'HEAD^{commit}')"
    if [[ "${got}" != "${UPD_SHA}" ]]; then
        restore_source
        die "получен коммит ${got}, а origin объявил ${UPD_SHA} — обновление прервано" 1
    fi

    info "== [2/5] Зависимости Python"
    after_req="$(req_hash)"
    if [[ "${before_req}" != "${after_req}" ]]; then
        [[ -x "${STRATA_SRC}/.venv/bin/pip" ]] || { restore_source; die "нет ${STRATA_SRC}/.venv/bin/pip" 1; }
        log_json "INFO" "deps" "pip install -r terminal/requirements.txt"
        DEPS_CHANGED=1
        if ! "${STRATA_SRC}/.venv/bin/pip" install -r "${STRATA_SRC}/terminal/requirements.txt"; then
            restore_source
            die "pip install не удался; исходники возвращены на ${CUR_SHA:0:7}" 1
        fi
    else
        info "  terminal/requirements.txt не изменился"
    fi

    info "== [3/5] Сборка движка и vision (прогресс — проценты cmake)"
    rm -rf -- "${engine_new}" "${vision_new}" ${ncx_new:+"${ncx_new}"}
    log_json "INFO" "build" "${UPD_SHA:0:7} sm_${CUDA_ARCH} -j${BUILD_JOBS}"
    build_target "${STRATA_SRC}/engine" "${engine_new}" strata \
        -DCMAKE_BUILD_TYPE=Release -DSTRATA_ENABLE_CUDA=ON -DSTRATA_NATIVE_EXPERTS=ON \
        -DSTRATA_BUILD_TESTS=OFF "-DCMAKE_CUDA_ARCHITECTURES=${CUDA_ARCH}" "-DSTRATA_GEOMETRY=${STRATA_GEOMETRY}"
    rc=$?
    if ((rc != 0)); then
        restore_source
        die "сборка движка не удалась; исходники возвращены на ${CUR_SHA:0:7}" 1
    fi
    build_target "${STRATA_SRC}/terminal/tools/vision" "${vision_new}" strata-vision -DSTRATA_PORTABLE=OFF
    rc=$?
    if ((rc != 0)); then
        restore_source
        die "сборка vision не удалась; исходники возвращены на ${CUR_SHA:0:7}" 1
    fi
    if [[ -n "${ncx_new}" ]]; then
        build_target "${STRATA_SRC}/engine/src/nemochonk" "${ncx_new}" ncx \
            -DCMAKE_BUILD_TYPE=Release "-DCMAKE_CUDA_ARCHITECTURES=${CUDA_ARCH}"
        rc=$?
        if ((rc != 0)); then
            restore_source
            die "сборка ncx не удалась; исходники возвращены на ${CUR_SHA:0:7}" 1
        fi
    fi
    # Все проверки выполняются всегда: предупреждения по каждому бинарнику выводятся сразу
    check_binary "${engine_new}/strata"
    rc_engine=$?
    check_binary "${vision_new}/bin/strata-vision"
    rc_vision=$?
    if [[ -n "${ncx_new}" ]]; then
        check_binary "${ncx_new}/ncx"
        rc_ncx=$?
    fi
    if ((rc_engine != 0 || rc_vision != 0 || rc_ncx != 0)); then
        restore_source
        rm -rf -- "${engine_new}" "${vision_new}" ${ncx_new:+"${ncx_new}"}
        die "новая сборка не прошла проверку; исходники возвращены на ${CUR_SHA:0:7}, *.new удалены" 1
    fi

    info "== [4/5] Остановка ${STRATA_UNIT}, замена каталогов"
    if ! systemctl --user stop "${STRATA_UNIT}"; then
        restore_source
        die "systemctl --user stop ${STRATA_UNIT} не выполнен; каталоги не тронуты" 1
    fi
    log_json "INFO" "swap" "${UPD_DIRS[*]}"
    swap_dirs
    rc=$?
    if ((rc != 0)); then
        rollback_dirs
        restore_source
        systemctl --user start "${STRATA_UNIT}" || true
        die "замена каталогов не удалась; прежняя версия возвращена" 1
    fi
    start_and_wait
    rc=$?
    if ((rc != 0)); then
        warn "новая версия не поднялась: откат к *.prev"
        rollback_dirs
        restore_source
        systemctl --user start "${STRATA_UNIT}" || true
        wait_api
        die "обновление откатано на прежнюю версию" 1
    fi
    info "== [5/5] Установлено: ${UPD_LABEL} (${UPD_SHA:0:7})"
    log_json "INFO" "updated" "${CUR_SHA:0:7} -> ${UPD_SHA:0:7}"

    if ((bench == 1)); then
        info "== Замер после обновления"
        cmd_bench
        info "Скорость кодовой генерации: было ${before:-?} → стало ${BENCH_LAST_CODE:-?} ток/с"
    fi
    info "откат: каталоги *.prev (${UPD_DIRS[*]/%/.prev})"
}

###############################################################################
# ИНТЕРАКТИВНОЕ МЕНЮ
###############################################################################
cmd_menu() {
    local choice a
    while true; do
        printf '\n'
        cmd_status
        cat <<'EOF'

stratactl — действия:
  1) запустить (start)        2) остановить (stop)        3) перезапустить (restart)
  4) логи юнита (-f)          5) логи движка (-f)         6) проверка (doctor)
  7) конфиг: показать         8) конфиг: изменить         9) vision on/off
 10) замер скорости          11) обновить движок         12) сменить модель
  0) выход
EOF
        read -r -p "Выбор: " choice || return 0
        case "${choice}" in
            1) cmd_service start ;;
            2) cmd_service stop ;;
            3) cmd_service restart ;;
            4) cmd_logs unit -f ;;
            5) cmd_logs engine -f ;;
            6) cmd_doctor ;;
            7) cmd_config show ;;
            8) cmd_config edit ;;
            9)
                read -r -p "vision (on|off): " a || return 0
                cmd_vision "${a}"
                ;;
            10) cmd_bench ;;
            11) cmd_update ;;
            12)
                cmd_model_list
                read -r -p "имя модели: " a || return 0
                cmd_model use "${a}"
                ;;
            0|q|exit) return 0 ;;
            *) info "нет такого пункта" ;;
        esac
        read -r -p "Enter — продолжить" _ || return 0
    done
}

usage() {
    cat <<EOF
Использование: ${SCRIPT_NAME} [-n|--dry-run] [--json] КОМАНДА [аргументы]

Без команды в терминале — интерактивное меню.

Статус:
  status [--json]              юнит, API, модель, движок, VRAM/RAM, версия, vision
Сервис и логи:
  start|stop|restart           systemctl --user; start/restart ждут API (HEALTH_TIMEOUT_SECS)
  load                         загрузить модель в движок (POST /load, около минуты)
  model [list]                 установленные модели (STRATA_MODELS_DIR), «*» — выбранная
  model use ИМЯ                сменить модель: проверка файлов, перезапуск, загрузка; при сбое — прежняя
  unload                       выгрузить модель (POST /unload?wait=1; занятая модель — отказ)
  logs [-f] [-n N]             журнал юнита (journalctl --user)
  logs engine [-f] [-n N]      файл лога движка из конфига
  doctor                       проверка юнита, API, конфига, путей, порта, RAM, процессов (код 1 — есть проблемы)
Конфиг движка (запись с резервной копией .bak-ГГГГММДД-ЧЧММСС; вступает после restart):
  config show                  печать конфига
  config set-arg ФЛАГ ЗНАЧЕНИЕ задать значение флага в .args (пустое значение — только флаг)
  config unset-arg ФЛАГ        удалить флаг и его значение из .args
  config edit                  правка в редакторе (переменная EDITOR) с проверкой JSON
  vision on|off                включить/выключить vision (секция .vision ↔ .vision_disabled, флаг --vision)
Замер и обновление:
  bench                        замер скорости генерации (strata_bench.py)
  update [--ref ТЕГ|SHA] [--bench] [--force]
                               git fetch, pip (если изменились зависимости), сборка engine и vision,
                               замена каталогов с откатом; без --ref — STRATA_REF (latest-tag)
Прочее:
  menu                         интерактивное меню
  help, -h                     эта справка

  -n, --dry-run   ничего не менять, напечатать план «[dry-run] будет: …»
  --json          машиночитаемый вывод (status)
Конфиг: conf/stratactl.conf (пример: conf/stratactl.conf.example)
EOF
}

###############################################################################
# ARGS
###############################################################################
# Короткие -n/-h — только до имени команды (у logs свой -n N);
# длинные --dry-run/--json допускаются в любом месте.
ARGS=()
while (($# > 0)); do
    case "$1" in
        --dry-run) DRY_RUN=1 ;;
        --json) JSON_OUT=1 ;;
        --help) usage; exit 0 ;;
        -n)
            if ((${#ARGS[@]} == 0)); then DRY_RUN=1; else ARGS+=("$1"); fi
            ;;
        -h)
            if ((${#ARGS[@]} == 0)); then usage; exit 0; else ARGS+=("$1"); fi
            ;;
        *) ARGS+=("$1") ;;
    esac
    shift
done
set -- ${ARGS[@]+"${ARGS[@]}"}
CMD="${1:-}"
if (($# > 0)); then shift; fi

###############################################################################
# MAIN
###############################################################################
need_cmd curl jq awk
# status вызывают окна и трей каждые несколько секунд — не логируем
case "${CMD}" in
    status|help|"") NO_LOG=1 ;;
    *) ;;
esac
log_json "INFO" "start" "stratactl ${CMD:-menu}" "$*"

rc=0
# Обработчики команд выполняются без set -e, как раньше при вызове в «||»: ошибки каждой
# проверки ловятся по коду возврата. set -e возвращается после диспетчера.
set +e
case "${CMD}" in
    "")
        if [[ -t 0 && -t 1 ]]; then cmd_menu; else cmd_status; fi
        rc=$?
        ;;
    status) cmd_status; rc=$? ;;
    start|stop|restart) cmd_service "${CMD}"; rc=$? ;;
    load) cmd_load; rc=$? ;;
    unload) cmd_unload; rc=$? ;;
    model) cmd_model "$@"; rc=$? ;;
    logs) cmd_logs "$@"; rc=$? ;;
    doctor) cmd_doctor; rc=$? ;;
    config) cmd_config "$@"; rc=$? ;;
    vision) cmd_vision "$@"; rc=$? ;;
    bench) cmd_bench; rc=$? ;;
    update) cmd_update "$@"; rc=$? ;;
    menu) cmd_menu; rc=$? ;;
    help) usage ;;
    *) usage >&2; die "неизвестная команда «${CMD}»" 2 ;;
esac
set -e

log_json "INFO" "done" "stratactl ${CMD:-menu}" "rc=${rc}"
cleanup_logs
# trap EXIT покрывает аварийные выходы (die); здесь очистка и при обычном завершении
cleanup_tmp
exit "${rc}"
