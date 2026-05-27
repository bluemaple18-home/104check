#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
LOG_DIR="$PROJECT_DIR/logs"
RUN_LOG="$LOG_DIR/leave_monitor_launchd.log"
NATIVE_BIN="$PROJECT_DIR/PresenceNative.app/Contents/MacOS/presence-native"

mkdir -p "$LOG_DIR"

timestamp() {
  date +"%Y-%m-%dT%H:%M:%S%z"
}

log_line() {
  printf '%s %s\n' "$(timestamp)" "$1" | tee -a "$RUN_LOG"
}

if [[ ! -x "$NATIVE_BIN" ]]; then
  log_line "skip missing_native_bin=$NATIVE_BIN"
  exit 1
fi

if /usr/bin/pgrep -fal "$NATIVE_BIN --monitor" >/dev/null 2>&1; then
  log_line "skip already_running"
  exit 0
fi

log_line "start launchd_triggered_leave_monitor"
bash "$PROJECT_DIR/scripts/start_leave_monitor.sh" >>"$RUN_LOG" 2>&1
log_line "done launchd_triggered_leave_monitor"
