#!/usr/bin/env bash
set -euo pipefail

###############################################################################
# SCRIPT ID / PATHS
###############################################################################
SCRIPT_NAME="$(basename -- "$0")"
SCRIPT_BASE="${SCRIPT_NAME%.*}"
SCRIPT_DIR=$(CDPATH='' cd -- "$(dirname -- "${BASH_SOURCE[0]}")" 2>/dev/null && pwd -P)
LOG_DIR="${MYTASKS_LOG_DIR:-${SCRIPT_DIR}/logs}"
TIMESTAMP="$(date '+%Y-%m-%d-%H-%M-%S')"
LOG_FILE="${LOG_DIR}/${SCRIPT_BASE}-${TIMESTAMP}.jsonl"
LOG_TEMPLATE_FILE="${SCRIPT_DIR}/conf/log_template.conf"
CONF_FILE="${SCRIPT_DIR}/conf/${SCRIPT_BASE}.conf"
mkdir -p "${LOG_DIR}"

if [[ -r "${LOG_TEMPLATE_FILE}" ]]; then
  # shellcheck source=/dev/null
  source "${LOG_TEMPLATE_FILE}"
fi
LOG_SCHEMA_VERSION="${LOG_SCHEMA_VERSION:-1.0}"
LOG_COMPAT_TARGETS="${LOG_COMPAT_TARGETS:-elk,opensearch,loki,graylog,splunk}"

###############################################################################
# CONFIG (значения по умолчанию; переопределяются в conf/install_agent_skills.conf)
###############################################################################
# local — это устройство, остальное — имена из ~/.ssh/config или адреса (ssh по ключу).
HOSTS=(local)
SSH_OPTS=(-o BatchMode=yes -o ConnectTimeout=10)
SKILLS_SRC_DIR="${SCRIPT_DIR}/agent-skills"
KEEP_LOGS=10
if [[ -r "${CONF_FILE}" ]]; then
  # shellcheck source=/dev/null
  source "${CONF_FILE}"
fi

###############################################################################
# HELPERS
###############################################################################
ts() { date '+%Y-%m-%dT%H:%M:%S%z'; }

# Экранирование строки для JSON: \ и ", \t, \n, прочие управляющие символы
# (в т.ч. CR) — \u00XX; иначе табуляция или перевод строки в имени файла
# дают невалидную строку JSONL. Замена циклом, а не gsub: обратная косая
# черта в строке замены gsub трактуется по-разному в gawk и mawk.
json_escape() {
  printf '%s' "${1-}" | awk 'BEGIN { ORS = ""; for (i = 1; i < 32; i++) code[sprintf("%c", i)] = i }
    {
      out = ""; s = $0
      while (match(s, /[\\"\001-\037]/)) {
        c = substr(s, RSTART, 1)
        if (c == "\\") e = "\\\\"
        else if (c == "\"") e = "\\\""
        else if (c == "\t") e = "\\t"
        else e = sprintf("\\u%04x", code[c])
        out = out substr(s, 1, RSTART - 1) e
        s = substr(s, RSTART + 1)
      }
      if (NR > 1) print "\\n"
      print out s
    }'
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
      | awk -F'|' -v keep="${KEEP_LOGS}" 'NR > keep { print $2 }'; } || true
  )
  if ((${#old_logs[@]} > 0)); then
    rm -f -- "${old_logs[@]}"
  fi
}

usage() {
  cat <<USAGE
Usage:
  ${SCRIPT_NAME} --dry-run [HOST...]
  ${SCRIPT_NAME} --apply   [HOST...]

Доставляет индекс ai-md (AI.md, skills.md, projects.md, common/*.md, agents/*.md) и навыки model-routing, best-practices, infosec, music-library-merge и trim-ai-docs для Claude Code,
Codex и Gemini CLI на этом устройстве (local) и на удалённых хостах по ssh.
Навыки mytasks-change, pc-diagnostics и strata-models — только на этом устройстве (local).
Подключает нативные хуки проверки плана и напоминания: Claude Code
(PreToolUse/UserPromptSubmit), Codex (PreToolUse/UserPromptSubmit) и Gemini CLI
(BeforeTool/BeforeAgent). Файлы AGENTS.md, CLAUDE.md и GEMINI.md не меняет.
Для Codex новый хук требует просмотра и доверия в интерфейсе /hooks.
Хосты — из HOSTS в conf/${SCRIPT_BASE}.conf либо аргументами.

Options:
  --dry-run, -n  показать, что будет записано (на хостах только чтение)
  --apply        записать файлы
USAGE
  exit 1
}

# Файл источника в base64 одной строкой.
encode_file() {
  local file="${SKILLS_SRC_DIR}/$1"
  [[ -r "${file}" ]] || { echo "Error: нет файла ${file}" >&2; exit 1; }
  base64 -w0 < "${file}"
}

# Файл индекса ai-md в base64 одной строкой (путь относительно ai-md/).
encode_ai_doc() {
  local file="${SCRIPT_DIR}/ai-md/$1"
  [[ -r "${file}" ]] || { echo "Error: нет файла ${file}" >&2; exit 1; }
  base64 -w0 < "${file}"
}

# Сценарий, который выполняется на целевом устройстве (stdin у bash -s).
build_payload() {
  local dry="$1" ai_doc doc_skills doc_projects doc_claude doc_codex doc_gemini
  local doc_work doc_code doc_access
  local claude_skill agents_skill plan_guard remind
  local bp_skill infosec_skill infosec_ref mlm_skill change_skill pc_skill trim_skill trim_measure trim_split strata_skill strata_share
  ai_doc="$(encode_ai_doc AI.md)"
  doc_skills="$(encode_ai_doc skills.md)"
  doc_projects="$(encode_ai_doc projects.md)"
  doc_work="$(encode_ai_doc common/work.md)"
  doc_code="$(encode_ai_doc common/code.md)"
  doc_access="$(encode_ai_doc common/access.md)"
  doc_claude="$(encode_ai_doc agents/claude.md)"
  doc_codex="$(encode_ai_doc agents/codex.md)"
  doc_gemini="$(encode_ai_doc agents/gemini.md)"
  claude_skill="$(encode_file model-routing/claude.SKILL.md)"
  agents_skill="$(encode_file model-routing/agents.SKILL.md)"
  plan_guard="$(encode_file model-routing/plan-guard.py)"
  remind="$(encode_file model-routing/remind.py)"
  bp_skill="$(encode_file best-practices/SKILL.md)"
  infosec_skill="$(encode_file infosec/SKILL.md)"
  infosec_ref="$(encode_file infosec/reference.md)"
  mlm_skill="$(encode_file music-library-merge/SKILL.md)"
  change_skill="$(encode_file mytasks-change/SKILL.md)"
  pc_skill="$(encode_file pc-diagnostics/SKILL.md)"
  trim_skill="$(encode_file trim-ai-docs/SKILL.md)"
  trim_measure="$(encode_file trim-ai-docs/measure.py)"
  trim_split="$(encode_file trim-ai-docs/split_md.py)"
  strata_skill="$(encode_file strata-models/SKILL.md)"
  strata_share="$(encode_file strata-models/share_blocks.py)"
  printf 'DRY=%s\nAI_DOC=%s\nDOC_SKILLS=%s\nDOC_PROJECTS=%s\nDOC_CLAUDE=%s\nDOC_CODEX=%s\nDOC_GEMINI=%s\nCLAUDE_SKILL=%s\nAGENTS_SKILL=%s\nPLAN_GUARD=%s\nREMIND=%s\nBP_SKILL=%s\nINFOSEC_SKILL=%s\nINFOSEC_REF=%s\nMLM_SKILL=%s\nCHANGE_SKILL=%s\nPC_SKILL=%s\nTRIM_SKILL=%s\nTRIM_MEASURE=%s\nTRIM_SPLIT=%s\nDOC_WORK=%s\nDOC_CODE=%s\nDOC_ACCESS=%s\nSTRATA_SKILL=%s\nSTRATA_SHARE=%s\n' \
    "${dry}" "${ai_doc}" "${doc_skills}" "${doc_projects}" "${doc_claude}" "${doc_codex}" "${doc_gemini}" \
    "${claude_skill}" "${agents_skill}" "${plan_guard}" "${remind}" \
    "${bp_skill}" "${infosec_skill}" "${infosec_ref}" "${mlm_skill}" \
    "${change_skill}" "${pc_skill}" "${trim_skill}" "${trim_measure}" "${trim_split}" \
    "${doc_work}" "${doc_code}" "${doc_access}" "${strata_skill}" "${strata_share}"
  cat <<'PAYLOAD'
set -euo pipefail
put() {
  local dest="$1" b64="$2" tmp parent
  if [ -f "${dest}" ] && printf '%s' "${b64}" | base64 -d | cmp -s - "${dest}"; then
    echo "[ok] актуален: ${dest}"; return 0
  fi
  if [ "$DRY" -eq 1 ]; then echo "[dry-run] будет: записать ${dest}"; return 0; fi
  parent="$(dirname "${dest}")" || return 1
  mkdir -p "${parent}" || return 1
  tmp="$(mktemp "${dest}.tmp.XXXXXX")" || return 1
  if ! printf '%s' "${b64}" | base64 -d > "${tmp}" || ! mv -f -- "${tmp}" "${dest}"; then
    rm -f -- "${tmp}"
    echo "[ошибка] не удалось записать ${dest}" >&2
    return 1
  fi
  echo "[готово] записан: ${dest}"
}
# JSON-хук платформы: одна запись на событие, без дублей (метка в command).
# Другие настройки не трогаются, перед записью создаётся .bak-model-routing.
# Тайм-аут — в единицах платформы: секунды Claude/Codex, миллисекунды Gemini.
# Аргументы: файл, событие, matcher, команда, метка, тайм-аут, statusMessage.
hook() {
  local settings="$1" event="$2" matcher="$3" command="$4" marker="$5" timeout="$6" status="$7"
  if ! command -v python3 >/dev/null 2>&1; then
    echo "[ошибка] нет python3: хуки не подключены" >&2; return 1
  fi
  python3 -I - "$settings" "$event" "$matcher" "$command" "$marker" "$timeout" "$status" "$DRY" <<'PY'
import json, os, shutil, sys, tempfile

path, event, matcher, command, marker, timeout, status, dry = sys.argv[1:9]
dry = dry == "1"
entry = {"type": "command", "command": command, "timeout": int(timeout)}
if status:
    entry["statusMessage"] = status
want = {"hooks": [entry]}
if matcher:
    want = {"matcher": matcher, "hooks": [entry]}
try:
    with open(path, encoding="utf-8") as f:
        data = json.load(f)
except FileNotFoundError:
    data = {}
except ValueError:
    print(f"[ошибка] {path}: неверный JSON, хук {event} не подключён", file=sys.stderr)
    sys.exit(1)
pre = data.setdefault("hooks", {}).setdefault(event, [])
idx = [i for i, e in enumerate(pre)
       if any(marker in str(h.get("command", "")) for h in e.get("hooks", []))]
if len(idx) == 1 and pre[idx[0]] == want:
    print(f"[ok] хук {event} подключён: {path}")
    sys.exit(0)
if dry:
    print(f"[dry-run] будет: подключить хук {event} в {path}")
    sys.exit(0)
pos = idx[0] if idx else len(pre)
for i in reversed(idx):
    del pre[i]
pre.insert(pos, want)
if os.path.exists(path):
    shutil.copy2(path, path + ".bak-model-routing")
os.makedirs(os.path.dirname(path), exist_ok=True)
fd, tmp = tempfile.mkstemp(prefix=".model-routing-", dir=os.path.dirname(path))
try:
    with os.fdopen(fd, "w", encoding="utf-8") as f:
        json.dump(data, f, ensure_ascii=False, indent=2)
        f.write("\n")
    os.replace(tmp, path)
finally:
    if os.path.exists(tmp):
        os.unlink(tmp)
print(f"[готово] подключён хук {event}: {path}")
PY
}
# Навыки best-practices, infosec, music-library-merge и trim-ai-docs — одинаковые для Claude Code и для ~/.agents (Codex, Gemini)
skills_common() {
  local base="$1"
  put "${base}/best-practices/SKILL.md" "$BP_SKILL"
  put "${base}/infosec/SKILL.md" "$INFOSEC_SKILL"
  put "${base}/infosec/reference.md" "$INFOSEC_REF"
  put "${base}/music-library-merge/SKILL.md" "$MLM_SKILL"
  put "${base}/trim-ai-docs/SKILL.md" "$TRIM_SKILL"
  put "${base}/trim-ai-docs/measure.py" "$TRIM_MEASURE"
  put "${base}/trim-ai-docs/split_md.py" "$TRIM_SPLIT"
  # Навыки рабочей машины на удалённых хостах не нужны
  if [ "$LOCAL" -eq 1 ]; then
    put "${base}/mytasks-change/SKILL.md" "$CHANGE_SKILL"
    put "${base}/pc-diagnostics/SKILL.md" "$PC_SKILL"
    put "${base}/strata-models/SKILL.md" "$STRATA_SKILL"
    put "${base}/strata-models/share_blocks.py" "$STRATA_SHARE"
  fi
}
found=0
if [ -d "$HOME/.claude" ]; then
  found=1
  put "$HOME/.claude/skills/model-routing/SKILL.md" "$CLAUDE_SKILL"
  put "$HOME/.claude/skills/model-routing/remind.py" "$REMIND"
  skills_common "$HOME/.claude/skills"
  put "$HOME/.claude/hooks/model-routing-plan-guard.py" "$PLAN_GUARD"
  hook "$HOME/.claude/settings.json" PreToolUse mcp__ccd_turn__update_plan \
    "python3 -I ${HOME}/.claude/hooks/model-routing-plan-guard.py" model-routing-plan-guard 10 \
    "Проверка меток модели в плане"
  hook "$HOME/.claude/settings.json" UserPromptSubmit "" \
    "python3 -I ~/.claude/skills/model-routing/remind.py claude" model-routing/remind.py 5 ""
fi
if [ -d "$HOME/.codex" ] || [ -d "$HOME/.gemini" ] || [ -d "$HOME/.agents" ]; then
  found=1
  put "$HOME/.agents/skills/model-routing/SKILL.md" "$AGENTS_SKILL"
  skills_common "$HOME/.agents/skills"
fi
if [ -d "$HOME/.codex" ]; then
  put "$HOME/.codex/hooks/model-routing-plan-guard.py" "$PLAN_GUARD"
  put "$HOME/.codex/hooks/model-routing-remind.py" "$REMIND"
  hook "$HOME/.codex/hooks.json" PreToolUse update_plan \
    "python3 -I ${HOME}/.codex/hooks/model-routing-plan-guard.py" model-routing-plan-guard 10 \
    "Проверка меток модели в плане"
  hook "$HOME/.codex/hooks.json" UserPromptSubmit "" \
    "python3 -I ${HOME}/.codex/hooks/model-routing-remind.py codex" model-routing-remind 5 ""
fi
if [ -d "$HOME/.gemini" ]; then
  put "$HOME/.gemini/hooks/model-routing-plan-guard.py" "$PLAN_GUARD"
  put "$HOME/.gemini/hooks/model-routing-remind.py" "$REMIND"
  hook "$HOME/.gemini/settings.json" BeforeTool write_todos \
    "python3 -I ${HOME}/.gemini/hooks/model-routing-plan-guard.py" model-routing-plan-guard 10000 ""
  hook "$HOME/.gemini/settings.json" BeforeAgent "" \
    "python3 -I ${HOME}/.gemini/hooks/model-routing-remind.py gemini" model-routing-remind 5000 ""
fi
if [ "$found" -eq 1 ]; then
  # Индекс — последним: он ссылается на остальные файлы
  put "$HOME/.config/ai-context/common/work.md" "$DOC_WORK"
  put "$HOME/.config/ai-context/common/code.md" "$DOC_CODE"
  put "$HOME/.config/ai-context/common/access.md" "$DOC_ACCESS"
  put "$HOME/.config/ai-context/skills.md" "$DOC_SKILLS"
  put "$HOME/.config/ai-context/projects.md" "$DOC_PROJECTS"
  put "$HOME/.config/ai-context/agents/claude.md" "$DOC_CLAUDE"
  put "$HOME/.config/ai-context/agents/codex.md" "$DOC_CODEX"
  put "$HOME/.config/ai-context/agents/gemini.md" "$DOC_GEMINI"
  put "$HOME/.config/ai-context/AI.md" "$AI_DOC"
fi
if [ "$found" -eq 0 ]; then echo "[пропуск] нет ~/.claude, ~/.codex, ~/.gemini, ~/.agents"; fi
PAYLOAD
}

# Выполняет сценарий на хосте; вывод сценария — в консоль и лог.
run_host() {
  local host="$1" payload="$2" out line rc=0
  if [[ "${host}" == "local" ]]; then
    out="$(bash -s 2>&1 <<<"LOCAL=1"$'\n'"${payload}")" || rc=$?
  else
    out="$(ssh "${SSH_OPTS[@]}" -- "${host}" bash -s 2>&1 <<<"LOCAL=0"$'\n'"${payload}")" || rc=$?
  fi
  while IFS= read -r line; do
    echo "  ${line}"
    log_json INFO "install_${host}" "${line}" "${host}"
  done <<<"${out}"
  return "${rc}"
}

###############################################################################
# ARGS
###############################################################################
(($# >= 1)) || usage
MODE="$1"
shift
case "${MODE}" in
  --dry-run | -n) DRY=1 ;;
  --apply) DRY=0 ;;
  *) usage ;;
esac
if (($# > 0)); then
  HOSTS=("$@")
fi

###############################################################################
# MAIN
###############################################################################
payload="$(build_payload "${DRY}")"
failed=0
rc=0
for host in "${HOSTS[@]}"; do
  echo "== ${host} =="
  set +e
  run_host "${host}" "${payload}"
  rc=$?
  set -e
  if ((rc != 0)); then
    log_json ERROR "install_host_failed" "ошибка на ${host}, код ${rc}" "${host}"
    failed=$((failed + 1))
  fi
done
cleanup_logs
if ((failed > 0)); then
  log_json ERROR "install_failed" "хостов с ошибкой: ${failed}"
  exit 1
fi
log_json INFO "install_done" "хостов обработано: ${#HOSTS[@]}" "dry_run=${DRY}"
