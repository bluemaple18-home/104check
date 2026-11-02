#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
export TIMECARD_CALENDAR_POLL_INTERVAL_SECONDS=0
export TIMECARD_CALENDAR_POLL_ATTEMPTS=20
TMP_DIR="$(mktemp -d "${TMPDIR:-/tmp}/104check-punch-failure-test.XXXXXX")"
trap 'rc=$?; rm -rf "$TMP_DIR"; exit "$rc"' EXIT

PROJECT_DIR="$TMP_DIR/project"
BIN_DIR="$TMP_DIR/bin"
# 入口 helper 使用絕對路徑預設，不能只靠 PATH 隔離程序查詢／終止。
export PRESENCE_PGREP_BIN="$BIN_DIR/pgrep" PRESENCE_PKILL_BIN="$BIN_DIR/pkill"
mkdir -p "$PROJECT_DIR/scripts" "$PROJECT_DIR/logs" "$PROJECT_DIR/config" "$BIN_DIR"
cp "$ROOT_DIR/scripts/timecard_block.py" "$ROOT_DIR/scripts/104_home.applescript" "$PROJECT_DIR/scripts/"
# 子程序重設 PATH 時仍沿用呼叫測試的 Python。
ln -s "$(command -v python3)" "$BIN_DIR/python3"

cp "$ROOT_DIR/scripts/punch_104_chrome.sh" "$PROJECT_DIR/scripts/"
cp "$ROOT_DIR/scripts/inspect_104_dom.sh" "$PROJECT_DIR/scripts/"
cp "$ROOT_DIR/scripts/report_timecard_status.sh" "$PROJECT_DIR/scripts/"
cp "$ROOT_DIR/scripts/start_arrive_monitor.sh" "$PROJECT_DIR/scripts/"
cp "$ROOT_DIR/scripts/start_leave_monitor.sh" "$PROJECT_DIR/scripts/"
cp "$ROOT_DIR/scripts/ensure_workday_monitor.sh" "$PROJECT_DIR/scripts/"
cp "$ROOT_DIR/scripts/stop_mismatched_presence_monitor.sh" "$PROJECT_DIR/scripts/"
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

cat >"$BIN_DIR/sleep" <<'SH'
#!/usr/bin/env bash
exit 0
SH
chmod +x "$BIN_DIR/sleep"

cat >"$BIN_DIR/osascript" <<'SH'
#!/usr/bin/env bash
if [[ "$*" == *'set homeIDs to {}'* ]]; then
  printf '12345\n'
  exit
fi
if [[ "$*" == *inspect_104_dom* ]]; then
  "$0" timecard_104_calendar | python3 -c 'import json,sys; print(json.dumps({"calendar":json.load(sys.stdin)}))'
  exit
fi
if [[ "$*" == *timecard_104_calendar* ]]; then
  count_file="${OSASCRIPT_COUNTER_FILE:?}"
  calendar_counter="${count_file}.calendar"
  count=0
  [[ -f "$calendar_counter" ]] && count="$(cat "$calendar_counter")"
  count=$((count + 1))
  printf '%s\n' "$count" >"$calendar_counter"
  case "${FAKE_OSASCRIPT_MODE:-}" in
    calendar_append)
      python3 - "$APPEND_FIXTURE" "$count" <<'PY_APPEND'
import json, sys
fixture = json.load(open(sys.argv[1]))
print(json.dumps(fixture["before" if int(sys.argv[2]) <= 2 else "after"]))
PY_APPEND
      ;;
    baseline_calendar_probe_error_*|post_calendar_probe_error_*)
      click_count=0
      [[ -s "$count_file" ]] && click_count="$(cat "$count_file")"
      if [[ "$FAKE_OSASCRIPT_MODE" == baseline_* || "$click_count" -ge 1 ]]; then
        if [[ "$FAKE_OSASCRIPT_MODE" != *_no_stderr ]]; then
          prefix=""
          [[ "$FAKE_OSASCRIPT_MODE" == post_* ]] && prefix="post-click "
          if [[ "$FAKE_OSASCRIPT_MODE" == *_javascript_disabled_en ]]; then
            printf '%s\n' 'JavaScript from Apple Events is turned off' >&2
          elif [[ "$FAKE_OSASCRIPT_MODE" == *_javascript_disabled_zh ]]; then
            printf '%s\n' '透過 AppleScript 執行 JavaScript 的功能已關閉' >&2
          else
            printf '%s\n' "${prefix}calendar probe AppleScript failed" >&2
          fi
        fi
        exit 1
      fi
      printf '%s\n' '{"todayRowReady":true,"todayPunchReady":true,"todayTimes":["09:25"],"history":{"date":"2026-07-13","times":["09:25:00"],"arrive":"09:25:00","leave":null},"observedAt":"2026-07-13T01:27:01Z"}'
      ;;
    baseline_delayed_old)
      if [[ "$count" -le 20 ]]; then
        printf '%s\n' '{"todayRowReady":true,"todayPunchReady":false,"todayTimes":[],"history":null,"observedAt":"2026-07-13T01:27:01Z"}'
      else
        printf '%s\n' '{"todayRowReady":true,"todayPunchReady":true,"todayTimes":["09:27"],"history":{"date":"2026-07-13","times":["09:27:00"],"arrive":"09:27:00","leave":null},"observedAt":"2026-07-13T01:27:01Z"}'
      fi
      ;;
    calendar_delayed)
      if [[ "$count" -le 2 ]]; then
        printf '%s\n' '{"todayRowReady":true,"todayPunchReady":true,"todayTimes":["09:25"],"history":{"date":"2026-07-13","times":["09:25:00"],"arrive":"09:25:00","leave":null},"observedAt":"2026-07-13T01:27:01Z"}'
      elif [[ "$count" -eq 3 ]]; then
        printf '%s\n' '{"todayRowReady":true,"todayPunchReady":false,"todayTimes":[],"history":null,"observedAt":"2026-07-13T01:27:01Z"}'
      else
        printf '%s\n' '{"todayRowReady":true,"todayPunchReady":true,"todayTimes":["09:25","09:27"],"history":{"date":"2026-07-13","times":["09:25:00","09:27:00"],"arrive":"09:27:00","leave":null},"observedAt":"2026-07-13T01:27:01Z"}'
      fi
      ;;
    calendar_replacement)
      if [[ "$count" -le 2 ]]; then
        printf '%s\n' '{"todayRowReady":true,"todayPunchReady":true,"todayTimes":["09:25","13:39"],"history":{"date":"2026-07-13","times":["09:25:00","13:39:00"],"arrive":"13:39:00","leave":null},"observedAt":"2026-07-13T10:02:01Z"}'
      else
        printf '%s\n' '{"todayRowReady":true,"todayPunchReady":true,"todayTimes":["09:25","18:02"],"history":{"date":"2026-07-13","times":["09:25:00","18:02:00"],"arrive":"18:02:00","leave":null},"observedAt":"2026-07-13T10:02:01Z"}'
      fi
      ;;
    empty_today_then_recorded)
      if [[ "$count" -le 2 ]]; then
        printf '%s\n' '{"todayRowReady":true,"todayPunchReady":true,"todayTimes":[],"emptyDayDates":["2026-07-13"],"history":{"date":"2026-07-13","times":[],"arrive":null,"leave":null},"observedAt":"2026-07-13T01:27:01Z"}'
      else
        printf '%s\n' '{"todayRowReady":true,"todayPunchReady":true,"todayTimes":["09:27"],"history":{"date":"2026-07-13","times":["09:27:00"],"arrive":"09:27:00","leave":null},"observedAt":"2026-07-13T01:27:01Z"}'
      fi
      ;;
    empty_today_row_without_punch_then_recorded)
      click_count=0
      [[ -s "$count_file" ]] && click_count="$(cat "$count_file")"
      if [[ "$click_count" -ge 1 ]]; then
        printf '%s\n' '{"todayRowReady":true,"todayPunchReady":true,"todayTimes":["09:27"],"history":{"date":"2026-07-13","times":["09:27:00"],"arrive":"09:27:00","leave":null},"observedAt":"2026-07-13T01:27:01Z"}'
      else
        printf '%s\n' '{"todayRowReady":true,"todayPunchReady":false,"todayTimes":[],"emptyDayDates":["2026-07-13"],"history":{"date":"2026-07-13","times":[],"arrive":null,"leave":null},"observedAt":"2026-07-13T01:27:01Z"}'
      fi
      ;;
    delayed_empty_today_then_recorded)
      if [[ "$count" -eq 1 ]]; then
        printf '%s\n' '{"todayRowReady":true,"todayPunchReady":false,"todayTimes":[],"history":null,"observedAt":"2026-07-13T01:27:01Z"}'
      elif [[ "$count" -le 3 ]]; then
        printf '%s\n' '{"todayRowReady":true,"todayPunchReady":true,"todayTimes":[],"emptyDayDates":["2026-07-13"],"history":{"date":"2026-07-13","times":[],"arrive":null,"leave":null},"observedAt":"2026-07-13T01:27:01Z"}'
      else
        printf '%s\n' '{"todayRowReady":true,"todayPunchReady":true,"todayTimes":["09:27"],"history":{"date":"2026-07-13","times":["09:27:00"],"arrive":"09:27:00","leave":null},"observedAt":"2026-07-13T01:27:01Z"}'
      fi
      ;;
    late_post_click_recorded)
      if [[ "$count" -le 2 ]]; then
        printf '%s\n' '{"todayRowReady":true,"todayPunchReady":true,"todayTimes":["09:25"],"history":{"date":"2026-07-13","times":["09:25:00"],"arrive":"09:25:00","leave":null},"observedAt":"2026-07-13T01:27:01Z"}'
      elif [[ "$count" -le 10 ]]; then
        printf '%s\n' '{"todayRowReady":true,"todayPunchReady":false,"todayTimes":[],"history":null,"observedAt":"2026-07-13T01:27:01Z"}'
      else
        printf '%s\n' '{"todayRowReady":true,"todayPunchReady":true,"todayTimes":["09:25","18:02"],"history":{"date":"2026-07-13","times":["09:25:00","09:27:00"],"arrive":"09:27:00","leave":null},"observedAt":"2026-07-13T01:27:01Z"}'
      fi
      ;;
    confirm_optional)
      if [[ "$count" -le 2 ]]; then
        printf '%s\n' '{"todayRowReady":true,"todayPunchReady":true,"todayTimes":["09:25"],"history":{"date":"2026-07-13","times":["09:25:00"],"arrive":"09:25:00","leave":null},"observedAt":"2026-07-13T01:27:01Z"}'
      elif [[ "$count" -le 22 ]]; then
        printf '%s\n' '{"todayRowReady":true,"todayPunchReady":false,"todayTimes":[],"history":null,"observedAt":"2026-07-13T01:27:01Z"}'
      else
        printf '%s\n' '{"todayRowReady":true,"todayPunchReady":true,"todayTimes":["09:25","18:00"],"history":{"date":"2026-07-13","times":["09:25:00","09:27:00"],"arrive":"09:27:00","leave":null},"observedAt":"2026-07-13T01:27:01Z"}'
      fi
      ;;
    calendar_absent)
      printf '%s\n' '{"todayRowReady":true,"todayPunchReady":true,"todayTimes":["09:25"],"history":{"date":"2026-07-13","times":["09:25:00"],"arrive":"09:25:00","leave":null},"observedAt":"2026-07-13T01:27:01Z"}'
      ;;
    calendar_recorded_no_confirm)
      if [[ "$count" -le 2 ]]; then
        printf '%s\n' '{"todayRowReady":true,"todayPunchReady":true,"todayTimes":["09:25"],"history":{"date":"2026-07-13","times":["09:25:00"],"arrive":"09:25:00","leave":null},"observedAt":"2026-07-13T01:27:01Z"}'
      else
        printf '%s\n' '{"todayRowReady":true,"todayPunchReady":true,"todayTimes":["09:25","18:00"],"history":{"date":"2026-07-13","times":["09:25:00","09:27:00"],"arrive":"09:27:00","leave":null},"observedAt":"2026-07-13T01:27:01Z"}'
      fi
      ;;
    *)
      if [[ "$count" -le 2 ]]; then
        printf '%s\n' '{"todayRowReady":true,"todayPunchReady":true,"todayTimes":["09:25"],"history":{"date":"2026-07-13","times":["09:25:00"],"arrive":"09:25:00","leave":null},"observedAt":"2026-07-13T01:27:01Z"}'
      else
        printf '%s\n' '{"todayRowReady":true,"todayPunchReady":true,"todayTimes":["09:25","18:00"],"history":{"date":"2026-07-13","times":["09:25:00","09:27:00"],"arrive":"09:27:00","leave":null},"observedAt":"2026-07-13T01:27:01Z"}'
      fi
      ;;
  esac
  exit 0
fi
case "${FAKE_OSASCRIPT_MODE:-}" in
  calendar_append)
    count_file="${OSASCRIPT_COUNTER_FILE:?}"
    count=0
    [[ -s "$count_file" ]] && count="$(cat "$count_file")"
    count=$((count + 1))
    printf '%s\n' "$count" >"$count_file"
    if [[ "$count" -eq 1 ]]; then
      python3 -c 'import json,os; print(json.dumps(json.load(open(os.environ["APPEND_FIXTURE"]))["click"]))'
    else
      printf '%s\n' '{"closed":false,"reason":"no_confirmation_needed","dialogCount":0}'
    fi
    exit 0
    ;;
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
  success|post_calendar_probe_error_stderr|post_calendar_probe_error_no_stderr)
    count_file="${OSASCRIPT_COUNTER_FILE:?}"
    count=0
    [[ -f "$count_file" ]] && count="$(cat "$count_file")"
    count=$((count + 1))
    printf '%s\n' "$count" >"$count_file"
    if [[ "$count" -eq 1 ]]; then
      printf '%s\n' '{"url":"https://pro.104.com.tw/psc2","title":"104企業大師 - 私人秘書","event":"arrive","clicked":true,"clickedAt":"2026-07-13T01:26:59Z","reason":null,"candidates":[{"area":100}]}'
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
      printf '%s\n' '{"url":"https://pro.104.com.tw/psc2","title":"104企業大師 - 私人秘書","event":"arrive","clicked":true,"clickedAt":"2026-07-13T01:26:59Z","reason":null,"candidates":[{"area":100}]}'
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
      printf '%s\n' '{"url":"https://pro.104.com.tw/psc2","title":"104企業大師 - 私人秘書","event":"arrive","clicked":true,"clickedAt":"2026-07-13T01:26:59Z","reason":null,"clickPoint":{"x":500,"y":300},"candidates":[{"area":100}]}'
    elif [[ "$count" -eq 2 ]]; then
      printf '%s\n' '{"closed":false,"reason":"no_confirmation_needed","dialogCount":0}'
    elif [[ "$count" -le 7 ]]; then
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
      printf '%s\n' '{"url":"https://pro.104.com.tw/psc2","title":"104企業大師 - 私人秘書","event":"arrive","clicked":true,"clickedAt":"2026-07-13T01:26:59Z","reason":null,"candidates":[{"area":100}]}'
    elif [[ "$count" -eq 2 ]]; then
      printf '%s\n' '{"closed":false,"reason":"no_confirmation_needed","dialogCount":0}'
    else
      printf '%s\n' '{"reloaded":true,"calendarTimes":["09:25"]}'
    fi
    exit 0
    ;;
  calendar_delayed)
    count_file="${OSASCRIPT_COUNTER_FILE:?}"
    count=0
    [[ -f "$count_file" ]] && count="$(cat "$count_file")"
    count=$((count + 1))
    printf '%s\n' "$count" >"$count_file"
    if [[ "$count" -eq 1 ]]; then
      printf '%s\n' '{"url":"https://pro.104.com.tw/psc2","title":"104企業大師 - 私人秘書","event":"arrive","clicked":true,"clickedAt":"2026-07-13T01:26:59Z","reason":null,"candidates":[{"area":100}]}'
    elif [[ "$count" -eq 2 ]]; then
      printf '%s\n' '{"closed":false,"reason":"no_confirmation_needed","dialogCount":0}'
    elif [[ "$count" -eq 3 ]]; then
      printf '%s\n' '{"reloaded":true,"calendarTimes":[]}'
    else
      printf '%s\n' '{"reloaded":true,"calendarTimes":["09:27"]}'
    fi
    exit 0
    ;;
  calendar_replacement)
    count_file="${OSASCRIPT_COUNTER_FILE:?}"
    count=0
    [[ -f "$count_file" ]] && count="$(cat "$count_file")"
    count=$((count + 1))
    printf '%s\n' "$count" >"$count_file"
    if [[ "$count" -eq 1 ]]; then
      printf '%s\n' '{"url":"https://pro.104.com.tw/psc2","title":"104企業大師 - 私人秘書","event":"arrive","clicked":true,"clickedAt":"2026-07-13T01:26:59Z","reason":null,"candidates":[{"area":100}]}'
    else
      printf '%s\n' '{"closed":false,"reason":"no_confirmation_needed","dialogCount":0}'
    fi
    exit 0
    ;;
  empty_today_then_recorded|empty_today_row_without_punch_then_recorded)
    count_file="${OSASCRIPT_COUNTER_FILE:?}"
    count=0
    [[ -f "$count_file" ]] && count="$(cat "$count_file")"
    count=$((count + 1))
    printf '%s\n' "$count" >"$count_file"
    if [[ "$count" -eq 1 ]]; then
      printf '%s\n' '{"url":"https://pro.104.com.tw/psc2","title":"104企業大師 - 私人秘書","event":"arrive","clicked":true,"clickedAt":"2026-07-13T01:26:59Z","reason":null,"candidates":[{"area":100}]}'
    else
      printf '%s\n' '{"closed":false,"reason":"no_confirmation_needed","dialogCount":0}'
    fi
    exit 0
    ;;
  delayed_empty_today_then_recorded)
    count_file="${OSASCRIPT_COUNTER_FILE:?}"
    count=0
    [[ -f "$count_file" ]] && count="$(cat "$count_file")"
    count=$((count + 1))
    printf '%s\n' "$count" >"$count_file"
    if [[ "$count" -eq 1 ]]; then
      printf '%s\n' '{"url":"https://pro.104.com.tw/psc2","title":"104企業大師 - 私人秘書","event":"arrive","clicked":true,"clickedAt":"2026-07-13T01:26:59Z","reason":null,"candidates":[{"area":100}]}'
    else
      printf '%s\n' '{"closed":false,"reason":"no_confirmation_needed","dialogCount":0}'
    fi
    exit 0
    ;;
  late_post_click_recorded)
    count_file="${OSASCRIPT_COUNTER_FILE:?}"
    count=0
    [[ -f "$count_file" ]] && count="$(cat "$count_file")"
    count=$((count + 1))
    printf '%s\n' "$count" >"$count_file"
    if [[ "$count" -eq 1 ]]; then
      printf '%s\n' '{"url":"https://pro.104.com.tw/psc2","title":"104企業大師 - 私人秘書","event":"arrive","clicked":true,"clickedAt":"2026-07-13T01:26:59Z","reason":null,"candidates":[{"area":100}]}'
    else
      printf '%s\n' '{"closed":false,"reason":"no_confirmation_needed","dialogCount":0}'
    fi
    exit 0
    ;;
  baseline_delayed_old)
    count_file="${OSASCRIPT_COUNTER_FILE:?}"
    count=0
    [[ -f "$count_file" ]] && count="$(cat "$count_file")"
    count=$((count + 1))
    printf '%s\n' "$count" >"$count_file"
    if [[ "$count" -eq 1 ]]; then
      printf '%s\n' action >>"$ACTION_CAPTURE"
      printf '%s\n' '{"url":"https://pro.104.com.tw/psc2","title":"104企業大師 - 私人秘書","event":"arrive","clicked":true,"clickedAt":"2026-07-13T01:26:59Z","reason":null,"candidates":[{"area":100}]}'
    elif [[ "$count" -eq 2 ]]; then
      printf '%s\n' '{"closed":false,"reason":"no_confirmation_needed","dialogCount":0}'
    else
      printf '%s\n' '{"reloaded":true,"calendarTimes":["09:27"]}'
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
      printf '%s\n' '{"url":"https://pro.104.com.tw/psc2","title":"104企業大師 - 私人秘書","event":"arrive","clicked":true,"clickedAt":"2026-07-13T01:26:59Z","reason":null,"clickPoint":{"x":500,"y":300},"candidates":[{"area":100}]}'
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

run_timeout_no_second_click_case() {
  local report_capture="$TMP_DIR/report-trusted-fallback.txt"
  local counter_file="$TMP_DIR/osascript-trusted-fallback-count.txt"
  local click_capture="$TMP_DIR/trusted-click.txt"
  local result_log="$PROJECT_DIR/logs/104_punch.jsonl"
  local state_path="$PROJECT_DIR/logs/presence_state.json"
  : >"$report_capture"
  : >"$counter_file"
  : >"$click_capture"
  printf '%s\n' '{"date":"2026-07-13","didArrive":false,"didLeave":false}' >"$state_path"

  set +e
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
    bash "$PROJECT_DIR/scripts/punch_104_chrome.sh" >/dev/null 2>&1
  local exit_code="$?"
  set -e

  [[ "$exit_code" -eq 24 ]]
  [[ ! -s "$click_capture" ]]
  assert_last_log_field "$result_log" reason punch_outcome_unknown
  printf '%s\n' '{"date":"2026-07-13","didArrive":false,"didLeave":false}' >"$PROJECT_DIR/logs/presence_state.json"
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

run_delayed_calendar_reconciliation_case() {
  local report_capture="$TMP_DIR/report-calendar-delayed.txt"
  local counter_file="$TMP_DIR/osascript-calendar-delayed-count.txt"
  local result_log="$PROJECT_DIR/logs/104_punch.jsonl"
  : >"$report_capture"
  : >"$counter_file"

  PATH="$BIN_DIR:/usr/bin:/bin" \
    HOME="$TMP_DIR/home" \
    FAKE_OSASCRIPT_MODE=calendar_delayed \
    OSASCRIPT_COUNTER_FILE="$counter_file" \
    REPORT_CAPTURE="$report_capture" \
    TIMECARD_REPORT_BIN="$TMP_DIR/report_timecard.sh" \
    TIMECARD_STATE_PATH="$PROJECT_DIR/logs/presence_state.json" \
    TIMECARD_EVENT=arrive \
    TIMECARD_TIMESTAMP=2026-07-13T01:55:31Z \
    TODAY=2026-07-13 \
    bash "$PROJECT_DIR/scripts/punch_104_chrome.sh" >/dev/null

  [[ "$(cat "${counter_file}.calendar")" -ge 4 ]]
  assert_last_log_field "$result_log" status success
  assert_last_log_field "$result_log" verification calendar_recorded
}

run_automatic_append_case() {
  local event="$1" variant="$2" expected_exit="$3" automatic="${4:-true}"
  local fixture="$TMP_DIR/append.json" counter_file="$TMP_DIR/append-count.txt"
  local state_path="$PROJECT_DIR/logs/presence_state.json" result_log="$PROJECT_DIR/logs/104_punch.jsonl"
  : >"$counter_file"
  rm -f "${counter_file}.calendar"
  printf '%s\n' '{"date":"2026-10-21","didArrive":false,"didLeave":false}' >"$state_path"
  python3 - "$fixture" "$event" "$variant" <<'PY_APPEND'
import copy, json, sys
path, event, variant = sys.argv[1:]
before = {"todayRowReady": True, "todayPunchReady": True, "todayTimes": ["09:25"],
          "history": {"date": "2026-10-21", "times": ["09:25:00"], "arrive": "09:25:00", "leave": None},
          "observedAt": "2026-10-21T10:02:01Z"}
if variant in ("duplicates_kept", "duplicate_lost"):
    before["history"]["times"].append("09:25:00")
if variant == "stale_leave":
    before["history"]["times"].append("13:39:00")
    before["history"]["leave"] = "13:39:00"
after = copy.deepcopy(before)
history = after["history"]
history["times"].append("18:02:00")
if variant == "no_add": history["times"].pop()
if variant == "replacement": history["times"].remove("09:25:00")
if variant == "multi_add": history["times"].append("18:02:01")
if variant == "duplicate_lost": history["times"].remove("09:25:00")
if variant == "old_time_added": history["times"][-1] = "09:25:00"
if variant == "updated_leave": history["leave"] = "18:02:00"
if variant == "wrong_leave": history["leave"] = "17:00:00"
if variant == "changed_arrive": history["arrive"] = "18:02:00"
if variant == "cross_date": history["date"] = "2026-10-22"
after["todayTimes"] = [t[:5] for t in history["times"]]
click = {"clicked": True, "event": event, "clickedAt": "2026-10-21T10:01:59Z", "reason": None}
if variant == "before_click": click["clickedAt"] = "2026-10-21T10:02:01Z"
if variant == "after_observed": after["observedAt"] = "2026-10-21T10:01:59Z"
if variant == "cross_midnight": click["clickedAt"] = "2026-10-20T15:59:59Z"
with open(path, "w") as handle:
    json.dump({"before": before, "after": after, "click": click}, handle)
PY_APPEND
  set +e
  PATH="$BIN_DIR:/usr/bin:/bin" HOME="$TMP_DIR/home" \
    FAKE_OSASCRIPT_MODE=calendar_append APPEND_FIXTURE="$fixture" \
    OSASCRIPT_COUNTER_FILE="$counter_file" REPORT_CAPTURE="$TMP_DIR/report-append.txt" \
    TIMECARD_REPORT_BIN="$TMP_DIR/report_timecard.sh" TIMECARD_STATE_PATH="$state_path" \
    TIMECARD_EVENT="$event" TIMECARD_AUTOMATIC="$automatic" \
    TIMECARD_TIMESTAMP=2026-10-21T10:01:58Z TODAY=2026-10-21 \
    bash "$PROJECT_DIR/scripts/punch_104_chrome.sh" >"$TMP_DIR/append-output.txt" 2>&1
  local rc="$?"
  set -e
  [[ "$rc" -eq "$expected_exit" ]] || {
    printf '追加對帳 event=%s variant=%s automatic=%s 預期 exit=%s，實際=%s\n' "$event" "$variant" "$automatic" "$expected_exit" "$rc" >&2
    cat "$TMP_DIR/append-output.txt" >&2
    return 1
  }
  [[ "$(cat "$counter_file")" -eq 2 ]]
  if [[ "$expected_exit" -eq 0 ]]; then
    assert_last_log_field "$result_log" status success
    assert_last_log_field "$result_log" verification calendar_recorded
  else
    assert_last_log_field "$result_log" reason punch_outcome_unknown
    assert_last_log_field "$result_log" verification not_verified
  fi
  printf '追加對帳 PASS event=%s variant=%s automatic=%s exit=%s\n' "$event" "$variant" "$automatic" "$rc"
  printf '%s\n' '{"date":"2026-07-13","didArrive":false,"didLeave":false}' >"$state_path"
}

run_calendar_replacement_case() {
  local report_capture="$TMP_DIR/report-calendar-replacement.txt"
  local counter_file="$TMP_DIR/osascript-calendar-replacement-count.txt"
  local result_log="$PROJECT_DIR/logs/104_punch.jsonl"
  : >"$report_capture"
  : >"$counter_file"

  set +e
  PATH="$BIN_DIR:/usr/bin:/bin" \
    HOME="$TMP_DIR/home" \
    FAKE_OSASCRIPT_MODE=calendar_replacement \
    OSASCRIPT_COUNTER_FILE="$counter_file" \
    REPORT_CAPTURE="$report_capture" \
    TIMECARD_REPORT_BIN="$TMP_DIR/report_timecard.sh" \
    TIMECARD_STATE_PATH="$PROJECT_DIR/logs/presence_state.json" \
    TIMECARD_EVENT=arrive \
    TIMECARD_TIMESTAMP=2026-07-13T01:55:36Z \
    TODAY=2026-07-13 \
    bash "$PROJECT_DIR/scripts/punch_104_chrome.sh" >/dev/null
  local rc="$?"
  set -e

  [[ "$rc" -eq 24 ]] || { printf 'replacement 必須失敗，實際 exit=%s\n' "$rc" >&2; return 1; }
  assert_last_log_field "$result_log" status failure
  assert_last_log_field "$result_log" verification not_verified
  assert_last_log_field "$result_log" reason punch_outcome_unknown
  printf '%s\n' '{"date":"2026-07-13","didArrive":false,"didLeave":false}' >"$PROJECT_DIR/logs/presence_state.json"
}

run_empty_today_baseline_case() {
  local mode="${1:-empty_today_then_recorded}"
  local report_capture="$TMP_DIR/report-empty-today.txt"
  local counter_file="$TMP_DIR/osascript-empty-today-count.txt"
  local result_log="$PROJECT_DIR/logs/104_punch.jsonl"
  : >"$report_capture"
  : >"$counter_file"
  printf '%s\n' '{"date":"2026-07-13","didArrive":false,"didLeave":false}' >"$PROJECT_DIR/logs/presence_state.json"

  PATH="$BIN_DIR:/usr/bin:/bin" \
    HOME="$TMP_DIR/home" \
    FAKE_OSASCRIPT_MODE="$mode" \
    OSASCRIPT_COUNTER_FILE="$counter_file" \
    REPORT_CAPTURE="$report_capture" \
    TIMECARD_REPORT_BIN="$TMP_DIR/report_timecard.sh" \
    TIMECARD_STATE_PATH="$PROJECT_DIR/logs/presence_state.json" \
    TIMECARD_EVENT=arrive \
    TIMECARD_TIMESTAMP=2026-07-13T01:55:38Z \
    TODAY=2026-07-13 \
    bash "$PROJECT_DIR/scripts/punch_104_chrome.sh" >/dev/null

  [[ "$(cat "$counter_file")" -eq 2 ]]
  assert_last_log_field "$result_log" status success
  assert_last_log_field "$result_log" verification calendar_recorded
}

run_delayed_empty_today_baseline_case() {
  local report_capture="$TMP_DIR/report-delayed-empty-today.txt"
  local counter_file="$TMP_DIR/osascript-delayed-empty-today-count.txt"
  local result_log="$PROJECT_DIR/logs/104_punch.jsonl"
  : >"$report_capture"
  : >"$counter_file"

  PATH="$BIN_DIR:/usr/bin:/bin" HOME="$TMP_DIR/home" \
    FAKE_OSASCRIPT_MODE=delayed_empty_today_then_recorded OSASCRIPT_COUNTER_FILE="$counter_file" \
    REPORT_CAPTURE="$report_capture" TIMECARD_REPORT_BIN="$TMP_DIR/report_timecard.sh" \
    TIMECARD_STATE_PATH="$PROJECT_DIR/logs/presence_state.json" TIMECARD_EVENT=arrive \
    TIMECARD_TIMESTAMP=2026-07-13T01:55:39Z TODAY=2026-07-13 \
    bash "$PROJECT_DIR/scripts/punch_104_chrome.sh" >/dev/null

  [[ "$(cat "${counter_file}.calendar")" -ge 4 ]]
  assert_last_log_field "$result_log" status success
}

run_late_post_click_reconciliation_case() {
  local report_capture="$TMP_DIR/report-late-post-click.txt"
  local counter_file="$TMP_DIR/osascript-late-post-click-count.txt"
  local click_capture="$TMP_DIR/late-post-click.txt"
  local result_log="$PROJECT_DIR/logs/104_punch.jsonl"
  : >"$report_capture"
  : >"$counter_file"
  : >"$click_capture"

  PATH="$BIN_DIR:/usr/bin:/bin" HOME="$TMP_DIR/home" \
    FAKE_OSASCRIPT_MODE=late_post_click_recorded OSASCRIPT_COUNTER_FILE="$counter_file" \
    CLICK_CAPTURE="$click_capture" REPORT_CAPTURE="$report_capture" \
    TIMECARD_CLICK_SCREEN_POINT_SCRIPT="$TMP_DIR/click_screen_point.sh" \
    TIMECARD_REPORT_BIN="$TMP_DIR/report_timecard.sh" \
    TIMECARD_STATE_PATH="$PROJECT_DIR/logs/presence_state.json" TIMECARD_EVENT=arrive \
    TIMECARD_TIMESTAMP=2026-07-13T01:55:40Z TODAY=2026-07-13 \
    bash "$PROJECT_DIR/scripts/punch_104_chrome.sh" >/dev/null

  [[ "$(cat "${counter_file}.calendar")" -ge 11 ]]
  [[ ! -s "$click_capture" ]]
  [[ "$(cat "$counter_file")" -eq 2 ]]
  assert_last_log_field "$result_log" status success
}

run_baseline_delay_fail_closed_case() {
  local report_capture="$TMP_DIR/report-baseline-delayed.txt"
  local counter_file="$TMP_DIR/osascript-baseline-delayed-count.txt"
  local action_capture="$TMP_DIR/baseline-delayed-action.txt"
  local state_path="$PROJECT_DIR/logs/presence_state.json"
  : >"$report_capture"
  : >"$counter_file"
  : >"$action_capture"

  set +e
  PATH="$BIN_DIR:/usr/bin:/bin" \
    HOME="$TMP_DIR/home" \
    FAKE_OSASCRIPT_MODE=baseline_delayed_old \
    OSASCRIPT_COUNTER_FILE="$counter_file" \
    ACTION_CAPTURE="$action_capture" \
    REPORT_CAPTURE="$report_capture" \
    TIMECARD_REPORT_BIN="$TMP_DIR/report_timecard.sh" \
    TIMECARD_STATE_PATH="$state_path" \
    TIMECARD_EVENT=arrive \
    TIMECARD_TIMESTAMP=2026-07-13T01:55:41Z \
    TODAY=2026-07-13 \
    bash "$PROJECT_DIR/scripts/punch_104_chrome.sh" >/dev/null 2>&1
  local exit_code="$?"
  set -e

  [[ "$exit_code" -eq 25 ]]
  [[ ! -s "$action_capture" ]]
  assert_json_field "$state_path" automationBlockedArriveReason calendar_baseline_not_ready
  assert_json_field_absent "$state_path" automationBlockedReason
  python3 - "$PROJECT_DIR/logs/104_punch.jsonl" <<'PY_SNAPSHOT'
import json,sys
r=json.loads(open(sys.argv[1]).read().splitlines()[-1])
assert r['result'] == r['baseline']
assert r['result'].get('reason') != 'invalid_result_json'
PY_SNAPSHOT
  # 人工解除只清頁面鎖，不可清除未知結果／完成旗標。
  python3 - "$state_path" <<'PY_SCOPE_CLEAR'
import json,sys
p=sys.argv[1];s=json.load(open(p));s.update(automationBlockedLeaveReason='calendar_probe_error',punchOutcomeUnknownLeave=True,didArrive=True)
with open(p,'w') as h:json.dump(s,h)
PY_SCOPE_CLEAR
  TIMECARD_STATE_PATH="$state_path" TODAY=2026-07-13 bash "$PROJECT_DIR/scripts/clear_timecard_block.sh" >/dev/null
  assert_json_field_absent "$state_path" automationBlockedArriveReason
  assert_json_field_absent "$state_path" automationBlockedLeaveReason
  assert_json_field "$state_path" punchOutcomeUnknownLeave true
  assert_json_field "$state_path" didArrive true
  printf '%s\n' '{"date":"2026-07-13","didArrive":false,"didLeave":false}' >"$state_path"
}

# 前置／點擊後、stderr有／無共用執行樣板，個別斷言仍保留。
run_calendar_probe_error_case() {
  local mode="$1" expected_detail="$2"
  local report_capture="$TMP_DIR/report-$mode.txt"
  local counter_file="$TMP_DIR/osascript-$mode-count.txt"
  local action_capture="$TMP_DIR/$mode-action.txt"
  local state_path="$PROJECT_DIR/logs/presence_state.json"
  : >"$report_capture"
  : >"$counter_file"
  : >"$action_capture"
  printf '%s\n' '{"date":"2026-07-13","didArrive":false,"didLeave":false}' >"$state_path"

  set +e
  PATH="$BIN_DIR:/usr/bin:/bin" \
    HOME="$TMP_DIR/home" \
    FAKE_OSASCRIPT_MODE="$mode" \
    OSASCRIPT_COUNTER_FILE="$counter_file" \
    ACTION_CAPTURE="$action_capture" \
    CLICK_CAPTURE="$action_capture" \
    REPORT_CAPTURE="$report_capture" \
    TIMECARD_CLICK_SCREEN_POINT_SCRIPT="$TMP_DIR/click_screen_point.sh" \
    TIMECARD_REPORT_BIN="$TMP_DIR/report_timecard.sh" \
    TIMECARD_STATE_PATH="$state_path" \
    TIMECARD_EVENT=arrive \
    TIMECARD_TIMESTAMP=2026-07-13T01:55:42Z \
    TODAY=2026-07-13 \
    bash "$PROJECT_DIR/scripts/punch_104_chrome.sh" >/dev/null 2>&1
  local exit_code="$?"
  set -e

  [[ ! -s "$action_capture" ]]
  if [[ "$mode" == baseline_* ]]; then
    [[ ! -s "$counter_file" ]]
    if [[ "$mode" == *_javascript_disabled_* ]]; then
      [[ "$exit_code" -eq 20 ]]
      assert_json_field "$state_path" automationBlockedReason chrome_javascript_disabled
      assert_json_field_absent "$state_path" automationBlockedArriveReason
    else
      [[ "$exit_code" -eq 25 ]]
      assert_json_field "$state_path" automationBlockedArriveReason calendar_probe_error
    fi
  else
    [[ "$exit_code" -eq 24 && "$(cat "$counter_file")" -eq 2 ]]
    assert_json_field "$state_path" punchOutcomeUnknownArrive true
    assert_last_log_field "$PROJECT_DIR/logs/104_punch.jsonl" reason punch_outcome_unknown
  fi
  python3 - "$PROJECT_DIR/logs/104_punch.jsonl" "$expected_detail" "$mode" <<'PY_DETAIL'
import json
import sys

with open(sys.argv[1], encoding="utf-8") as handle:
    record = json.loads([line for line in handle if line.strip()][-1])
detail = record.get("detail", "")
assert sys.argv[2] in detail, record
if sys.argv[3].startswith("post_"):
    assert "未執行第二次點擊" in detail, record
PY_DETAIL
  printf '%s\n' '{"date":"2026-07-13","didArrive":false,"didLeave":false}' >"$state_path"
}

run_event_isolation_case() {
  local report_capture="$TMP_DIR/report-calendar-absent.txt"
  local counter_file="$TMP_DIR/osascript-calendar-absent-count.txt"
  local click_capture="$TMP_DIR/calendar-absent-click.txt"
  local state_path="$PROJECT_DIR/logs/presence_state.json"
  local result_log="$PROJECT_DIR/logs/104_punch.jsonl"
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
  [[ ! -s "$click_capture" ]]
  assert_json_field_absent "$state_path" automationBlockedReason
  assert_json_field "$state_path" punchOutcomeUnknownArrive true

  local first_osascript_count first_click_count
  first_osascript_count="$(cat "$counter_file")"
  first_click_count="$(wc -l <"$click_capture" | tr -d ' ')"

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
    TIMECARD_TIMESTAMP=2026-07-13T01:57:11Z \
    TODAY=2026-07-13 \
    bash "$PROJECT_DIR/scripts/punch_104_chrome.sh" >/dev/null 2>&1
  local second_exit_code="$?"
  set -e

  [[ "$second_exit_code" -eq 24 ]]
  [[ "$(cat "$counter_file")" == "$first_osascript_count" ]]
  [[ "$(wc -l <"$click_capture" | tr -d ' ')" == "$first_click_count" ]]
  python3 - "$result_log" <<'PY'
import json
import sys

with open(sys.argv[1], encoding="utf-8") as handle:
    entries = [json.loads(line) for line in handle if line.strip()]
last = entries[-1]
if last.get("reason") != "punch_outcome_unknown" or last.get("result", {}).get("clicked") is not False:
    raise SystemExit(f"unexpected retry record: {last}")
PY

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

run_calendar_applescript_syntax_case() {
  python3 - "$PROJECT_DIR/scripts/punch_104_chrome.sh" <<'PY'
import json
import subprocess
import sys
from pathlib import Path

source = Path(sys.argv[1]).read_text(encoding="utf-8")
calendar = source.split("calendar_snapshot() {", 1)[1].split("\n}", 1)[0]
line = next(line for line in calendar.splitlines() if "-e " in line and "reloaded" in line)
script = line.split("-e '", 1)[1].rsplit("'", 1)[0]
result = subprocess.run(
    ["/usr/bin/osascript", "-e", script],
    capture_output=True,
    text=True,
    check=False,
)
if result.returncode != 0:
    raise SystemExit(f"月曆探針的 AppleScript 語法錯誤：{result.stderr.strip()}")
if json.loads(result.stdout) != {"reloaded": False, "calendarTimes": []}:
    raise SystemExit(f"月曆探針返回值異常：{result.stdout.strip()}")
PY
}


run_calendar_applescript_syntax_case
run_pause_case
run_lock_case
run_click_target_contract_case
run_ui_success_case
run_timeout_no_second_click_case
run_calendar_reconciliation_case
run_delayed_calendar_reconciliation_case
for event in arrive leave; do
  for variant in stale_null stale_leave updated_leave duplicates_kept; do
    run_automatic_append_case "$event" "$variant" 0
  done
  for variant in no_add replacement multi_add duplicate_lost old_time_added wrong_leave changed_arrive cross_date before_click after_observed cross_midnight; do
    run_automatic_append_case "$event" "$variant" 24
  done
done
run_automatic_append_case manual stale_null 24
run_automatic_append_case manual updated_leave 0
run_automatic_append_case arrive stale_null 24 false
run_automatic_append_case leave stale_null 24 false
run_automatic_append_case unknown stale_null 24
run_calendar_replacement_case
run_empty_today_baseline_case
run_empty_today_baseline_case empty_today_row_without_punch_then_recorded
run_delayed_empty_today_baseline_case
run_late_post_click_reconciliation_case
run_baseline_delay_fail_closed_case
run_calendar_probe_error_case baseline_calendar_probe_error_stderr 'calendar probe AppleScript failed'
run_calendar_probe_error_case baseline_calendar_probe_error_no_stderr 'exit code=1'
run_calendar_probe_error_case baseline_calendar_probe_error_javascript_disabled_en 'JavaScript from Apple Events is turned off'
run_calendar_probe_error_case baseline_calendar_probe_error_javascript_disabled_zh '透過 AppleScript 執行 JavaScript 的功能已關閉'
run_calendar_probe_error_case post_calendar_probe_error_stderr 'post-click calendar probe AppleScript failed'
run_calendar_probe_error_case post_calendar_probe_error_no_stderr 'exit code=1'
run_event_isolation_case
run_existing_block_case

printf '%s\n' 'punch failure control tests passed'
