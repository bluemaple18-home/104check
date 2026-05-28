#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
LOG_DIR="$PROJECT_DIR/logs"
STATE_PATH="$LOG_DIR/presence_state.json"
RUN_LOG="$LOG_DIR/workday_guard.log"
TODAY="$(date +"%Y-%m-%d")"
CURRENT_MINUTES=$((10#$(date +"%H") * 60 + 10#$(date +"%M")))
ARRIVE_START="${ARRIVE_START:-09:15}"

mkdir -p "$LOG_DIR"

timestamp() {
  date +"%Y-%m-%dT%H:%M:%S%z"
}

log_line() {
  printf '%s %s\n' "$(timestamp)" "$1" >>"$RUN_LOG"
}

weekday="$(date +"%u")"
if [[ "$weekday" -ge 6 ]]; then
  log_line "skip weekend"
  exit 0
fi

arrive_hour="${ARRIVE_START%:*}"
arrive_minute="${ARRIVE_START#*:}"
arrive_start_minutes=$((10#$arrive_hour * 60 + 10#$arrive_minute))

if [[ "$CURRENT_MINUTES" -lt "$arrive_start_minutes" ]]; then
  log_line "skip before_arrive_start current=$CURRENT_MINUTES start=$arrive_start_minutes"
  exit 0
fi

if /usr/bin/pgrep -x presence-native >/dev/null 2>&1; then
  log_line "skip monitor_already_running"
  exit 0
fi

if [[ -f "$STATE_PATH" ]] && /usr/bin/python3 - "$STATE_PATH" "$TODAY" <<'PY'
import json
import sys

path, today = sys.argv[1], sys.argv[2]
try:
    with open(path, "r", encoding="utf-8") as fh:
        state = json.load(fh)
except Exception:
    raise SystemExit(1)

raise SystemExit(0 if state.get("date") == today and state.get("didLeave") is True else 1)
PY
then
  log_line "skip already_completed"
  exit 0
fi

log_line "start ensure_workday_monitor"
bash "$PROJECT_DIR/scripts/start_workday_monitor.sh" >>"$RUN_LOG" 2>&1
