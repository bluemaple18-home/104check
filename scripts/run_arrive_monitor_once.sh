#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
LOG_DIR="$PROJECT_DIR/logs"
RUN_LOG="$LOG_DIR/arrive_monitor_launchd.log"
NATIVE_BIN="$PROJECT_DIR/PresenceNative.app/Contents/MacOS/presence-native"
TODAY="${TODAY:-$(date +"%Y-%m-%d")}"

mkdir -p "$LOG_DIR"

timestamp() {
  date +"%Y-%m-%dT%H:%M:%S%z"
}

log_line() {
  printf '%s %s\n' "$(timestamp)" "$1" | tee -a "$RUN_LOG"
}

if skip_result="$(bash "$PROJECT_DIR/scripts/is_skip_date.sh" "$TODAY")"; then
  log_line "skip $skip_result"
  exit 0
fi

if [[ ! -x "$NATIVE_BIN" ]]; then
  log_line "skip missing_native_bin=$NATIVE_BIN"
  exit 1
fi

stale_cleanup="$(bash "$PROJECT_DIR/scripts/stop_mismatched_presence_monitor.sh" arrive)"
[[ -z "$stale_cleanup" ]] || log_line "$stale_cleanup"

pgrep_status=0
"${PRESENCE_PGREP_BIN:-/usr/bin/pgrep}" -x presence-native >/dev/null 2>&1 || pgrep_status=$?
if [[ "$pgrep_status" -eq 0 ]]; then
  log_line "skip already_running"
  exit 0
fi
if [[ "$pgrep_status" -ne 1 ]]; then
  log_line "pgrep_failed status=$pgrep_status"
  exit "$pgrep_status"
fi

log_line "start launchd_triggered_arrive_monitor"
bash "$PROJECT_DIR/scripts/start_arrive_monitor.sh" >>"$RUN_LOG" 2>&1
log_line "done launchd_triggered_arrive_monitor"
