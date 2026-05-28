#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
LOG_DIR="$PROJECT_DIR/logs"
NOTIFY_LOG="$LOG_DIR/timecard_notify.jsonl"

SOURCE="${TIMECARD_SOURCE:-104check}"
EVENT="${TIMECARD_EVENT:-manual}"
STATUS="${TIMECARD_STATUS:-failure}"
ISO_TIME="${TIMECARD_TIMESTAMP:-$(date -u +"%Y-%m-%dT%H:%M:%SZ")}"
REASON="${TIMECARD_REASON:-}"
DETAIL="${TIMECARD_DETAIL:-}"

DEFAULT_NEWCLAWD_DIR=""
if [[ -n "${HOME:-}" ]]; then
  DEFAULT_NEWCLAWD_DIR="$HOME/new clawd"
fi

NEWCLAWD_DIR="${NEWCLAWD_DIR:-$DEFAULT_NEWCLAWD_DIR}"
TIMECARD_REPORT_BIN="${TIMECARD_REPORT_BIN:-}"
if [[ -z "$TIMECARD_REPORT_BIN" && -n "$NEWCLAWD_DIR" ]]; then
  TIMECARD_REPORT_BIN="$NEWCLAWD_DIR/scripts/send_timecard_report.sh"
fi

write_fallback_log() {
  local notify_status="$1"
  local output="$2"

  mkdir -p "$LOG_DIR"
  python3 - "$NOTIFY_LOG" "$SOURCE" "$EVENT" "$STATUS" "$ISO_TIME" "$REASON" "$DETAIL" "$notify_status" "$output" <<'PY'
import json
import sys

path, source, event, status, timestamp, reason, detail, notify_status, output = sys.argv[1:]
record = {
    "timestamp": timestamp,
    "source": source,
    "event": event,
    "status": status,
    "reason": reason,
    "detail": detail,
    "notify_status": notify_status,
    "output": output[-2000:],
}

with open(path, "a", encoding="utf-8") as file:
    file.write(json.dumps(record, ensure_ascii=False) + "\n")
PY
}

notify_local() {
  local title="104check ${EVENT} ${STATUS}"
  local message="${REASON:-$DETAIL}"
  if [[ -z "$message" ]]; then
    message="$DETAIL"
  fi
  if [[ -z "$message" ]]; then
    message="$STATUS"
  fi

  /usr/bin/osascript \
    -e 'display notification "'"${message//\"/\\\"}"'" with title "'"${title//\"/\\\"}"'"' \
    >/dev/null 2>&1 || true
}

if [[ "$STATUS" == "failure" && -z "$REASON" ]]; then
  REASON="script_error"
fi

if [[ -z "$TIMECARD_REPORT_BIN" || ! -x "$TIMECARD_REPORT_BIN" ]]; then
  write_fallback_log "missing_report_bin" "missing executable: ${TIMECARD_REPORT_BIN:-<unset>}"
  notify_local
  exit 0
fi

output=""
if ! output="$(
  "$TIMECARD_REPORT_BIN" \
    --source "$SOURCE" \
    --event "$EVENT" \
    --status "$STATUS" \
    --time "$ISO_TIME" \
    --reason "$REASON" \
    --detail "$DETAIL" \
    2>&1
)"; then
  write_fallback_log "report_failed" "$output"
  notify_local
  exit 0
fi

write_fallback_log "reported" "$output"
printf '%s\n' "$output"
