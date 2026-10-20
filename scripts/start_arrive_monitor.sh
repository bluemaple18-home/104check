#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
LOG_DIR="$PROJECT_DIR/logs"
STATE_PATH="$LOG_DIR/presence_state.json"
NATIVE_LOG="$LOG_DIR/native_ble.jsonl"
CAPACITY_GUARD_SCRIPT="${CAPACITY_GUARD_SCRIPT:-$PROJECT_DIR/scripts/cleanup_logs.sh}"
TODAY="${TODAY:-$(date +"%Y-%m-%d")}"
CURRENT_MINUTES="${CURRENT_MINUTES:-$((10#$(date +"%H") * 60 + 10#$(date +"%M")))}"

TARGET="${TARGET_BEACON_NAME:-ExampleBeacon}"
RSSI_THRESHOLD="${RSSI_THRESHOLD:--127}"
ARRIVE_START="${ARRIVE_START:-09:00}"
ARRIVE_CUTOFF="${ARRIVE_CUTOFF:-10:00}"

arrive_start_minutes=$((10#${ARRIVE_START%:*} * 60 + 10#${ARRIVE_START#*:}))
arrive_cutoff_minutes=$((10#${ARRIVE_CUTOFF%:*} * 60 + 10#${ARRIVE_CUTOFF#*:}))
remaining_arrive_minutes=$((arrive_cutoff_minutes - CURRENT_MINUTES))
if [[ -n "${ARRIVE_TIMEOUT_MINUTES:-}" && "$ARRIVE_TIMEOUT_MINUTES" -lt "$remaining_arrive_minutes" ]]; then
  effective_timeout_minutes="$ARRIVE_TIMEOUT_MINUTES"
else
  effective_timeout_minutes="$remaining_arrive_minutes"
fi

mkdir -p "$LOG_DIR"

if skip_result="$(bash "$PROJECT_DIR/scripts/is_skip_date.sh" "$TODAY")"; then
  printf 'arrive_monitor_skipped %s\n' "$skip_result"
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
    event = "Arrive"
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
    if not reason and state.get("punchOutcomeUnknownArrive") is True:
        reason = "punch_outcome_unknown"
    print(str(reason or ""))
PY
  fi
)"
if [[ -n "$blocked_reason" ]]; then
  printf 'arrive_monitor_blocked reason=%s\n' "$blocked_reason"
  exit 0
fi

if [[ "$CURRENT_MINUTES" -lt "$arrive_start_minutes" ]]; then
  printf 'arrive_monitor_skipped before_arrive_start current=%s start=%s\n' "$CURRENT_MINUTES" "$arrive_start_minutes"
  exit 0
fi

if [[ "$CURRENT_MINUTES" -ge "$arrive_cutoff_minutes" ]]; then
  printf 'arrive_monitor_skipped after_arrive_cutoff current=%s cutoff=%s\n' "$CURRENT_MINUTES" "$arrive_cutoff_minutes"
  exit 0
fi

bash "$PROJECT_DIR/scripts/stop_mismatched_presence_monitor.sh" arrive

pgrep_status=0
"${PRESENCE_PGREP_BIN:-/usr/bin/pgrep}" -x presence-native >/dev/null 2>&1 || pgrep_status=$?
if [[ "$pgrep_status" -eq 0 ]]; then
  printf 'arrive_monitor_already_running target=%s\n' "$TARGET"
  exit 0
fi
if [[ "$pgrep_status" -ne 1 ]]; then
  printf 'pgrep_failed status=%s\n' "$pgrep_status" >&2
  exit "$pgrep_status"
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

# 直接入口也必須通過容量檢查；感測失敗時不得啟動。
capacity_status=0
capacity_output="$(bash "$CAPACITY_GUARD_SCRIPT" 2>&1)" || capacity_status=$?
if [[ "$capacity_status" -ne 0 ]]; then
  printf 'arrive_monitor_blocked capacity_guard status=%s detail=%s\n' "$capacity_status" "$capacity_output"
  exit "$capacity_status"
fi

open "$PROJECT_DIR/PresenceNative.app" --args \
  --monitor \
  --target "$TARGET" \
  --log "$NATIVE_LOG" \
  --state "$STATE_PATH" \
  --arrive-command "$PROJECT_DIR/scripts/punch_104_chrome.sh" \
  --present-rssi-threshold "$RSSI_THRESHOLD" \
  --stop-after-arrive \
  --monitor-timeout-minutes "$effective_timeout_minutes"

printf 'arrive_monitor_started target=%s rssi_threshold=%s timeout_minutes=%s window=%s-%s\n' \
  "$TARGET" \
  "$RSSI_THRESHOLD" \
  "$effective_timeout_minutes" \
  "$ARRIVE_START" \
  "$ARRIVE_CUTOFF"
