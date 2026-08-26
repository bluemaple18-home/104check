#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TMP_DIR="$(mktemp -d "${TMPDIR:-/tmp}/104check-punch-failure-test.XXXXXX")"
trap 'rc=$?; rm -rf "$TMP_DIR"; exit "$rc"' EXIT

PROJECT_DIR="$TMP_DIR/project"
BIN_DIR="$TMP_DIR/bin"
mkdir -p "$PROJECT_DIR/scripts" "$PROJECT_DIR/logs" "$PROJECT_DIR/config" "$BIN_DIR"

cp "$ROOT_DIR/scripts/punch_104_chrome.sh" "$PROJECT_DIR/scripts/"
cp "$ROOT_DIR/scripts/report_timecard_status.sh" "$PROJECT_DIR/scripts/"
cp "$ROOT_DIR/scripts/start_arrive_monitor.sh" "$PROJECT_DIR/scripts/"
cp "$ROOT_DIR/scripts/start_leave_monitor.sh" "$PROJECT_DIR/scripts/"
cp "$ROOT_DIR/scripts/ensure_workday_monitor.sh" "$PROJECT_DIR/scripts/"
cp "$ROOT_DIR/scripts/cleanup_logs.sh" "$PROJECT_DIR/scripts/"
cp "$ROOT_DIR/scripts/is_skip_date.sh" "$PROJECT_DIR/scripts/"
cp "$ROOT_DIR/scripts/clear_timecard_block.sh" "$PROJECT_DIR/scripts/"
cp "$ROOT_DIR/scripts/click_screen_point.sh" "$PROJECT_DIR/scripts/"

cat >"$PROJECT_DIR/scripts/prepare_chrome_for_timecard.sh" <<'SH'
#!/usr/bin/env bash
exit 0
SH

cat >"$PROJECT_DIR/config/skip_dates.txt" <<'EOF'
# YYYY-MM-DD reason
EOF

cat >"$BIN_DIR/osascript" <<'SH'
#!/usr/bin/env bash
case "${FAKE_OSASCRIPT_MODE:-}" in
  chrome_disabled)
    printf '%s\n' 'Google Chrome發生錯誤：透過 AppleScript 執行 JavaScript 的功能已關閉。 (12)' >&2
    exit 1
    ;;
  login_required)
    if [[ "$*" != *"loading of t is false"* ]]; then
      printf '%s\n' 'missing value'
      exit 0
    fi
    printf '%s\n' '{"url":"https://pro.104.com.tw/psc2/signin?redirectURL=%2Fpsc2","title":"104企業大師 - 私人秘書","event":"arrive","clicked":false,"reason":"login_required","candidates":[]}'
    exit 0
    ;;
  button_not_found)
    printf '%s\n' '{"url":"https://pro.104.com.tw/psc2","title":"104企業大師 - 私人秘書","event":"arrive","clicked":false,"reason":"button_not_found","candidates":[]}'
    exit 0
    ;;
  success)
    count_file="${OSASCRIPT_COUNTER_FILE:?}"
    count=0
    [[ -f "$count_file" ]] && count="$(cat "$count_file")"
    count=$((count + 1))
    printf '%s\n' "$count" >"$count_file"
    if [[ "$count" -eq 1 ]]; then
      printf '%s\n' '{"url":"https://pro.104.com.tw/psc2","title":"104企業大師 - 私人秘書","event":"arrive","clicked":true,"reason":null,"candidates":[{"area":100}]}'
    elif [[ "$count" -eq 2 ]]; then
      printf '%s\n' '{"closed":true,"text":"確定"}'
    else
      printf '%s\n' '{"reloaded":true,"calendarTimes":["09:25"]}'
    fi
    exit 0
    ;;
  confirm_missing)
    count_file="${OSASCRIPT_COUNTER_FILE:?}"
    count=0
    [[ -f "$count_file" ]] && count="$(cat "$count_file")"
    count=$((count + 1))
    printf '%s\n' "$count" >"$count_file"
    if [[ "$count" -eq 1 ]]; then
      printf '%s\n' '{"url":"https://pro.104.com.tw/psc2","title":"104企業大師 - 私人秘書","event":"arrive","clicked":true,"reason":null,"candidates":[{"area":100}]}'
    else
      printf '%s\n' '{"closed":false,"reason":"confirm_not_found"}'
    fi
    exit 0
    ;;
  confirm_optional)
    count_file="${OSASCRIPT_COUNTER_FILE:?}"
    count=0
    [[ -f "$count_file" ]] && count="$(cat "$count_file")"
    count=$((count + 1))
    printf '%s\n' "$count" >"$count_file"
    if [[ "$count" -eq 1 ]]; then
      printf '%s\n' '{"url":"https://pro.104.com.tw/psc2","title":"104企業大師 - 私人秘書","event":"arrive","clicked":true,"reason":null,"clickPoint":{"x":500,"y":300},"candidates":[{"area":100}]}'
    elif [[ "$count" -eq 2 ]]; then
      printf '%s\n' '{"closed":false,"reason":"no_confirmation_needed","dialogCount":0}'
    elif [[ "$count" -eq 3 ]]; then
      printf '%s\n' '{"reloaded":true,"calendarTimes":[]}'
    else
      printf '%s\n' '{"reloaded":true,"calendarTimes":["09:25"]}'
    fi
    exit 0
    ;;
  calendar_recorded_no_confirm)
    count_file="${OSASCRIPT_COUNTER_FILE:?}"
    count=0
    [[ -f "$count_file" ]] && count="$(cat "$count_file")"
    count=$((count + 1))
    printf '%s\n' "$count" >"$count_file"
    if [[ "$count" -eq 1 ]]; then
      printf '%s\n' '{"url":"https://pro.104.com.tw/psc2","title":"104企業大師 - 私人秘書","event":"arrive","clicked":true,"reason":null,"candidates":[{"area":100}]}'
    elif [[ "$count" -eq 2 ]]; then
      printf '%s\n' '{"closed":false,"reason":"no_confirmation_needed","dialogCount":0}'
    else
      printf '%s\n' '{"reloaded":true,"calendarTimes":["09:25"]}'
    fi
    exit 0
    ;;
  calendar_absent)
    count_file="${OSASCRIPT_COUNTER_FILE:?}"
    count=0
    [[ -f "$count_file" ]] && count="$(cat "$count_file")"
    count=$((count + 1))
    printf '%s\n' "$count" >"$count_file"
    if [[ "$count" -eq 1 ]]; then
      printf '%s\n' '{"url":"https://pro.104.com.tw/psc2","title":"104企業大師 - 私人秘書","event":"arrive","clicked":true,"reason":null,"clickPoint":{"x":500,"y":300},"candidates":[{"area":100}]}'
    elif [[ "$count" -eq 2 ]]; then
      printf '%s\n' '{"closed":false,"reason":"no_confirmation_needed","dialogCount":0}'
    else
      printf '%s\n' '{"reloaded":true,"calendarTimes":[]}'
    fi
    exit 0
    ;;
  *)
    printf '%s\n' 'unexpected fake osascript mode' >&2
    exit 99
    ;;
esac
SH

cat >"$BIN_DIR/open" <<'SH'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"$OPEN_CAPTURE"
SH

cat >"$BIN_DIR/pgrep" <<'SH'
#!/usr/bin/env bash
exit "${FAKE_PGREP_EXIT:-1}"
SH

cat >"$BIN_DIR/pkill" <<'SH'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"$PKILL_CAPTURE"
SH

cat >"$TMP_DIR/click_screen_point.sh" <<'SH'
#!/usr/bin/env bash
printf '%s %s\n' "$1" "$2" >>"$CLICK_CAPTURE"
SH

cat >"$TMP_DIR/report_timecard.sh" <<'SH'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"$REPORT_CAPTURE"
printf '%s\n' '{"reported":true}'
SH

chmod +x \
  "$PROJECT_DIR/scripts/prepare_chrome_for_timecard.sh" \
  "$BIN_DIR/osascript" \
  "$BIN_DIR/open" \
  "$BIN_DIR/pgrep" \
  "$BIN_DIR/pkill" \
  "$TMP_DIR/click_screen_point.sh" \
  "$TMP_DIR/report_timecard.sh"

assert_json_field() {
  local path="$1"
  local field="$2"
  local expected="$3"
  python3 - "$path" "$field" "$expected" <<'PY'
import json
import sys

path, field, expected = sys.argv[1:]
with open(path, encoding="utf-8") as handle:
    payload = json.load(handle)
actual = payload.get(field)
if expected in {"true", "false"}:
    expected = expected == "true"
if actual != expected:
    raise SystemExit(f"expected {field}={expected!r}, got {actual!r}")
PY
}

assert_json_field_absent() {
  local path="$1"
  local field="$2"
  python3 - "$path" "$field" <<'PY'
import json
import sys

path, field = sys.argv[1:]
with open(path, encoding="utf-8") as handle:
    payload = json.load(handle)
if field in payload:
    raise SystemExit(f"expected {field} to be absent")
PY
}

assert_last_log_field() {
  local path="$1"
  local field="$2"
  local expected="$3"
  python3 - "$path" "$field" "$expected" <<'PY'
import json
import sys

path, field, expected = sys.argv[1:]
with open(path, encoding="utf-8") as handle:
    lines = [line for line in handle if line.strip()]
payload = json.loads(lines[-1])
actual = payload.get(field)
if actual != expected:
    raise SystemExit(f"expected last {field}={expected!r}, got {actual!r}")
PY
}

run_click_target_contract_case() {
  grep -Fq 'document.querySelectorAll("button, a, [role=button], .btn")' \
    "$PROJECT_DIR/scripts/punch_104_chrome.sh"
}

run_fatal_case() {
  local mode="$1"
  local expected_exit="$2"
  local expected_reason="$3"
  local expected_message="$4"
  local state_path="$PROJECT_DIR/logs/presence_state.json"
  local report_capture="$TMP_DIR/report-$mode.txt"
  local open_capture="$TMP_DIR/open-$mode.txt"
  local counter_file="$TMP_DIR/osascript-$mode-count.txt"

  printf '%s\n' '{"date":"2026-07-13","didArrive":false,"didLeave":false}' >"$state_path"
  : >"$report_capture"

  set +e
  PATH="$BIN_DIR:/usr/bin:/bin" \
    HOME="$TMP_DIR/home" \
    FAKE_OSASCRIPT_MODE="$mode" \
    OSASCRIPT_COUNTER_FILE="$counter_file" \
    REPORT_CAPTURE="$report_capture" \
    TIMECARD_REPORT_BIN="$TMP_DIR/report_timecard.sh" \
    TIMECARD_STATE_PATH="$state_path" \
    TIMECARD_EVENT=arrive \
    TIMECARD_TIMESTAMP=2026-07-13T01:26:11Z \
    TODAY=2026-07-13 \
    bash "$PROJECT_DIR/scripts/punch_104_chrome.sh" >/dev/null 2>&1
  local exit_code="$?"
  set -e

  if [[ "$exit_code" -ne "$expected_exit" ]]; then
    printf 'expected fatal exit=%s for %s, got %s\n' "$expected_exit" "$mode" "$exit_code" >&2
    return 1
  fi

  assert_json_field "$state_path" automationBlockedReason "$expected_reason"
  if [[ "$(wc -l <"$report_capture" | tr -d ' ')" -ne 1 ]]; then
    printf 'expected exactly one notification for %s\n' "$mode" >&2
    return 1
  fi
  if ! grep -q -- "$expected_message" "$report_capture"; then
    printf 'expected actionable notification containing %s for %s\n' "$expected_message" "$mode" >&2
    return 1
  fi

  local start_output
  start_output="$(
    OPEN_CAPTURE="$open_capture" \
    PATH="$BIN_DIR:/usr/bin:/bin" \
    CURRENT_MINUTES=570 \
    TODAY=2026-07-13 \
    bash "$PROJECT_DIR/scripts/start_arrive_monitor.sh"
  )"
  if ! grep -q "arrive_monitor_blocked reason=$expected_reason" <<<"$start_output"; then
    printf 'expected blocked monitor for %s, got: %s\n' "$mode" "$start_output" >&2
    return 1
  fi

  if [[ -e "$open_capture" ]]; then
    printf 'blocked monitor unexpectedly called open for %s\n' "$mode" >&2
    return 1
  fi

  clear_output="$(
    TIMECARD_STATE_PATH="$state_path" \
      TODAY=2026-07-13 \
      bash "$PROJECT_DIR/scripts/clear_timecard_block.sh"
  )"
  grep -q "timecard_block_cleared previous=$expected_reason" <<<"$clear_output"
  assert_json_field_absent "$state_path" automationBlockedReason
}

run_fatal_case chrome_disabled 20 chrome_javascript_disabled 'Chrome 壞掉'
run_fatal_case login_required 21 login_required '104 登入失效'
run_fatal_case button_not_found 25 page_contract_broken '104 頁面異常'

run_pause_case() {
  local report_capture="$TMP_DIR/report-pause.txt"
  printf '%s\n' '2026-07-13 pause' >"$PROJECT_DIR/config/skip_dates.txt"
  : >"$report_capture"

  set +e
  PATH="$BIN_DIR:/usr/bin:/bin" \
    HOME="$TMP_DIR/home" \
    FAKE_OSASCRIPT_MODE=unexpected \
    REPORT_CAPTURE="$report_capture" \
    TIMECARD_REPORT_BIN="$TMP_DIR/report_timecard.sh" \
    TIMECARD_STATE_PATH="$PROJECT_DIR/logs/presence_state.json" \
    TIMECARD_EVENT=arrive \
    TIMECARD_TIMESTAMP=2026-07-13T01:30:00Z \
    TODAY=2026-07-13 \
    bash "$PROJECT_DIR/scripts/punch_104_chrome.sh" >/dev/null 2>&1
  local exit_code="$?"
  set -e

  if [[ "$exit_code" -ne 22 ]]; then
    printf 'expected paused exit=22, got %s\n' "$exit_code" >&2
    return 1
  fi
  if [[ -s "$report_capture" ]]; then
    printf 'pause unexpectedly sent a notification\n' >&2
    return 1
  fi

  local pkill_capture="$TMP_DIR/pkill-pause.txt"
  SKIP_DATES_PATH="$PROJECT_DIR/config/skip_dates.txt" \
    PRESENCE_PGREP_BIN="$BIN_DIR/pgrep" \
    PRESENCE_PKILL_BIN="$BIN_DIR/pkill" \
    PKILL_CAPTURE="$pkill_capture" \
    FAKE_PGREP_EXIT=0 \
    TODAY=2026-07-13 \
    CURRENT_MINUTES=570 \
    bash "$PROJECT_DIR/scripts/ensure_workday_monitor.sh"
  grep -q -- '-x presence-native' "$pkill_capture"

  printf '%s\n' '# YYYY-MM-DD reason' >"$PROJECT_DIR/config/skip_dates.txt"
}

run_lock_case() {
  local lock_dir="$PROJECT_DIR/logs/.test-punch.lock"
  local report_capture="$TMP_DIR/report-lock.txt"
  mkdir -p "$lock_dir"
  printf '%s\n' "$$" >"$lock_dir/pid"
  : >"$report_capture"

  set +e
  PATH="$BIN_DIR:/usr/bin:/bin" \
    HOME="$TMP_DIR/home" \
    FAKE_OSASCRIPT_MODE=unexpected \
    REPORT_CAPTURE="$report_capture" \
    TIMECARD_REPORT_BIN="$TMP_DIR/report_timecard.sh" \
    TIMECARD_LOCK_DIR="$lock_dir" \
    TIMECARD_EVENT=arrive \
    TIMECARD_TIMESTAMP=2026-07-13T01:31:00Z \
    TODAY=2026-07-13 \
    bash "$PROJECT_DIR/scripts/punch_104_chrome.sh" >/dev/null 2>&1
  local exit_code="$?"
  set -e

  if [[ "$exit_code" -ne 23 ]]; then
    printf 'expected lock-busy exit=23, got %s\n' "$exit_code" >&2
    return 1
  fi
  if [[ -s "$report_capture" ]]; then
    printf 'lock contention unexpectedly sent a notification\n' >&2
    return 1
  fi
}

run_ui_success_case() {
  local report_capture="$TMP_DIR/report-success.txt"
  local counter_file="$TMP_DIR/osascript-success-count.txt"
  local result_log="$PROJECT_DIR/logs/104_punch.jsonl"
  : >"$report_capture"
  : >"$counter_file"

  PATH="$BIN_DIR:/usr/bin:/bin" \
    HOME="$TMP_DIR/home" \
    FAKE_OSASCRIPT_MODE=success \
    OSASCRIPT_COUNTER_FILE="$counter_file" \
    REPORT_CAPTURE="$report_capture" \
    TIMECARD_REPORT_BIN="$TMP_DIR/report_timecard.sh" \
    TIMECARD_STATE_PATH="$PROJECT_DIR/logs/presence_state.json" \
    TIMECARD_EVENT=arrive \
    TIMECARD_TIMESTAMP=2026-07-13T01:53:11Z \
    TODAY=2026-07-13 \
    bash "$PROJECT_DIR/scripts/punch_104_chrome.sh" >/dev/null

  assert_last_log_field "$result_log" status success
  assert_last_log_field "$result_log" verification calendar_recorded
}

run_trusted_click_fallback_case() {
  local report_capture="$TMP_DIR/report-trusted-fallback.txt"
  local counter_file="$TMP_DIR/osascript-trusted-fallback-count.txt"
  local click_capture="$TMP_DIR/trusted-click.txt"
  local result_log="$PROJECT_DIR/logs/104_punch.jsonl"
  : >"$report_capture"
  : >"$counter_file"
  : >"$click_capture"

  PATH="$BIN_DIR:/usr/bin:/bin" \
    HOME="$TMP_DIR/home" \
    FAKE_OSASCRIPT_MODE=confirm_optional \
    OSASCRIPT_COUNTER_FILE="$counter_file" \
    CLICK_CAPTURE="$click_capture" \
    REPORT_CAPTURE="$report_capture" \
    TIMECARD_CLICK_SCREEN_POINT_SCRIPT="$TMP_DIR/click_screen_point.sh" \
    TIMECARD_REPORT_BIN="$TMP_DIR/report_timecard.sh" \
    TIMECARD_STATE_PATH="$PROJECT_DIR/logs/presence_state.json" \
    TIMECARD_EVENT=arrive \
    TIMECARD_TIMESTAMP=2026-07-13T01:54:11Z \
    TODAY=2026-07-13 \
    bash "$PROJECT_DIR/scripts/punch_104_chrome.sh" >/dev/null

  grep -qx '500 300' "$click_capture"
  assert_last_log_field "$result_log" status success
  assert_last_log_field "$result_log" verification calendar_recorded
}

run_calendar_reconciliation_case() {
  local report_capture="$TMP_DIR/report-calendar-recorded.txt"
  local counter_file="$TMP_DIR/osascript-calendar-recorded-count.txt"
  local click_capture="$TMP_DIR/calendar-recorded-click.txt"
  local result_log="$PROJECT_DIR/logs/104_punch.jsonl"
  : >"$report_capture"
  : >"$counter_file"
  : >"$click_capture"

  PATH="$BIN_DIR:/usr/bin:/bin" \
    HOME="$TMP_DIR/home" \
    FAKE_OSASCRIPT_MODE=calendar_recorded_no_confirm \
    OSASCRIPT_COUNTER_FILE="$counter_file" \
    CLICK_CAPTURE="$click_capture" \
    REPORT_CAPTURE="$report_capture" \
    TIMECARD_CLICK_SCREEN_POINT_SCRIPT="$TMP_DIR/click_screen_point.sh" \
    TIMECARD_REPORT_BIN="$TMP_DIR/report_timecard.sh" \
    TIMECARD_STATE_PATH="$PROJECT_DIR/logs/presence_state.json" \
    TIMECARD_EVENT=arrive \
    TIMECARD_TIMESTAMP=2026-07-13T01:55:11Z \
    TODAY=2026-07-13 \
    bash "$PROJECT_DIR/scripts/punch_104_chrome.sh" >/dev/null

  [[ ! -s "$click_capture" ]]
  assert_last_log_field "$result_log" status success
  assert_last_log_field "$result_log" verification calendar_recorded
}

run_event_isolation_case() {
  local report_capture="$TMP_DIR/report-calendar-absent.txt"
  local counter_file="$TMP_DIR/osascript-calendar-absent-count.txt"
  local click_capture="$TMP_DIR/calendar-absent-click.txt"
  local state_path="$PROJECT_DIR/logs/presence_state.json"
  : >"$report_capture"
  : >"$counter_file"
  : >"$click_capture"

  set +e
  PATH="$BIN_DIR:/usr/bin:/bin" \
    HOME="$TMP_DIR/home" \
    FAKE_OSASCRIPT_MODE=calendar_absent \
    OSASCRIPT_COUNTER_FILE="$counter_file" \
    CLICK_CAPTURE="$click_capture" \
    REPORT_CAPTURE="$report_capture" \
    TIMECARD_CLICK_SCREEN_POINT_SCRIPT="$TMP_DIR/click_screen_point.sh" \
    TIMECARD_REPORT_BIN="$TMP_DIR/report_timecard.sh" \
    TIMECARD_STATE_PATH="$state_path" \
    TIMECARD_EVENT=arrive \
    TIMECARD_TIMESTAMP=2026-07-13T01:56:11Z \
    TODAY=2026-07-13 \
    bash "$PROJECT_DIR/scripts/punch_104_chrome.sh" >/dev/null 2>&1
  local exit_code="$?"
  set -e

  [[ "$exit_code" -eq 24 ]]
  grep -qx '500 300' "$click_capture"
  assert_json_field_absent "$state_path" automationBlockedReason
  assert_json_field "$state_path" punchOutcomeUnknownArrive true

  CURRENT_MINUTES=1100 \
    TODAY=2026-07-13 \
    PATH="$BIN_DIR:/usr/bin:/bin" \
    OPEN_CAPTURE="$TMP_DIR/open-leave-after-unknown.txt" \
    CAPACITY_GUARD_SCRIPT=/usr/bin/true \
    bash "$PROJECT_DIR/scripts/ensure_workday_monitor.sh"
}

run_existing_block_case() {
  local state_path="$PROJECT_DIR/logs/presence_state.json"
  local report_capture="$TMP_DIR/report-existing-block.txt"
  printf '%s\n' '{"date":"2026-07-13","didArrive":false,"didLeave":false,"automationBlockedReason":"login_required"}' >"$state_path"
  : >"$report_capture"

  set +e
  PATH="$BIN_DIR:/usr/bin:/bin" \
    HOME="$TMP_DIR/home" \
    FAKE_OSASCRIPT_MODE=unexpected \
    REPORT_CAPTURE="$report_capture" \
    TIMECARD_REPORT_BIN="$TMP_DIR/report_timecard.sh" \
    TIMECARD_STATE_PATH="$state_path" \
    TIMECARD_EVENT=arrive \
    TODAY=2026-07-13 \
    bash "$PROJECT_DIR/scripts/punch_104_chrome.sh" >/dev/null 2>&1
  local exit_code="$?"
  set -e

  if [[ "$exit_code" -ne 26 ]]; then
    printf 'expected existing-block exit=26, got %s\n' "$exit_code" >&2
    return 1
  fi
  [[ ! -s "$report_capture" ]]
}

run_pause_case
run_lock_case
run_click_target_contract_case
run_ui_success_case
run_trusted_click_fallback_case
run_calendar_reconciliation_case
run_event_isolation_case
run_existing_block_case

printf '%s\n' 'punch failure control tests passed'
