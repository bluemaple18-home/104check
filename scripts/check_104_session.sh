#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
LOG_DIR="$PROJECT_DIR/logs"
SESSION_LOG="$LOG_DIR/104_session_check.jsonl"
NOTIFY_SCRIPT="$SCRIPT_DIR/report_timecard_status.sh"
URL="https://pro.104.com.tw/psc2"
TS="$(date -u +"%Y-%m-%dT%H:%M:%SZ")"
STATUS="failure"
REASON="script_error"
DETAIL=""
RESULT="{}"
JS_FILE=""
RESULT_WRITTEN=false

mkdir -p "$LOG_DIR"

write_result() {
  python3 - "$SESSION_LOG" "$TS" "$STATUS" "$REASON" "$DETAIL" "$RESULT" <<'PY'
import json
import sys

path, timestamp, status, reason, detail, result_raw = sys.argv[1:]
try:
    result = json.loads(result_raw)
except Exception:
    result = {"reason": "invalid_result_json", "raw": result_raw[-2000:]}

record = {
    "timestamp": timestamp,
    "status": status,
    "reason": reason,
    "detail": detail,
    "result": result,
}

with open(path, "a", encoding="utf-8") as file:
    file.write(json.dumps(record, ensure_ascii=False) + "\n")
PY
  RESULT_WRITTEN=true
}

notify_result() {
  TIMECARD_EVENT="session_check" \
    TIMECARD_STATUS="$STATUS" \
    TIMECARD_TIMESTAMP="$TS" \
    TIMECARD_REASON="$REASON" \
    TIMECARD_DETAIL="$DETAIL" \
    bash "$NOTIFY_SCRIPT" >/dev/null 2>&1 || true
}

cleanup_files() {
  [[ -n "$JS_FILE" ]] && rm -f "$JS_FILE"
}

on_exit() {
  local exit_code="$?"
  set +e
  if [[ "$RESULT_WRITTEN" != "true" ]]; then
    write_result
  fi
  if [[ "$STATUS" != "success" ]]; then
    notify_result
  fi
  cleanup_files
  exit "$exit_code"
}

trap on_exit EXIT

js_payload='
(() => {
  const visible = (el) => {
    const rect = el.getBoundingClientRect();
    const style = window.getComputedStyle(el);
    return rect.width > 0 && rect.height > 0 && style.visibility !== "hidden" && style.display !== "none";
  };
  const textOf = (el) => (el.innerText || el.textContent || "").replace(/\s+/g, " ").trim();
  const result = {
    url: location.href,
    title: document.title,
    loginRequired: false,
    hasPunchButton: false,
    reason: null
  };

  const bodyText = document.body ? document.body.innerText : "";
  if (location.hostname.includes("bsignin.104.com.tw") || bodyText.includes("登入")) {
    result.loginRequired = true;
    result.reason = "login_required";
    return JSON.stringify(result);
  }

  result.hasPunchButton = Array.from(document.querySelectorAll("button, a, [role=button], div, span"))
    .some((el) => visible(el) && textOf(el) === "\u6253\u5361");

  result.reason = result.hasPunchButton ? "session_ready" : "button_not_found";
  return JSON.stringify(result);
})()
'

osascript \
  -e 'tell application "Google Chrome"' \
  -e 'activate' \
  -e 'if (count of windows) is 0 then make new window' \
  -e 'set targetWindow to missing value' \
  -e 'repeat with windowIndex from 1 to count of windows' \
  -e 'set w to window windowIndex' \
  -e 'repeat with tabIndex from 1 to count of tabs of w' \
  -e 'set t to tab tabIndex of w' \
  -e 'set tabUrl to URL of t' \
  -e 'if tabUrl starts with "https://pro.104.com.tw/" or tabUrl starts with "https://bsignin.104.com.tw/" then' \
  -e 'set targetWindow to w' \
  -e 'set active tab index of w to tabIndex' \
  -e 'set index of w to 1' \
  -e 'exit repeat' \
  -e 'end if' \
  -e 'end repeat' \
  -e 'if targetWindow is not missing value then exit repeat' \
  -e 'end repeat' \
  -e 'if targetWindow is missing value then' \
  -e 'set targetWindow to front window' \
  -e 'make new tab at end of tabs of targetWindow with properties {URL:"'"$URL"'"}' \
  -e 'set active tab index of targetWindow to (count of tabs of targetWindow)' \
  -e 'set index of targetWindow to 1' \
  -e 'else' \
  -e 'set URL of active tab of targetWindow to "'"$URL"'"' \
  -e 'end if' \
  -e 'end tell'

sleep 5

JS_FILE="$(mktemp "${TMPDIR:-/tmp}/timecard_104_session.XXXXXX.js")"
printf '%s' "$js_payload" > "$JS_FILE"

RESULT="$(
  osascript \
    -e 'set jsSource to read POSIX file "'"$JS_FILE"'"' \
    -e 'tell application "Google Chrome"' \
    -e 'repeat with windowIndex from 1 to count of windows' \
    -e 'set w to window windowIndex' \
    -e 'repeat with tabIndex from 1 to count of tabs of w' \
    -e 'set t to tab tabIndex of w' \
    -e 'set tabUrl to URL of t' \
    -e 'if tabUrl starts with "https://pro.104.com.tw/" or tabUrl starts with "https://bsignin.104.com.tw/" then' \
    -e 'set active tab index of w to tabIndex' \
    -e 'set index of w to 1' \
    -e 'return execute t javascript jsSource' \
    -e 'end if' \
    -e 'end repeat' \
    -e 'end repeat' \
    -e 'error "104 tab not found"' \
    -e 'end tell'
)"

REASON="$(
  python3 - "$RESULT" <<'PY'
import json
import sys

try:
    payload = json.loads(sys.argv[1])
except Exception:
    print("invalid_result_json")
    raise SystemExit

print(str(payload.get("reason") or "unknown"))
PY
)"

if [[ "$REASON" == "session_ready" ]]; then
  STATUS="success"
  DETAIL="session_ready"
else
  STATUS="failure"
  DETAIL="$REASON"
fi

write_result
printf '%s\n' "$RESULT"

if [[ "$STATUS" == "success" ]]; then
  exit 0
fi

exit 1
