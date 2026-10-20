#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
LOG_DIR="$PROJECT_DIR/logs"
STATE_PATH="$LOG_DIR/presence_state.json"
RUN_LOG="$LOG_DIR/workday_guard.log"
TODAY="${TODAY:-$(date +"%Y-%m-%d")}"
CURRENT_MINUTES="${CURRENT_MINUTES:-$((10#$(date +"%H") * 60 + 10#$(date +"%M")))}"
ARRIVE_START="${ARRIVE_START:-09:00}"
ARRIVE_CUTOFF="${ARRIVE_CUTOFF:-10:00}"
CHECKOUT_START="${CHECKOUT_START:-18:00}"
PRESENCE_PGREP_BIN="${PRESENCE_PGREP_BIN:-/usr/bin/pgrep}"
PRESENCE_PKILL_BIN="${PRESENCE_PKILL_BIN:-/usr/bin/pkill}"
CAPACITY_GUARD_SCRIPT="${CAPACITY_GUARD_SCRIPT:-$PROJECT_DIR/scripts/cleanup_logs.sh}"

arrive_hour="${ARRIVE_START%:*}"
arrive_minute="${ARRIVE_START#*:}"
arrive_start_minutes=$((10#$arrive_hour * 60 + 10#$arrive_minute))

arrive_cutoff_hour="${ARRIVE_CUTOFF%:*}"
arrive_cutoff_minute="${ARRIVE_CUTOFF#*:}"
arrive_cutoff_minutes=$((10#$arrive_cutoff_hour * 60 + 10#$arrive_cutoff_minute))

checkout_hour="${CHECKOUT_START%:*}"
checkout_minute="${CHECKOUT_START#*:}"
checkout_start_minutes=$((10#$checkout_hour * 60 + 10#$checkout_minute))

mkdir -p "$LOG_DIR"

timestamp() {
  date +"%Y-%m-%dT%H:%M:%S%z"
}

log_line() {
  printf '%s %s\n' "$(timestamp)" "$1" >>"$RUN_LOG"
}

weekday="${WEEKDAY:-$(date +"%u")}"
if [[ "$weekday" -ge 6 ]]; then
  log_line "skip weekend"
  exit 0
fi

if skip_result="$(bash "$PROJECT_DIR/scripts/is_skip_date.sh" "$TODAY")"; then
  if "$PRESENCE_PGREP_BIN" -x presence-native >/dev/null 2>&1; then
    "$PRESENCE_PKILL_BIN" -x presence-native
    log_line "stop active_monitor $skip_result"
  fi
  log_line "skip $skip_result"
  exit 0
fi

if [[ "$CURRENT_MINUTES" -lt "$checkout_start_minutes" ]]; then
  expected_monitor_mode="arrive"
else
  expected_monitor_mode="leave"
fi
stale_cleanup="$(
  PRESENCE_PGREP_BIN="$PRESENCE_PGREP_BIN" \
  PRESENCE_KILL_BIN="${PRESENCE_KILL_BIN:-/bin/kill}" \
  PRESENCE_PS_BIN="${PRESENCE_PS_BIN:-/bin/ps}" \
    bash "$PROJECT_DIR/scripts/stop_mismatched_presence_monitor.sh" "$expected_monitor_mode"
)"
[[ -z "$stale_cleanup" ]] || log_line "$stale_cleanup"

capacity_status=0
pgrep_status=0
"$PRESENCE_PGREP_BIN" -x presence-native >/dev/null 2>&1 || pgrep_status=$?
if [[ "$pgrep_status" -ne 0 && "$pgrep_status" -ne 1 ]]; then
  log_line "pgrep_failed status=$pgrep_status"
  exit "$pgrep_status"
fi
if [[ "$pgrep_status" -eq 0 ]]; then
  capacity_output="$(bash "$CAPACITY_GUARD_SCRIPT" 2>&1)" || capacity_status=$?
  if [[ "$capacity_status" -ne 0 ]]; then
    capacity_detail="$(printf '%s\n' "$capacity_output" | tail -n 1)"
    "$PRESENCE_PKILL_BIN" -x presence-native
    log_line "stop active_monitor capacity_guard status=$capacity_status detail=$capacity_detail"
    exit 0
  fi
  log_line "skip monitor_already_running capacity_guard=pass"
  exit 0
fi

capacity_output="$(bash "$CAPACITY_GUARD_SCRIPT" --delete 2>&1)" || capacity_status=$?
if [[ "$capacity_status" -ne 0 ]]; then
  capacity_detail="$(printf '%s\n' "$capacity_output" | tail -n 1)"
  log_line "skip capacity_guard status=$capacity_status detail=$capacity_detail"
  exit 0
fi

if [[ "$CURRENT_MINUTES" -lt "$arrive_start_minutes" ]]; then
  log_line "skip before_arrive_start current=$CURRENT_MINUTES start=$arrive_start_minutes"
  exit 0
fi

state_summary="$(
  if [[ -f "$STATE_PATH" ]]; then
    /usr/bin/python3 - "$STATE_PATH" "$TODAY" "$CURRENT_MINUTES" "$checkout_start_minutes" <<'PY' || true
import json
import sys

path, today, current_minutes, checkout_minutes = sys.argv[1:]
try:
    with open(path, "r", encoding="utf-8") as fh:
        state = json.load(fh)
except Exception:
    print("missing false false -")
    raise SystemExit(0)

if state.get("date") != today:
    print("stale false false -")
else:
    event = "Arrive" if int(current_minutes) < int(checkout_minutes) else "Leave"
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
    unknown_field = "punchOutcomeUnknown" + event
    if not reason and state.get(unknown_field) is True:
        reason = "punch_outcome_unknown"
    print(
        "today",
        str(state.get("didArrive") is True).lower(),
        str(state.get("didLeave") is True).lower(),
        str(reason or "-"),
    )
PY
  else
    printf 'missing false false -\n'
  fi
)"

read -r state_date did_arrive did_leave blocked_reason <<<"$state_summary"

if [[ "$blocked_reason" != "-" ]]; then
  log_line "skip automation_blocked reason=$blocked_reason"
  exit 0
fi

if [[ "$did_leave" == "true" ]]; then
  log_line "skip already_completed"
  exit 0
fi

if [[ "$CURRENT_MINUTES" -lt "$checkout_start_minutes" ]]; then
  if [[ "$CURRENT_MINUTES" -ge "$arrive_cutoff_minutes" ]]; then
    log_line "skip after_arrive_cutoff before_checkout current=$CURRENT_MINUTES cutoff=$arrive_cutoff_minutes"
    exit 0
  fi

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
