#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
LOG_DIR="$PROJECT_DIR/logs"
STATE_PATH="$LOG_DIR/presence_state.json"
NATIVE_LOG="$LOG_DIR/native_ble.jsonl"
TODAY="${TODAY:-$(date +"%Y-%m-%d")}"

TARGET="${TARGET_BEACON_NAME:-ExampleBeacon}"
RSSI_THRESHOLD="${RSSI_THRESHOLD:--60}"
ARRIVE_TIMEOUT_MINUTES="${ARRIVE_TIMEOUT_MINUTES:-180}"

mkdir -p "$LOG_DIR"

if skip_result="$(bash "$PROJECT_DIR/scripts/is_skip_date.sh" "$TODAY")"; then
  printf 'arrive_monitor_skipped %s\n' "$skip_result"
  exit 0
fi

if /usr/bin/pgrep -x presence-native >/dev/null 2>&1; then
  printf 'arrive_monitor_already_running target=%s\n' "$TARGET"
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

raise SystemExit(0 if state.get("date") == today and state.get("didArrive") is True else 1)
PY
then
  printf 'arrive_monitor_already_completed target=%s date=%s\n' "$TARGET" "$TODAY"
  exit 0
fi

open "$PROJECT_DIR/PresenceNative.app" --args \
  --monitor \
  --target "$TARGET" \
  --log "$NATIVE_LOG" \
  --state "$STATE_PATH" \
  --arrive-command "$PROJECT_DIR/scripts/punch_104_chrome.sh" \
  --present-rssi-threshold "$RSSI_THRESHOLD" \
  --stop-after-arrive \
  --monitor-timeout-minutes "$ARRIVE_TIMEOUT_MINUTES"

printf 'arrive_monitor_started target=%s rssi_threshold=%s timeout_minutes=%s\n' \
  "$TARGET" \
  "$RSSI_THRESHOLD" \
  "$ARRIVE_TIMEOUT_MINUTES"
