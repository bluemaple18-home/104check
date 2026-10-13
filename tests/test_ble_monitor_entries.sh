#!/usr/bin/env bash
# 僅執行暫存專案副本；所有系統與外部出口皆替換為 mock。
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
mkdir -p "$TMP/scripts" "$TMP/logs" "$TMP/bin"
cp "$ROOT"/scripts/{start_arrive_monitor,start_leave_monitor,ensure_workday_monitor}.sh "$TMP/scripts/"
printf '#!/bin/bash\nexit 1\n' > "$TMP/scripts/is_skip_date.sh"
printf '#!/bin/bash\nexit 0\n' > "$TMP/scripts/cleanup_logs.sh"
printf '#!/bin/bash\nprintf "%%s\\n" "$*" >> "$CALLS"\n' > "$TMP/bin/open"
printf '#!/bin/bash\nexit 1\n' > "$TMP/bin/pgrep"
printf '#!/bin/bash\nprintf "unexpected kill\\n" >> "$CALLS"\nexit 99\n' > "$TMP/bin/pkill"
chmod +x "$TMP/bin/"*
export PATH="$TMP/bin:$PATH" CALLS="$TMP/calls" TODAY=2026-10-13 WEEKDAY=2
export PRESENCE_PGREP_BIN="$TMP/bin/pgrep" PRESENCE_PKILL_BIN="$TMP/bin/pkill"
failures=0
for key in punchOutcomeUnknownArrive punchOutcomeUnknownLeave; do
  for scenario in start_arrive_monitor:572:Arrive start_leave_monitor:1080:Leave ensure_workday_monitor:572:Arrive ensure_workday_monitor:1080:Leave; do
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
grep -q -- '--absence-minutes 5 --checkout-start 18:00 --present-rssi-threshold -60' "$CALLS"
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
