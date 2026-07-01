#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
LOG_DIR="$PROJECT_DIR/logs"
STATE_PATH="$LOG_DIR/presence_state.json"
RUN_LOG="$LOG_DIR/workday_guard.log"
TODAY="${TODAY:-$(date +"%Y-%m-%d")}"
CURRENT_MINUTES=$((10#$(date +"%H") * 60 + 10#$(date +"%M")))
ARRIVE_START="${ARRIVE_START:-09:15}"
CHECKOUT_START="${CHECKOUT_START:-18:00}"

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

if skip_result="$(bash "$PROJECT_DIR/scripts/is_skip_date.sh" "$TODAY")"; then
  log_line "skip $skip_result"
  exit 0
fi

arrive_hour="${ARRIVE_START%:*}"
arrive_minute="${ARRIVE_START#*:}"
arrive_start_minutes=$((10#$arrive_hour * 60 + 10#$arrive_minute))

checkout_hour="${CHECKOUT_START%:*}"
checkout_minute="${CHECKOUT_START#*:}"
checkout_start_minutes=$((10#$checkout_hour * 60 + 10#$checkout_minute))

if [[ "$CURRENT_MINUTES" -lt "$arrive_start_minutes" ]]; then
  log_line "skip before_arrive_start current=$CURRENT_MINUTES start=$arrive_start_minutes"
  exit 0
fi

state_summary="$(
  if [[ -f "$STATE_PATH" ]]; then
    /usr/bin/python3 - "$STATE_PATH" "$TODAY" <<'PY' || true
import json
import sys

path, today = sys.argv[1], sys.argv[2]
try:
    with open(path, "r", encoding="utf-8") as fh:
        state = json.load(fh)
except Exception:
    print("missing false false")
    raise SystemExit(0)

if state.get("date") != today:
    print("stale false false")
else:
    print("today", str(state.get("didArrive") is True).lower(), str(state.get("didLeave") is True).lower())
PY
  else
    printf 'missing false false\n'
  fi
)"

read -r state_date did_arrive did_leave <<<"$state_summary"

if [[ "$did_leave" == "true" ]]; then
  log_line "skip already_completed"
  exit 0
fi

if /usr/bin/pgrep -x presence-native >/dev/null 2>&1; then
  log_line "skip monitor_already_running"
  exit 0
fi

if [[ "$CURRENT_MINUTES" -lt "$checkout_start_minutes" ]]; then
  if [[ "$did_arrive" == "true" ]]; then
    log_line "skip arrive_already_completed before_checkout state=$state_date"
    exit 0
  fi

  log_line "start ensure_arrive_monitor"
  bash "$PROJECT_DIR/scripts/start_arrive_monitor.sh" >>"$RUN_LOG" 2>&1
  exit 0
fi

log_line "start ensure_leave_monitor"
bash "$PROJECT_DIR/scripts/start_leave_monitor.sh" >>"$RUN_LOG" 2>&1
