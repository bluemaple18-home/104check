#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
LOG_DIR="$PROJECT_DIR/logs"
mkdir -p "$LOG_DIR"

RAW_EVENT="${TIMECARD_EVENT:-manual}"
case "$RAW_EVENT" in
  arrive|manual|leave)
    EVENT="$RAW_EVENT"
    ;;
  leave_after_absent)
    EVENT="leave"
    ;;
  *)
    EVENT="manual"
    ;;
esac
TS="${TIMECARD_TIMESTAMP:-$(date -u +"%Y-%m-%dT%H:%M:%SZ")}"
URL="https://pro.104.com.tw/psc2"
RESULT_LOG="$LOG_DIR/104_punch.jsonl"
NOTIFY_SCRIPT="$SCRIPT_DIR/report_timecard_status.sh"
STATUS="failure"
REASON="script_error"
DETAIL=""
RESULT="{}"
CONFIRM_RESULT="{}"
JS_FILE=""
CONFIRM_JS_FILE=""
RESULT_WRITTEN=false

write_result() {
  python3 - "$RESULT_LOG" "$TS" "$EVENT" "$STATUS" "$REASON" "$DETAIL" "$RESULT" "$CONFIRM_RESULT" <<'PY'
import json
import sys

path, timestamp, event, status, reason, detail, result_raw, confirm_raw = sys.argv[1:]

try:
    result = json.loads(result_raw)
except Exception:
    result = {
        "clicked": False,
        "reason": "invalid_result_json",
        "raw": result_raw[-2000:],
    }

try:
    confirm = json.loads(confirm_raw)
except Exception:
    confirm = {
        "closed": False,
        "reason": "invalid_confirm_json",
        "raw": confirm_raw[-2000:],
    }

record = {
    "timestamp": timestamp,
    "event": event,
    "status": status,
    "reason": reason,
    "detail": detail,
    "result": result,
    "confirm": confirm,
}

with open(path, "a", encoding="utf-8") as file:
    file.write(json.dumps(record, ensure_ascii=False) + "\n")
PY
  RESULT_WRITTEN=true
}

write_fallback_result() {
  python3 - "$RESULT_LOG" "$TS" "$EVENT" "$STATUS" "$REASON" "$DETAIL" <<'PY'
import json
import sys

path, timestamp, event, status, reason, detail = sys.argv[1:]
record = {
    "timestamp": timestamp,
    "event": event,
    "status": status,
    "reason": reason,
    "detail": detail,
    "result": {
        "clicked": False,
        "reason": reason or "script_error",
        "detail": detail,
    },
    "confirm": {},
}

with open(path, "a", encoding="utf-8") as file:
    file.write(json.dumps(record, ensure_ascii=False) + "\n")
PY
  RESULT_WRITTEN=true
}

notify_result() {
  TIMECARD_STATUS="$STATUS" \
    TIMECARD_EVENT="$EVENT" \
    TIMECARD_TIMESTAMP="$TS" \
    TIMECARD_REASON="$REASON" \
    TIMECARD_DETAIL="$DETAIL" \
    bash "$NOTIFY_SCRIPT" >/dev/null 2>&1 || true
}

cleanup_files() {
  [[ -n "$JS_FILE" ]] && rm -f "$JS_FILE"
  [[ -n "$CONFIRM_JS_FILE" ]] && rm -f "$CONFIRM_JS_FILE"
}

on_exit() {
  local exit_code="$?"
  set +e
  if [[ "$RESULT_WRITTEN" != "true" ]]; then
    write_fallback_result
  fi
  notify_result
  cleanup_files
  exit "$exit_code"
}

trap on_exit EXIT

js_payload='
(() => {
  const punchText = "\u6253\u5361";
  const visible = (el) => {
    const rect = el.getBoundingClientRect();
    const style = window.getComputedStyle(el);
    return rect.width > 0 && rect.height > 0 && style.visibility !== "hidden" && style.display !== "none";
  };
  const textOf = (el) => (el.innerText || el.textContent || "").replace(/\s+/g, " ").trim();
  const result = {
    url: location.href,
    title: document.title,
    event: "'"$EVENT"'",
    clicked: false,
    reason: null,
    candidates: []
  };

  if (location.hostname.includes("bsignin.104.com.tw") || document.body.innerText.includes("登入")) {
    result.reason = "login_required";
    return JSON.stringify(result);
  }

  const nodes = Array.from(document.querySelectorAll("button, a, [role=button], div, span"));
  const candidates = nodes
    .filter((el) => textOf(el) === punchText && visible(el))
    .map((el) => {
      const rect = el.getBoundingClientRect();
      return { el, area: rect.width * rect.height, x: rect.x, y: rect.y, w: rect.width, h: rect.height };
    })
    .sort((a, b) => b.area - a.area);

  result.candidates = candidates.slice(0, 5).map(({ area, x, y, w, h }) => ({ area, x, y, w, h }));
  const target = candidates[0]?.el;
  if (!target) {
    result.reason = "button_not_found";
    return JSON.stringify(result);
  }

  const clickable = target.closest("button, a, [role=button]") || target;
  clickable.scrollIntoView({ block: "center", inline: "center" });
  clickable.click();

  result.clicked = true;
  result.afterUrl = location.href;
  result.afterTitle = document.title;
  result.afterTextSample = document.body.innerText.slice(0, 300);
  return JSON.stringify(result);
})()
'

close_dialog_payload='
(() => {
  const okText = "\u78ba\u5b9a";
  const visible = (el) => {
    const r = el.getBoundingClientRect();
    const s = getComputedStyle(el);
    return r.width > 0 && r.height > 0 && s.display !== "none" && s.visibility !== "hidden";
  };
  const textOf = (el) => (el.innerText || el.textContent || "").replace(/\s+/g, " ").trim();
  const candidates = Array.from(document.querySelectorAll("button, a, [role=button], .btn, span, div"))
    .filter((el) => visible(el) && textOf(el) === okText);
  const target = candidates.pop();
  if (!target) return JSON.stringify({ closed: false, reason: "confirm_not_found" });
  (target.closest("button, a, [role=button], .btn") || target).click();
  return JSON.stringify({ closed: true, text: textOf(target) });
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

JS_FILE="$(mktemp "${TMPDIR:-/tmp}/timecard_104_js.XXXXXX.js")"
CONFIRM_JS_FILE="$(mktemp "${TMPDIR:-/tmp}/timecard_104_confirm.XXXXXX.js")"
printf '%s' "$js_payload" > "$JS_FILE"
printf '%s' "$close_dialog_payload" > "$CONFIRM_JS_FILE"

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

sleep 3

CONFIRM_RESULT="$(
  osascript \
    -e 'set jsSource to read POSIX file "'"$CONFIRM_JS_FILE"'"' \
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
  python3 - "$RESULT" "$CONFIRM_RESULT" <<'PY'
import json
import sys

try:
    payload = json.loads(sys.argv[1])
except Exception:
    print("invalid_result_json")
    raise SystemExit

try:
    confirm = json.loads(sys.argv[2])
except Exception:
    print("invalid_confirm_json")
    raise SystemExit

if payload.get("clicked") is not True:
    print(str(payload.get("reason") or "not_clicked"))
elif confirm.get("closed") is not True:
    print(str(confirm.get("reason") or "confirm_not_closed"))
else:
    print("")
PY
)"

if [[ -z "$REASON" ]]; then
  STATUS="success"
  DETAIL="clicked=true"
else
  STATUS="failure"
  DETAIL="clicked=false"
fi

write_result
printf '%s\n' "$RESULT"
printf '%s\n' "$CONFIRM_RESULT"

if [[ "$STATUS" == "success" ]]; then
  exit 0
fi

exit 1
