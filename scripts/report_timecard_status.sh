#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
LOG_DIR="$PROJECT_DIR/logs"
NOTIFY_LOG="$LOG_DIR/timecard_notify.jsonl"

TOOLCHAIN_PATHS="$HOME/ai-core/config/toolchain_paths.sh"
if [[ -r "$TOOLCHAIN_PATHS" ]]; then
  # launchd jobs run with a minimal PATH; keep the shared toolchain visible.
  # shellcheck source=/dev/null
  source "$TOOLCHAIN_PATHS"
fi

if [[ -z "${NODE_BIN:-}" || ! -x "${NODE_BIN:-}" ]]; then
  for candidate in "$HOME"/.nvm/versions/node/*/bin/node /opt/homebrew/bin/node /usr/local/bin/node; do
    if [[ -x "$candidate" ]]; then
      NODE_BIN="$candidate"
      export NODE_BIN
      break
    fi
  done
fi

if [[ -n "${NODE_BIN:-}" ]]; then
  PATH="$(dirname "$NODE_BIN"):$PATH"
  export PATH
fi

SOURCE="${TIMECARD_SOURCE:-104check}"
EVENT="${TIMECARD_EVENT:-manual}"
STATUS="${TIMECARD_STATUS:-failure}"
ISO_TIME="${TIMECARD_TIMESTAMP:-$(date -u +"%Y-%m-%dT%H:%M:%SZ")}"
DISPLAY_TIME="${TIMECARD_DISPLAY_TIME:-}"
REASON="${TIMECARD_REASON:-}"
DETAIL="${TIMECARD_DETAIL:-}"

if [[ -z "$DISPLAY_TIME" ]]; then
  DISPLAY_TIME="$(
    python3 - "$ISO_TIME" <<'PY'
import sys
from datetime import datetime
from zoneinfo import ZoneInfo

raw = sys.argv[1]
try:
    normalized = raw[:-1] + "+00:00" if raw.endswith("Z") else raw
    parsed = datetime.fromisoformat(normalized)
    if parsed.tzinfo is None:
        parsed = parsed.replace(tzinfo=ZoneInfo("Asia/Taipei"))
    local = parsed.astimezone(ZoneInfo("Asia/Taipei"))
    print(local.strftime("%Y-%m-%d %H:%M:%S Asia/Taipei"))
except Exception:
    print(raw)
PY
  )"
fi

DEFAULT_NEWCLAWD_DIR=""
if [[ -n "${HOME:-}" ]]; then
  DEFAULT_NEWCLAWD_DIR="$HOME/new clawd"
fi

NEWCLAWD_DIR="${NEWCLAWD_DIR:-$DEFAULT_NEWCLAWD_DIR}"
TIMECARD_REPORT_BIN="${TIMECARD_REPORT_BIN:-}"
if [[ -z "$TIMECARD_REPORT_BIN" && -n "$NEWCLAWD_DIR" ]]; then
  TIMECARD_REPORT_BIN="$NEWCLAWD_DIR/scripts/send_timecard_report.sh"
fi
TIMECARD_REPORT_TIMEOUT_SECONDS="${TIMECARD_REPORT_TIMEOUT_SECONDS:-30}"
if [[ ! "$TIMECARD_REPORT_TIMEOUT_SECONDS" =~ ^[1-9][0-9]*$ ]]; then
  TIMECARD_REPORT_TIMEOUT_SECONDS=30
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
  local notify_bin="${TIMECARD_LOCAL_NOTIFY_BIN:-/usr/bin/osascript}"
  if [[ -z "$message" ]]; then
    message="$DETAIL"
  fi
  if [[ -z "$message" ]]; then
    message="$STATUS"
  fi

  "$notify_bin" \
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

set +e
output="$(
  /usr/bin/python3 - "$TIMECARD_REPORT_TIMEOUT_SECONDS" "$TIMECARD_REPORT_BIN" \
    --source "$SOURCE" \
    --event "$EVENT" \
    --status "$STATUS" \
    --time "$DISPLAY_TIME" \
    --reason "$REASON" \
    --detail "$DETAIL" <<'PY'
import os
import signal
import subprocess
import sys

timeout_seconds = int(sys.argv[1])
command = sys.argv[2:]
process = subprocess.Popen(
    command,
    stdout=subprocess.PIPE,
    stderr=subprocess.STDOUT,
    text=True,
    start_new_session=True,
)
try:
    output, _ = process.communicate(timeout=timeout_seconds)
except subprocess.TimeoutExpired as exc:
    os.killpg(process.pid, signal.SIGTERM)
    try:
        output, _ = process.communicate(timeout=2)
    except subprocess.TimeoutExpired:
        os.killpg(process.pid, signal.SIGKILL)
        output, _ = process.communicate()
    if not output:
        output = exc.stdout or ""
    if isinstance(output, bytes):
        output = output.decode("utf-8", errors="replace")
    sys.stdout.write(output)
    sys.stdout.write(f"\nreport_timeout seconds={timeout_seconds}\n")
    raise SystemExit(124)

sys.stdout.write(output or "")
raise SystemExit(process.returncode)
PY
)"
report_exit="$?"
set -e

if [[ "$report_exit" -ne 0 ]]; then
  if [[ "$report_exit" -eq 124 ]]; then
    write_fallback_log "report_timeout" "$output"
  else
    write_fallback_log "report_failed" "$output"
  fi
  notify_local
  exit 0
fi

write_fallback_log "reported" "$output"
printf '%s\n' "$output"
