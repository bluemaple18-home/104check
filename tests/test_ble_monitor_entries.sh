#!/usr/bin/env bash
# 僅執行暫存專案副本；所有系統與外部出口皆替換為 mock。
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
mkdir -p "$TMP/scripts" "$TMP/logs" "$TMP/bin"
cp "$ROOT/scripts/timecard_block.py" "$TMP/scripts/"
cp "$ROOT"/scripts/{start_arrive_monitor,start_leave_monitor,ensure_workday_monitor,stop_mismatched_presence_monitor}.sh "$TMP/scripts/"
printf '#!/bin/bash\nexit 1\n' > "$TMP/scripts/is_skip_date.sh"
printf '#!/bin/bash\nexit 0\n' > "$TMP/scripts/cleanup_logs.sh"
printf '#!/bin/bash\nprintf "%%s\\n" "$*" >> "$CALLS"\n' > "$TMP/bin/open"
printf '#!/bin/bash\nexit 1\n' > "$TMP/bin/pgrep"
printf '#!/bin/bash\nprintf "unexpected kill\\n" >> "$CALLS"\nexit 99\n' > "$TMP/bin/pkill"
chmod +x "$TMP/bin/"*
export PATH="$TMP/bin:$PATH" CALLS="$TMP/calls" TODAY=2026-10-13 WEEKDAY=2
export PRESENCE_PGREP_BIN="$TMP/bin/pgrep" PRESENCE_PKILL_BIN="$TMP/bin/pkill"
export CAPACITY_GUARD_SCRIPT="$TMP/scripts/cleanup_logs.sh"
failures=0
for key in punchOutcomeUnknownArrive punchOutcomeUnknownLeave; do
  for scenario in start_arrive_monitor:572:Arrive start_leave_monitor:1150:Leave ensure_workday_monitor:572:Arrive ensure_workday_monitor:1150:Leave; do
    IFS=: read -r entry minutes event <<< "$scenario"
    printf '{"date":"2026-10-13","didArrive":false,"didLeave":false,"%s":true}\n' "$key" > "$TMP/logs/presence_state.json"
    cp "$TMP/logs/presence_state.json" "$TMP/before.json"
    : > "$CALLS"; : > "$TMP/logs/workday_guard.log"
    CURRENT_MINUTES="$minutes" bash "$TMP/scripts/$entry.sh" > "$TMP/output"
    if [[ "$key" == "punchOutcomeUnknown$event" ]]; then
      if [[ -s "$CALLS" ]] || ! cmp -s "$TMP/before.json" "$TMP/logs/presence_state.json" || ! cat "$TMP/output" "$TMP/logs/workday_guard.log" | grep -q 'blocked'; then
        printf 'FAIL %s %s：同事件 unknown 必須阻擋且不改 state\n' "$entry" "$key"
        failures=$((failures+1))
      fi
    elif [[ "$(wc -l < "$CALLS" | tr -d ' ')" != 1 ]]; then
      printf 'FAIL %s %s：跨事件 unknown 必須允許 %s 啟動\n' "$entry" "$key" "$event"
      failures=$((failures+1))
    fi
    /usr/bin/python3 - "$TMP/logs/presence_state.json" "$key" <<'PY_STATE'
import json, sys
assert json.load(open(sys.argv[1]))[sys.argv[2]] is True
PY_STATE
  done
done
# 下班時段邊界：18:00、19:09 不啟動；19:10 起保留五分鐘離場參數。
for minutes in 1080 1149 1150 1151; do
  printf '{"date":"2026-10-13","didArrive":true,"didLeave":false}\n' > "$TMP/logs/presence_state.json"
  cp "$TMP/logs/presence_state.json" "$TMP/before.json"
  : > "$CALLS"
  CURRENT_MINUTES="$minutes" bash "$TMP/scripts/ensure_workday_monitor.sh" > "$TMP/output"
  if [[ "$minutes" -lt 1150 ]]; then
    [[ ! -s "$CALLS" ]]
    cmp -s "$TMP/before.json" "$TMP/logs/presence_state.json"
  else
    [[ "$(wc -l < "$CALLS" | tr -d ' ')" == 1 ]]
    grep -q -- '--absence-minutes 5 --checkout-start 19:10' "$CALLS"
  fi
done
printf 'PASS 下班19:10時段邊界與五分鐘離場參數\n'
# 三入口共用相同事件 scope 契約；僅操作暫存 state 與 mock。
for reason in calendar_baseline_not_ready calendar_probe_error login_required chrome_javascript_disabled page_contract_broken; do
  for scope in Arrive Leave; do
    for legacy in scoped unique both neither missing empty; do
      for scenario in start_arrive_monitor:572:Arrive start_leave_monitor:1150:Leave ensure_workday_monitor:572:Arrive ensure_workday_monitor:1150:Leave; do
        IFS=: read -r entry minutes event <<< "$scenario"
        /usr/bin/python3 - "$TMP/logs/presence_state.json" "$reason" "$scope" "$legacy" <<'PY_SCOPE'
import json, sys
path, reason, scope, legacy = sys.argv[1:]
s = {"date": "2026-10-13", "didArrive": False, "didLeave": False}
s["automationBlocked" + scope + "Reason" if legacy == "scoped" else "automationBlockedReason"] = reason
if legacy not in ("scoped", "missing"):
    stamp = "" if legacy == "empty" else "2026-10-13T01:00:00Z"
    s["automationBlockedAt"] = stamp
    s["last" + scope + "AttemptAt"] = stamp
    if legacy == "both": s["last" + ("Leave" if scope == "Arrive" else "Arrive") + "AttemptAt"] = stamp
    if legacy == "neither": s["last" + scope + "AttemptAt"] = "2026-10-13T00:00:00Z"
with open(path, "w") as h: json.dump(s, h)
PY_SCOPE
        cp "$TMP/logs/presence_state.json" "$TMP/before.json"
        : > "$CALLS"; : > "$TMP/logs/workday_guard.log"
        CURRENT_MINUTES="$minutes" bash "$TMP/scripts/$entry.sh" > "$TMP/output"
        expected=0
        if [[ "$scope" != "$event" ]] && { [[ "$legacy" == scoped ]] || { [[ "$legacy" == unique ]] && [[ "$reason" == calendar_baseline_not_ready || "$reason" == calendar_probe_error ]]; }; }; then expected=1; fi
        if [[ "$(wc -l < "$CALLS" | tr -d ' ')" != "$expected" ]]; then
          printf 'FAIL %s %s %s %s → %s expected=%s\n' "$entry" "$reason" "$scope" "$legacy" "$event" "$expected"
          failures=$((failures+1))
        fi
        if [[ "$expected" == 0 ]]; then cmp "$TMP/before.json" "$TMP/logs/presence_state.json"; fi
      done
    done
  done
done
printf 'scope matrix failures=%s\n' "$failures"
if [[ "$failures" -ne 0 ]]; then exit 1; fi
# 既有契約：新的一天無觀測時，以啟動時間作為五分鐘寬限起點。
printf '{"date":"2026-10-12","didArrive":false,"didLeave":true,"punchOutcomeUnknownLeave":true}\n' > "$TMP/logs/presence_state.json"
: > "$CALLS"
bash "$TMP/scripts/start_leave_monitor.sh" > "$TMP/output"
/usr/bin/python3 - "$TMP/logs/presence_state.json" <<'PY'
import json, sys
from datetime import datetime, timezone
s = json.load(open(sys.argv[1]))
assert s['date'] == '2026-10-13' and s['didArrive'] and not s['didLeave']
assert 'punchOutcomeUnknownLeave' not in s
assert 0 <= (datetime.now(timezone.utc) - datetime.fromisoformat(s['lastSeenAt'].replace('Z', '+00:00'))).total_seconds() < 10
PY
[[ "$(wc -l < "$CALLS" | tr -d ' ')" == 1 ]]
grep -q -- '--absence-minutes 5 --checkout-start 19:10 --present-rssi-threshold -60' "$CALLS"
printf '{"date":"2026-10-13","didArrive":false,"didLeave":false,"punchOutcomeUnknownArrive":false,"punchOutcomeUnknownLeave":false}\n' > "$TMP/logs/presence_state.json"
: > "$CALLS"
CURRENT_MINUTES=572 bash "$TMP/scripts/start_arrive_monitor.sh" > "$TMP/output"
grep -q -- '--present-rssi-threshold -127' "$CALLS"
for entry in start_arrive_monitor start_leave_monitor ensure_workday_monitor; do
  printf '{"date":"2026-10-13","didArrive":false,"didLeave":false,"automationBlockedReason":"login_required"}\n' > "$TMP/logs/presence_state.json"
  : > "$CALLS"
  CURRENT_MINUTES=572 bash "$TMP/scripts/$entry.sh" > "$TMP/output"
  [[ ! -s "$CALLS" ]]
done
printf 'PASS 8 同事件阻擋／跨事件放行組合；隔日解除；下班既有啟動寬限\n'
printf '{"date":"2026-10-13","didArrive":true,"didLeave":true}\n' > "$TMP/logs/presence_state.json"
cp "$TMP/logs/presence_state.json" "$TMP/completed-before.json"
: > "$CALLS"
bash "$TMP/scripts/start_leave_monitor.sh" > "$TMP/output"
[[ ! -s "$CALLS" ]]
cmp "$TMP/completed-before.json" "$TMP/logs/presence_state.json"
grep -q 'already_completed' "$TMP/output"

# 前一天 leave monitor 不得阻擋今天 arrive；只終止可辨識的相反模式程序。
cat > "$TMP/bin/pgrep" <<'SH'
#!/bin/bash
[[ -e "$STOPPED_FLAG" ]] && exit 1
printf '%s\n' 4242
SH
cat > "$TMP/bin/ps" <<'SH'
#!/bin/bash
[[ -e "$STOPPED_FLAG" ]] && exit 1
printf 'Thu Oct 15 09:00:00 2026 %s --monitor --stop-after-leave\n' "$MOCK_NATIVE"
SH
cat > "$TMP/bin/argv" <<'SH'
#!/bin/bash
/usr/bin/python3 - "$MOCK_NATIVE" <<'PY'
import json, sys
print(json.dumps({'executable': sys.argv[1], 'argv': [sys.argv[1], '--monitor', '--stop-after-leave']}))
PY
SH
cat > "$TMP/bin/kill" <<'SH'
#!/bin/bash
printf '%s\n' "$*" >> "$KILL_CALLS"
touch "$STOPPED_FLAG"
SH
chmod +x "$TMP/bin/pgrep" "$TMP/bin/ps" "$TMP/bin/argv" "$TMP/bin/kill"
export MOCK_NATIVE="$TMP/PresenceNative.app/Contents/MacOS/presence-native" PRESENCE_ARGV_BIN="$TMP/bin/argv"
: > "$TMP/kill-calls"
rm -f "$TMP/stopped"
printf '{"date":"2026-10-13","didArrive":false,"didLeave":false}\n' > "$TMP/logs/presence_state.json"
: > "$CALLS"
PRESENCE_PGREP_BIN="$TMP/bin/pgrep" PRESENCE_PS_BIN="$TMP/bin/ps" PRESENCE_KILL_BIN="$TMP/bin/kill" \
  KILL_CALLS="$TMP/kill-calls" STOPPED_FLAG="$TMP/stopped" CURRENT_MINUTES=572 \
  bash "$TMP/scripts/start_arrive_monitor.sh" > "$TMP/output"
grep -q -- '-TERM 4242' "$TMP/kill-calls"
grep -q 'actual=leave expected=arrive' "$TMP/output"
grep -q -- '--stop-after-arrive' "$CALLS"

# 同模式程序與無法辨識的程序都不得被誤殺。
: > "$TMP/kill-calls"
rm -f "$TMP/stopped"
cat > "$TMP/bin/ps" <<'SH'
#!/bin/bash
printf 'Thu Oct 15 09:00:00 2026 %s --monitor --stop-after-arrive\n' "$MOCK_NATIVE"
SH
cat > "$TMP/bin/argv" <<'SH'
#!/bin/bash
/usr/bin/python3 - "$MOCK_NATIVE" <<'PY'
import json, sys
print(json.dumps({'executable': sys.argv[1], 'argv': [sys.argv[1], '--monitor', '--stop-after-arrive']}))
PY
SH
PRESENCE_PGREP_BIN="$TMP/bin/pgrep" PRESENCE_PS_BIN="$TMP/bin/ps" PRESENCE_KILL_BIN="$TMP/bin/kill" KILL_CALLS="$TMP/kill-calls" STOPPED_FLAG="$TMP/stopped" \
  bash "$TMP/scripts/stop_mismatched_presence_monitor.sh" arrive
[[ ! -s "$TMP/kill-calls" ]]
cat > "$TMP/bin/ps" <<'SH'
#!/bin/bash
printf 'Thu Oct 15 09:00:00 2026 %s --monitor\n' "$MOCK_NATIVE"
SH
cat > "$TMP/bin/argv" <<'SH'
#!/bin/bash
/usr/bin/python3 - "$MOCK_NATIVE" <<'PY'
import json, sys
print(json.dumps({'executable': sys.argv[1], 'argv': [sys.argv[1], '--monitor']}))
PY
SH
PRESENCE_PGREP_BIN="$TMP/bin/pgrep" PRESENCE_PS_BIN="$TMP/bin/ps" PRESENCE_KILL_BIN="$TMP/bin/kill" KILL_CALLS="$TMP/kill-calls" STOPPED_FLAG="$TMP/stopped" \
  bash "$TMP/scripts/stop_mismatched_presence_monitor.sh" arrive
[[ ! -s "$TMP/kill-calls" ]]
printf 'PASS stale opposite-mode monitor cleanup；same/unknown mode 保留\n'

# 還原後續容量案例的「沒有既有 monitor」前提。
printf '#!/bin/bash\nexit 1\n' > "$TMP/bin/pgrep"
chmod +x "$TMP/bin/pgrep"

# 兩個直接入口都檢查容量；guard、App 與程序控制全程為 mock。
cat > "$TMP/scripts/capacity_mock.sh" <<'SH'
#!/bin/bash
printf 'guard %s\n' "$*" >> "$GUARD_CALLS"
if [[ -e "$STATE_BEFORE" ]]; then
  cmp -s "$STATE_BEFORE" "$TEST_STATE" || exit 98
else
  [[ ! -e "$TEST_STATE" ]] || exit 98
fi
printf 'fixture_capacity_status=%s\n' "$GUARD_EXIT"
exit "$GUARD_EXIT"
SH
export GUARD_CALLS="$TMP/guard-calls" STATE_BEFORE="$TMP/before.json" TEST_STATE="$TMP/logs/presence_state.json"
for entry in start_arrive_monitor start_leave_monitor; do
  for scenario in allow deny missing failure; do
    for state_kind in existing absent; do
      printf '{"date":"2026-10-12","didArrive":false,"didLeave":true,"keep":"sentinel"}\n' > "$TEST_STATE"
      if [[ "$state_kind" == absent ]]; then rm "$TEST_STATE"; fi
      # guard 執行時 state 必須仍是啟動前的內容或維持不存在。
      if [[ -e "$TEST_STATE" ]]; then cp "$TEST_STATE" "$STATE_BEFORE"; else rm -f "$STATE_BEFORE"; fi
      : > "$CALLS"; : > "$GUARD_CALLS"
      export CAPACITY_GUARD_SCRIPT="$TMP/scripts/capacity_mock.sh" GUARD_EXIT=0
      case "$scenario" in
        deny) GUARD_EXIT=2 ;;
        missing) CAPACITY_GUARD_SCRIPT="$TMP/scripts/missing.sh" ;;
        failure) GUARD_EXIT=17 ;;
      esac
      status=0
      CURRENT_MINUTES=572 bash "$TMP/scripts/$entry.sh" > "$TMP/output" 2>&1 || status=$?
      if [[ "$scenario" == allow ]]; then
        [[ "$status" -eq 0 && "$(wc -l < "$CALLS" | tr -d ' ')" == 1 ]]
        grep -q -- '--monitor' "$CALLS"
      else
        [[ "$status" -ne 0 && ! -s "$CALLS" ]]
        grep -q 'blocked capacity_guard' "$TMP/output"
        if [[ "$state_kind" == existing ]]; then cmp -s "$STATE_BEFORE" "$TEST_STATE"; else [[ ! -e "$TEST_STATE" ]]; fi
      fi
      if [[ "$scenario" != missing ]]; then
        [[ "$(cat "$GUARD_CALLS")" == 'guard ' ]]
      fi
    done
  done
done
printf 'PASS 兩個入口容量允許／拒絕／missing／感測失敗；既有與不存在 state\n'
