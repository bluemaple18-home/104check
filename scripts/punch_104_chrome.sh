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
  notify_result
  cleanup_files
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
  -e 'tell application "Google Chrome" to activate' \
  -e 'tell application "Google Chrome" to set URL of active tab of front window to "'"$URL"'"'

sleep 5

JS_FILE="$(mktemp "${TMPDIR:-/tmp}/timecard_104_js.XXXXXX.js")"
CONFIRM_JS_FILE="$(mktemp "${TMPDIR:-/tmp}/timecard_104_confirm.XXXXXX.js")"
printf '%s' "$js_payload" > "$JS_FILE"
printf '%s' "$close_dialog_payload" > "$CONFIRM_JS_FILE"

RESULT="$(
  osascript \
    -e 'set jsSource to read POSIX file "'"$JS_FILE"'"' \
    -e 'tell application "Google Chrome" to execute active tab of front window javascript jsSource'
)"

sleep 3

CONFIRM_RESULT="$(
  osascript \
    -e 'set jsSource to read POSIX file "'"$CONFIRM_JS_FILE"'"' \
    -e 'tell application "Google Chrome" to execute active tab of front window javascript jsSource'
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

if payload.get("clicked") is True:
    print("")
else:
    print(str(payload.get("reason") or "not_clicked"))
PY
)"

if [[ -z "$REASON" ]]; then
  STATUS="success"
  DETAIL="clicked=true"
else
  STATUS="failure"
  DETAIL="clicked=false"
fi

printf '{"timestamp":"%s","event":"%s","result":%s,"confirm":%s}\n' "$TS" "$EVENT" "$RESULT" "$CONFIRM_RESULT" >> "$RESULT_LOG"
printf '%s\n' "$RESULT"
printf '%s\n' "$CONFIRM_RESULT"
