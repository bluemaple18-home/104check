#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
LOG_DIR="$PROJECT_DIR/logs"
STATE_PATH="$LOG_DIR/presence_state.json"
NATIVE_LOG="$LOG_DIR/native_ble.jsonl"

TARGET="${TARGET_BEACON_NAME:-ExampleBeacon}"
ABSENCE_MINUTES="${ABSENCE_MINUTES:-10}"
CHECKOUT_START="${CHECKOUT_START:-18:00}"
RSSI_THRESHOLD="${RSSI_THRESHOLD:--60}"

mkdir -p "$LOG_DIR"

if /usr/bin/pgrep -fal "$PROJECT_DIR/PresenceNative.app/Contents/MacOS/presence-native --monitor" >/dev/null 2>&1; then
  printf 'leave_monitor_already_running target=%s\n' "$TARGET"
  exit 0
fi

TODAY="$(date +"%Y-%m-%d")"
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
  --leave-command "$PROJECT_DIR/scripts/punch_104_chrome.sh" \
  --absence-minutes "$ABSENCE_MINUTES" \
  --checkout-start "$CHECKOUT_START" \
  --present-rssi-threshold "$RSSI_THRESHOLD"

printf 'leave_monitor_started target=%s absence_minutes=%s checkout_start=%s rssi_threshold=%s\n' \
  "$TARGET" \
  "$ABSENCE_MINUTES" \
  "$CHECKOUT_START" \
  "$RSSI_THRESHOLD"
