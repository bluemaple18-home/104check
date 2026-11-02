#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TMP_DIR="$(mktemp -d "${TMPDIR:-/tmp}/104check-session-failure-test.XXXXXX")"
trap 'rm -rf "$TMP_DIR"' EXIT

PROJECT_DIR="$TMP_DIR/project"
BIN_DIR="$TMP_DIR/bin"
mkdir -p "$PROJECT_DIR/scripts" "$PROJECT_DIR/logs" "$PROJECT_DIR/config" "$BIN_DIR"
cp "$ROOT_DIR/scripts/timecard_block.py" "$ROOT_DIR/scripts/104_home.applescript" "$PROJECT_DIR/scripts/"

cp "$ROOT_DIR/scripts/punch_104_chrome.sh" "$ROOT_DIR/scripts/check_104_session.sh" "$ROOT_DIR/scripts/inspect_104_dom.sh" "$PROJECT_DIR/scripts/"
cp "$ROOT_DIR/scripts/report_timecard_status.sh" "$PROJECT_DIR/scripts/"
cp "$ROOT_DIR/scripts/is_skip_date.sh" "$PROJECT_DIR/scripts/"

cat >"$PROJECT_DIR/scripts/prepare_chrome_for_timecard.sh" <<'SH'
#!/usr/bin/env bash
exit 0
SH

cat >"$PROJECT_DIR/config/skip_dates.txt" <<'EOF'
# YYYY-MM-DD reason
EOF

cat >"$BIN_DIR/osascript" <<'SH'
#!/usr/bin/env bash
if [[ "$*" == *'set homeIDs to {}'* && "$*" != *'set jsSource'* ]]; then
  printf '12345\n'; exit
fi
if [[ "$*" == *'set inspectionStage'* ]]; then
  case "${FAKE_OSASCRIPT_MODE:-}" in
    fresh_error) exit 1 ;;
    baseline_missing) printf '%s\n' '{"calendar":{"history":null}}'; exit ;;
  esac
  n=1
  [[ ! -s "$CALENDAR_COUNT" ]] || n=$(( $(cat "$CALENDAR_COUNT") + 1 ))
  printf '%s\n' "$n" > "$CALENDAR_COUNT"
  value="09:25:00"
  [[ "$FAKE_OSASCRIPT_MODE" != baseline_changing || "$n" -eq 1 ]] || value="09:26:00"
  printf '{"calendar":{"history":{"date":"2026-07-13","times":["%s"],"arrive":"%s","leave":null}}}\n' "$value" "$value"
  exit
fi
case "${FAKE_OSASCRIPT_MODE:-}" in
  ready|baseline_missing|baseline_changing|fresh_error)
    printf '%s\n' '{"reason":"session_ready","hasPunchButton":true,"url":"https://pro.104.com.tw/psc2?m=b&m=b"}'
    exit ;;
  chrome_disabled)
    printf '%s\n' 'Google Chrome發生錯誤：透過 AppleScript 執行 JavaScript 的功能已關閉。 (12)' >&2
    exit 1
    ;;
  login_required)
    printf '%s\n' '{"url":"https://pro.104.com.tw/psc2/signin?redirectURL=%2Fpsc2","title":"104企業大師 - 私人秘書","loginRequired":true,"hasPunchButton":false,"reason":"login_required"}'
    exit 0
    ;;
  *)
    printf '%s\n' 'unexpected fake osascript mode' >&2
    exit 99
    ;;
esac
SH

cat >"$BIN_DIR/pgrep" <<'SH'
#!/usr/bin/env bash
exit 0
SH

cat >"$BIN_DIR/pkill" <<'SH'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"$PKILL_CAPTURE"
SH

cat >"$TMP_DIR/report_timecard.sh" <<'SH'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"$REPORT_CAPTURE"
printf '%s\n' '{"reported":true}'
SH

chmod +x \
  "$PROJECT_DIR/scripts/prepare_chrome_for_timecard.sh" \
  "$BIN_DIR/osascript" \
  "$BIN_DIR/pgrep" \
  "$BIN_DIR/pkill" \
  "$TMP_DIR/report_timecard.sh"

assert_block_reason() {
  local path="$1"
  local expected="$2"
  python3 - "$path" "$expected" <<'PY'
import json
import sys

path, expected = sys.argv[1:]
with open(path, encoding="utf-8") as handle:
    state = json.load(handle)
actual = state.get("automationBlockedReason")
if actual != expected:
    raise SystemExit(f"expected block={expected!r}, got {actual!r}")
PY
}

run_case() {
  local mode="$1"
  local expected_exit="$2"
  local expected_reason="$3"
  local expected_message="$4"
  local state_path="$PROJECT_DIR/logs/presence_state.json"
  local report_capture="$TMP_DIR/report-$mode.txt"
  local pkill_capture="$TMP_DIR/pkill-$mode.txt"

  printf '%s\n' '{"date":"2026-07-13","didArrive":false,"didLeave":false}' >"$state_path"
  : >"$report_capture"
  : >"$pkill_capture"

  set +e
  PATH="$BIN_DIR:/usr/bin:/bin" \
    HOME="$TMP_DIR/home" \
    FAKE_OSASCRIPT_MODE="$mode" \
    REPORT_CAPTURE="$report_capture" \
    PKILL_CAPTURE="$pkill_capture" \
    TIMECARD_REPORT_BIN="$TMP_DIR/report_timecard.sh" \
    TIMECARD_STATE_PATH="$state_path" \
    PRESENCE_PGREP_BIN="$BIN_DIR/pgrep" \
    PRESENCE_PKILL_BIN="$BIN_DIR/pkill" \
    TODAY=2026-07-13 \
    bash "$PROJECT_DIR/scripts/check_104_session.sh" >/dev/null 2>&1
  local first_exit="$?"
  set -e

  if [[ "$first_exit" -ne "$expected_exit" ]]; then
    printf 'expected session exit=%s for %s, got %s\n' "$expected_exit" "$mode" "$first_exit" >&2
    return 1
  fi
  assert_block_reason "$state_path" "$expected_reason"
  grep -q -- "$expected_message" "$report_capture"
  grep -q -- '-x presence-native' "$pkill_capture"

  second_output="$(
    PATH="$BIN_DIR:/usr/bin:/bin" \
      HOME="$TMP_DIR/home" \
      FAKE_OSASCRIPT_MODE=unexpected \
      REPORT_CAPTURE="$report_capture" \
      PKILL_CAPTURE="$pkill_capture" \
      TIMECARD_REPORT_BIN="$TMP_DIR/report_timecard.sh" \
      TIMECARD_STATE_PATH="$state_path" \
      PRESENCE_PGREP_BIN="$BIN_DIR/pgrep" \
      PRESENCE_PKILL_BIN="$BIN_DIR/pkill" \
      TODAY=2026-07-13 \
      bash "$PROJECT_DIR/scripts/check_104_session.sh"
  )"
  grep -q "session_check_skipped automation_blocked reason=$expected_reason" <<<"$second_output"
  if [[ "$(wc -l <"$report_capture" | tr -d ' ')" -ne 1 ]]; then
    printf 'expected exactly one session notification for %s\n' "$mode" >&2
    return 1
  fi
}

run_case chrome_disabled 20 chrome_javascript_disabled 'Chrome 壞掉'
run_case login_required 21 login_required '104 登入失效'

run_busy_case() {
  local state_path="$PROJECT_DIR/logs/presence_state.json"
  local report_capture="$TMP_DIR/report-busy.txt"
  local lock_dir="$PROJECT_DIR/logs/.punch_104.lock"
  printf '%s\n' '{"date":"2026-07-13","didArrive":false,"didLeave":false}' >"$state_path"
  mkdir -p "$lock_dir"
  printf '%s\n' "$$" >"$lock_dir/pid"
  : >"$report_capture"

  output="$(
    PATH="$BIN_DIR:/usr/bin:/bin" \
      HOME="$TMP_DIR/home" \
      FAKE_OSASCRIPT_MODE=unexpected \
      REPORT_CAPTURE="$report_capture" \
      TIMECARD_REPORT_BIN="$TMP_DIR/report_timecard.sh" \
      TIMECARD_STATE_PATH="$state_path" \
      TIMECARD_LOCK_DIR="$lock_dir" \
      TODAY=2026-07-13 \
      bash "$PROJECT_DIR/scripts/check_104_session.sh"
  )"
  grep -q 'session_check_skipped automation_busy' <<<"$output"
  [[ ! -s "$report_capture" ]]
}

run_busy_case

run_report_timeout_case() {
  local notify_capture="$TMP_DIR/local-notify.txt"
  local sleeper="$TMP_DIR/report-timeout.sh"
  local local_notify="$TMP_DIR/local-notify.sh"

  cat >"$sleeper" <<'SH'
#!/usr/bin/env bash
printf '%s\n' "$$" > "$REPORT_PID_CAPTURE"
exec sleep 30
SH
  cat >"$local_notify" <<'SH'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"$LOCAL_NOTIFY_CAPTURE"
SH
  chmod +x "$sleeper" "$local_notify"
  : >"$notify_capture"
  rm -f "$PROJECT_DIR/logs/timecard_notify.jsonl"

  HOME="$TMP_DIR/home" \
    TIMECARD_REPORT_BIN="$sleeper" \
    TIMECARD_REPORT_TIMEOUT_SECONDS=1 \
    TIMECARD_LOCAL_NOTIFY_BIN="$local_notify" \
    REPORT_PID_CAPTURE="$TMP_DIR/report-timeout.pid" \
    LOCAL_NOTIFY_CAPTURE="$notify_capture" \
    bash "$PROJECT_DIR/scripts/report_timecard_status.sh" \
      --source test --event arrive --status failure --reason timeout_test --detail blocked \
      >/dev/null

  python3 - "$PROJECT_DIR/logs/timecard_notify.jsonl" <<'PY'
import json
import sys

record = json.loads(open(sys.argv[1], encoding="utf-8").read().strip())
assert record["notify_status"] == "report_timeout", record
assert "report_timeout seconds=1" in record["output"], record
PY
  [[ -s "$notify_capture" ]]
  # 僅檢查自建 PID；不把 pgrep 的權限／查詢錯誤當成程序已消失。
  /usr/bin/python3 - "$TMP_DIR/report-timeout.pid" <<'PY'
import os
import sys
import time

pid = int(open(sys.argv[1]).read())
for _ in range(40):
    try:
        os.kill(pid, 0)
    except ProcessLookupError:
        break
    time.sleep(.05)
else:
    raise AssertionError(f"自建 report 未退出 pid={pid}")
PY
}

run_report_timeout_case

run_agent_state_round_trip_case() {
  local swift_file="$TMP_DIR/agent-state-round-trip.swift"

  sed -n '/^struct AgentState: Codable {/,/^}/p' "$ROOT_DIR/Sources/PresenceNative/main.swift" >"$swift_file"
  cat >>"$swift_file" <<'SWIFT'
import Foundation

let input = """
{"date":"2026-07-13","didArrive":false,"didLeave":false}
""".data(using: .utf8)!
var state = try JSONDecoder().decode(AgentState.self, from: input)
state.recordPunchOutcomeUnknown(event: "arrive", at: "2026-07-13T01:27:32Z")
state.recordPunchOutcomeUnknown(event: "leave_after_absent", at: "2026-07-13T09:00:00Z")
let output = try JSONEncoder().encode(state)
let payload = try JSONSerialization.jsonObject(with: output) as! [String: Any]
guard payload["punchOutcomeUnknownArrive"] as? Bool == true,
      payload["punchOutcomeUnknownLeave"] as? Bool == true,
      payload["punchOutcomeUnknownArriveAt"] as? String == "2026-07-13T01:27:32Z",
      payload["punchOutcomeUnknownLeaveAt"] as? String == "2026-07-13T09:00:00Z" else {
    fatalError("punch outcome unknown fields were not preserved")
}
SWIFT

  DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}" \
    CLANG_MODULE_CACHE_PATH="$TMP_DIR/clang-module-cache" \
    SWIFTPM_MODULECACHE_OVERRIDE="$TMP_DIR/swift-module-cache" \
    swift "$swift_file" >/dev/null
}

run_agent_state_round_trip_case

printf '%s\n' 'session failure control tests passed'

# 移除busy案例刻意保留的自建fixture鎖，不影響正式路徑。
rm -f "$PROJECT_DIR/logs/.punch_104.lock/pid"
rmdir "$PROJECT_DIR/logs/.punch_104.lock"

# 正式預檢須讀到兩次相同的完整當日歷程；只有按鈕可見不能GREEN。
for mode in ready baseline_missing baseline_changing fresh_error; do
  state_path="$PROJECT_DIR/logs/presence_state.json"
  printf '%s\n' '{"date":"2026-07-13","didArrive":false,"didLeave":false}' > "$state_path"
  rm -f "$TMP_DIR/preflight-count"
  rc=0
  PATH="$BIN_DIR:/usr/bin:/bin" HOME="$TMP_DIR/home" TODAY=2026-07-13 \
    FAKE_OSASCRIPT_MODE="$mode" CALENDAR_COUNT="$TMP_DIR/preflight-count" \
    REPORT_CAPTURE="$TMP_DIR/preflight-report" PKILL_CAPTURE="$TMP_DIR/preflight-pkill" \
    TIMECARD_REPORT_BIN="$TMP_DIR/report_timecard.sh" \
    bash "$PROJECT_DIR/scripts/check_104_session.sh" >/dev/null 2>&1 || rc=$?
  if [[ "$mode" == ready ]]; then [[ "$rc" -eq 0 ]]; else [[ "$rc" -ne 0 ]]; fi
  python3 - "$PROJECT_DIR/logs/104_session_check.jsonl" "$mode" <<'PY_READY_TEST'
import json,sys
r=json.loads(open(sys.argv[1]).readlines()[-1])
assert r["status"] == ("success" if sys.argv[2] == "ready" else "failure"), r
assert r["reason"] == ("session_ready" if sys.argv[2] == "ready" else "calendar_baseline_not_ready"), r
PY_READY_TEST
done
