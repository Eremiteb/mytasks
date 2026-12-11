#!/usr/bin/env bash

set -euo pipefail

###############################################################################
# SCRIPT ID / PATHS
###############################################################################
SCRIPT_NAME="$(basename -- "$0")"
SCRIPT_BASE="${SCRIPT_NAME%.*}"
SCRIPT_DIR=$(CDPATH='' cd -- "$(dirname -- "${BASH_SOURCE[0]}")" 2>/dev/null && pwd -P)

PROJECT_PATH="${SCRIPT_DIR}/music_downloader"
VENV_PATH="${PROJECT_PATH}/venv"
LOG_DIR="${MYTASKS_LOG_DIR:-${SCRIPT_DIR}/logs}"
TIMESTAMP="$(date '+%Y-%m-%d-%H-%M-%S')"
LOG_FILE="${LOG_DIR}/${SCRIPT_BASE}-${TIMESTAMP}.jsonl"
LOG_TEMPLATE_FILE="${SCRIPT_DIR}/conf/log_template.conf"
# Значения по умолчанию; conf/music_downloader.conf их переопределяет
CRON_LOG="${LOG_DIR}/cron_execution.log"
PYTHON_BIN="python3"
CONFIG_FILE="${SCRIPT_DIR}/conf/${SCRIPT_BASE}.conf"
MUSIC_DEDUP_ROOT=""
MUSIC_DEDUP_QUARANTINE=""
mkdir -p "${LOG_DIR}"

if [[ -r "${LOG_TEMPLATE_FILE}" ]]; then
    # shellcheck source=/dev/null
    source "${LOG_TEMPLATE_FILE}"
fi
if [[ -r "${CONFIG_FILE}" ]]; then
    # shellcheck source=/dev/null
    source "${CONFIG_FILE}"
fi
LOG_SCHEMA_VERSION="${LOG_SCHEMA_VERSION:-1.0}"
LOG_COMPAT_TARGETS="${LOG_COMPAT_TARGETS:-elk,opensearch,loki,graylog,splunk}"

###############################################################################
# HELPERS
###############################################################################
ts() { date '+%Y-%m-%dT%H:%M:%S%z'; }

# Экранирует строку для JSON: \ и ", перевод строки, \r, табуляция и прочие управляющие
# символы (<0x20) — имя файла с переводом строки не должно ломать JSONL (CWE-117).
json_escape() {
    local input="$1" output="" char="" code="" escaped="" index
    local bslash=$'\\'
    local special=$'[[:cntrl:]\\\\"]'
    if [[ ! "${input}" =~ ${special} ]]; then
        printf '%s' "${input}"
        return 0
    fi
    for ((index = 0; index < ${#input}; index++)); do
        char="${input:index:1}"
        case "${char}" in
            "${bslash}") output+="${bslash}${bslash}" ;;
            '"') output+='\"' ;;
            $'\n') output+='\n' ;;
            $'\r') output+='\r' ;;
            $'\t') output+='\t' ;;
            *)
                printf -v code '%d' "'${char}"
                if ((code < 32)); then
                    printf -v escaped '\\u%04x' "${code}"
                    output+="${escaped}"
                else
                    output+="${char}"
                fi
                ;;
        esac
    done
    printf '%s' "${output}"
}

log_json() {
    local level="$1"
    local event="$2"
    local msg="$3"
    local detail="${4:-}"
    local level_norm msg_esc detail_esc _ts
    level_norm="$(printf '%s' "${level}" | tr '[:upper:]' '[:lower:]')"
    msg_esc="$(json_escape "${msg}")"
    detail_esc="$(json_escape "${detail}")"
    _ts="$(ts)"
    printf '{"@timestamp":"%s","schema.version":"%s","compat.targets":"%s","log.level":"%s","message":"%s","event.action":"%s","service.name":"%s","script":"%s","event":"%s","level":"%s","msg":"%s","detail":"%s"}\n' \
        "${_ts}" "${LOG_SCHEMA_VERSION}" "${LOG_COMPAT_TARGETS}" "${level_norm}" "${msg_esc}" "${event}" "${SCRIPT_BASE}" "${SCRIPT_NAME}" "${event}" "${level_norm}" "${msg_esc}" "${detail_esc}" >> "${LOG_FILE}"
}

cleanup_logs() {
    local old_logs=()
    mapfile -t old_logs < <(
        { find "${LOG_DIR}" -maxdepth 1 -type f -name "${SCRIPT_BASE}-*.jsonl" -printf '%T@|%p\n' 2>/dev/null \
            | sort -nr \
            | awk -F'|' -v keep="${KEEP_LOGS:-10}" 'NR > keep { print $2 }'; } || true
    )
    if ((${#old_logs[@]} > 0)); then
        rm -f -- "${old_logs[@]}"
    fi
}

###############################################################################
# ARGS
###############################################################################
DRY_RUN=0
for arg in "$@"; do
    case "${arg}" in
        -n|--dry-run) DRY_RUN=1 ;;
        -h|--help)
            echo "Использование: ${SCRIPT_NAME} [-n|--dry-run]"
            echo "  -n, --dry-run  только показать план: загрузчик не запускается, сортировщик и поиск дубликатов выполняются с --dry-run"
            exit 0
            ;;
        *)
            echo "Неизвестный аргумент: ${arg}" >&2
            exit 2
            ;;
    esac
done

###############################################################################
# MAIN
###############################################################################
log_json "INFO" "start" "Запуск music_downloader"

if [[ ! -d "${PROJECT_PATH}" ]]; then
    log_json "ERROR" "project_missing" "Проект не найден" "${PROJECT_PATH}"
    cleanup_logs
    exit 1
fi

cd "${PROJECT_PATH}"
if [[ "${DRY_RUN}" -eq 1 ]]; then
    echo "[dry-run] будет: запуск загрузчика ${PYTHON_BIN} music_downloader.py в ${PROJECT_PATH}"
    log_json "INFO" "dry_downloader" "[dry-run] Был бы запущен загрузчик" "${PROJECT_PATH}"
    PYTHON_EXIT_CODE=0
else
    VENV_ACTIVE=0
    if [[ -f "${VENV_PATH}/bin/activate" ]]; then
        # shellcheck source=/dev/null
        source "${VENV_PATH}/bin/activate"
        VENV_ACTIVE=1
        log_json "INFO" "venv_activated" "Активировано виртуальное окружение" "${VENV_PATH}"
    fi

    set +e
    "${PYTHON_BIN}" music_downloader.py >> "${CRON_LOG}" 2>&1
    PYTHON_EXIT_CODE=$?
    set -e

    if [[ "${VENV_ACTIVE}" -eq 1 ]]; then
        deactivate
    fi
fi

# Код 2 — загрузчик остановился штатно: кончилось место в папке download_paths
# (или ошибка настроек, она уже записана в лог движка). Уже скачанное всё равно
# раскладываем, иначе файлы копятся в _cloud до первого запуска с кодом 0.
if [[ ${PYTHON_EXIT_CODE} -eq 2 ]]; then
    log_json "WARN" "downloader_stopped" "Загрузчик остановлен (лимит места или ошибка настроек, см. лог движка)" "rc=${PYTHON_EXIT_CODE}"
elif [[ ${PYTHON_EXIT_CODE} -ne 0 ]]; then
    log_json "ERROR" "downloader_failed" "Загрузчик завершился с ошибкой" "rc=${PYTHON_EXIT_CODE}"
fi

if [[ ${PYTHON_EXIT_CODE} -eq 0 || ${PYTHON_EXIT_CODE} -eq 2 ]]; then
    SPLIT_SCRIPT="${SCRIPT_DIR}/split_by_dash.sh"
    if [[ -f "${SPLIT_SCRIPT}" ]]; then
        log_json "INFO" "split_start" "Запуск сортировщика" "${SPLIT_SCRIPT}"
        if [[ "${DRY_RUN}" -eq 1 ]]; then
            echo "[dry-run] будет: запуск сортировщика (ниже — его план)"
            /bin/sh "${SPLIT_SCRIPT}" --dry-run || log_json "WARN" "split_failed" "Сортировщик завершился с ошибкой"
        else
            /bin/sh "${SPLIT_SCRIPT}" >> "${CRON_LOG}" 2>&1 || log_json "WARN" "split_failed" "Сортировщик завершился с ошибкой"
        fi
    else
        log_json "ERROR" "split_missing" "Сортировщик не найден" "${SPLIT_SCRIPT}"
    fi

    # Поиск дубликатов по всей библиотеке. Код выхода обёртки не меняется.
    if [[ -z "${MUSIC_DEDUP_ROOT}" || -z "${MUSIC_DEDUP_QUARANTINE}" ]]; then
        log_json "INFO" "dedup_disabled" "Поиск дубликатов выключен (MUSIC_DEDUP_ROOT/MUSIC_DEDUP_QUARANTINE не заданы)"
    else
        DEDUP_SCRIPT="${PROJECT_PATH}/music_dedup.py"
        if [[ -x "${VENV_PATH}/bin/python" ]]; then
            DEDUP_PY="${VENV_PATH}/bin/python"
        else
            DEDUP_PY="${PYTHON_BIN}"
        fi
        if [[ ! -f "${DEDUP_SCRIPT}" ]]; then
            log_json "ERROR" "dedup_missing" "Скрипт поиска дубликатов не найден" "${DEDUP_SCRIPT}"
        else
            log_json "INFO" "dedup_start" "Поиск дубликатов в библиотеке" "${MUSIC_DEDUP_ROOT}"
            DEDUP_CMD=("${DEDUP_PY}" "${DEDUP_SCRIPT}" --root "${MUSIC_DEDUP_ROOT}" --quarantine "${MUSIC_DEDUP_QUARANTINE}")
            DEDUP_RC=0
            if [[ "${DRY_RUN}" -eq 1 ]]; then
                echo "[dry-run] будет: поиск дубликатов (ниже — его план)"
                DEDUP_CMD+=(--dry-run)
                "${DEDUP_CMD[@]}" || DEDUP_RC=$?
            else
                "${DEDUP_CMD[@]}" >> "${CRON_LOG}" 2>&1 || DEDUP_RC=$?
            fi
            if [[ ${DEDUP_RC} -ne 0 ]]; then
                log_json "WARN" "dedup_failed" "Поиск дубликатов завершился с ошибкой" "rc=${DEDUP_RC}"
            fi
        fi
    fi
fi

log_json "INFO" "done" "Завершение работы" "rc=${PYTHON_EXIT_CODE}"
cleanup_logs
exit "${PYTHON_EXIT_CODE}"