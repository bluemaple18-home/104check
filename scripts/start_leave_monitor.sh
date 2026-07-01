#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
LOG_DIR="$PROJECT_DIR/logs"
STATE_PATH="$LOG_DIR/presence_state.json"
NATIVE_LOG="$LOG_DIR/native_ble.jsonl"

TARGET="${TARGET_BEACON_NAME:-ExampleBeacon}"
ABSENCE_MINUTES="${ABSENCE_MINUTES:-5}"
CHECKOUT_START="${CHECKOUT_START:-18:00}"
RSSI_THRESHOLD="${RSSI_THRESHOLD:--60}"
LEAVE_TIMEOUT_MINUTES="${LEAVE_TIMEOUT_MINUTES:-900}"
LEAVE_COMMAND="${LEAVE_COMMAND:-$PROJECT_DIR/scripts/punch_104_chrome.sh}"

mkdir -p "$LOG_DIR"

TODAY="${TODAY:-$(date +"%Y-%m-%d")}"
if skip_result="$(bash "$PROJECT_DIR/scripts/is_skip_date.sh" "$TODAY")"; then
  printf 'leave_monitor_skipped %s\n' "$skip_result"
  exit 0
fi

if /usr/bin/pgrep -x presence-native >/dev/null 2>&1; then
  printf 'leave_monitor_already_running target=%s\n' "$TARGET"
  exit 0
fi

NOW_ISO="$(date -u +"%Y-%m-%dT%H:%M:%SZ")"

# 下班偵測從 18:00 才啟動；先標記今天已完成上班，避免 monitor 重新觸發 arrive。
printf '{"date":"%s","didArrive":true,"didLeave":false,"lastSeenAt":"%s"}\n' \
  "$TODAY" \
  "$NOW_ISO" > "$STATE_PATH"

open "$PROJECT_DIR/PresenceNative.app" --args \
  --monitor \
  --target "$TARGET" \
  --log "$NATIVE_LOG" \
  --state "$STATE_PATH" \
  --leave-command "$LEAVE_COMMAND" \
  --absence-minutes "$ABSENCE_MINUTES" \
  --checkout-start "$CHECKOUT_START" \
  --present-rssi-threshold "$RSSI_THRESHOLD" \
  --stop-after-leave \
  --monitor-timeout-minutes "$LEAVE_TIMEOUT_MINUTES"

printf 'leave_monitor_started target=%s absence_minutes=%s checkout_start=%s rssi_threshold=%s timeout_minutes=%s\n' \
  "$TARGET" \
  "$ABSENCE_MINUTES" \
  "$CHECKOUT_START" \
  "$RSSI_THRESHOLD" \
  "$LEAVE_TIMEOUT_MINUTES"
