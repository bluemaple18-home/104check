#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
LOG_DIR="$PROJECT_DIR/logs"
STATE_PATH="$LOG_DIR/presence_state.json"
NATIVE_LOG="$LOG_DIR/native_ble.jsonl"
CAPACITY_GUARD_SCRIPT="${CAPACITY_GUARD_SCRIPT:-$PROJECT_DIR/scripts/cleanup_logs.sh}"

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

blocked_reason="$(
  if [[ -f "$STATE_PATH" ]]; then
    /usr/bin/python3 - "$STATE_PATH" "$TODAY" <<'PY'
import json
import sys

path, today = sys.argv[1:]
try:
    with open(path, encoding="utf-8") as handle:
        state = json.load(handle)
except Exception:
    raise SystemExit

if state.get("date") == today:
    event = "Leave"
    reason = state.get("automationBlockedReason")
    # 舊版只在非空時戳唯一相等時縮小 scope；無法推斷就保留全域阻擋。
    if reason in ("calendar_baseline_not_ready", "calendar_probe_error"):
        at = state.get("automationBlockedAt")
        arrive = isinstance(at, str) and bool(at) and at == state.get("lastArriveAttemptAt")
        leave = isinstance(at, str) and bool(at) and at == state.get("lastLeaveAttemptAt")
        if arrive != leave and arrive != (event == "Arrive"):
            reason = None
    if not reason:
        reason = state.get("automationBlocked" + event + "Reason")
    if not reason and state.get("punchOutcomeUnknownLeave") is True:
        reason = "punch_outcome_unknown"
    if not reason and state.get("didLeave") is True:
        reason = "already_completed"
    print(str(reason or ""))
PY
  fi
)"
if [[ -n "$blocked_reason" ]]; then
  printf 'leave_monitor_blocked reason=%s\n' "$blocked_reason"
  exit 0
fi

bash "$PROJECT_DIR/scripts/stop_mismatched_presence_monitor.sh" leave

pgrep_status=0
"${PRESENCE_PGREP_BIN:-/usr/bin/pgrep}" -x presence-native >/dev/null 2>&1 || pgrep_status=$?
if [[ "$pgrep_status" -eq 0 ]]; then
  printf 'leave_monitor_already_running target=%s\n' "$TARGET"
  exit 0
fi
if [[ "$pgrep_status" -ne 1 ]]; then
  printf 'pgrep_failed status=%s\n' "$pgrep_status" >&2
  exit "$pgrep_status"
fi

# 容量拒絕或感測失敗時，保留原 state 且不得啟動。
capacity_status=0
capacity_output="$(bash "$CAPACITY_GUARD_SCRIPT" 2>&1)" || capacity_status=$?
if [[ "$capacity_status" -ne 0 ]]; then
  printf 'leave_monitor_blocked capacity_guard status=%s detail=%s\n' "$capacity_status" "$capacity_output"
  exit "$capacity_status"
fi

NOW_ISO="$(date -u +"%Y-%m-%dT%H:%M:%SZ")"

# 下班偵測從 18:00 才啟動；保留既有狀態，只補上班完成標記。
/usr/bin/python3 - "$STATE_PATH" "$TODAY" "$NOW_ISO" <<'PY'
import json
import os
import sys

path, today, now_iso = sys.argv[1:]
state = {}
try:
    with open(path, encoding="utf-8") as handle:
        state = json.load(handle)
except Exception:
    pass

if state.get("date") != today:
    state = {"date": today, "didLeave": False}
state["didArrive"] = True
state["didLeave"] = bool(state.get("didLeave"))
state["lastSeenAt"] = now_iso

os.makedirs(os.path.dirname(path), exist_ok=True)
temporary = f"{path}.tmp"
with open(temporary, "w", encoding="utf-8") as handle:
    json.dump(state, handle, ensure_ascii=False)
    handle.write("\n")
os.replace(temporary, path)
PY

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
