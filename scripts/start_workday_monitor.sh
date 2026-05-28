#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
LOG_DIR="$PROJECT_DIR/logs"
STATE_PATH="$LOG_DIR/presence_state.json"
NATIVE_LOG="$LOG_DIR/native_ble.jsonl"
TODAY="$(date +"%Y-%m-%d")"

TARGET="${TARGET_BEACON_NAME:-ExampleBeacon}"
RSSI_THRESHOLD="${RSSI_THRESHOLD:--60}"
ABSENCE_MINUTES="${ABSENCE_MINUTES:-20}"
CHECKOUT_START="${CHECKOUT_START:-18:00}"
WORKDAY_TIMEOUT_MINUTES="${WORKDAY_TIMEOUT_MINUTES:-900}"

mkdir -p "$LOG_DIR"

if /usr/bin/pgrep -x presence-native >/dev/null 2>&1; then
  printf 'workday_monitor_already_running target=%s\n' "$TARGET"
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
  printf 'workday_monitor_already_completed target=%s date=%s\n' "$TARGET" "$TODAY"
  exit 0
fi

open "$PROJECT_DIR/PresenceNative.app" --args \
  --monitor \
  --target "$TARGET" \
  --log "$NATIVE_LOG" \
  --state "$STATE_PATH" \
  --arrive-command "$PROJECT_DIR/scripts/punch_104_chrome.sh" \
  --leave-command "$PROJECT_DIR/scripts/punch_104_chrome.sh" \
  --absence-minutes "$ABSENCE_MINUTES" \
  --checkout-start "$CHECKOUT_START" \
  --present-rssi-threshold "$RSSI_THRESHOLD" \
  --stop-after-leave \
  --monitor-timeout-minutes "$WORKDAY_TIMEOUT_MINUTES"

printf 'workday_monitor_started target=%s absence_minutes=%s checkout_start=%s rssi_threshold=%s timeout_minutes=%s\n' \
  "$TARGET" \
  "$ABSENCE_MINUTES" \
  "$CHECKOUT_START" \
  "$RSSI_THRESHOLD" \
  "$WORKDAY_TIMEOUT_MINUTES"
