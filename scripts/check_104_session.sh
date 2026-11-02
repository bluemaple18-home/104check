#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
LOG_DIR="$PROJECT_DIR/logs"
SESSION_LOG="$LOG_DIR/104_session_check.jsonl"
NOTIFY_SCRIPT="$SCRIPT_DIR/report_timecard_status.sh"
STATE_PATH="${TIMECARD_STATE_PATH:-$LOG_DIR/presence_state.json}"
LOCK_DIR="${TIMECARD_LOCK_DIR:-$LOG_DIR/.punch_104.lock}"
PRESENCE_PGREP_BIN="${PRESENCE_PGREP_BIN:-/usr/bin/pgrep}"
PRESENCE_PKILL_BIN="${PRESENCE_PKILL_BIN:-/usr/bin/pkill}"
URL="https://pro.104.com.tw/psc2"
TS="$(date -u +"%Y-%m-%dT%H:%M:%SZ")"
TODAY="${TODAY:-$(date +"%Y-%m-%d")}"
STATUS="failure"
REASON="script_error"
DETAIL=""
RESULT="{}"
JS_FILE=""
OSASCRIPT_ERROR_FILE=""
RESULT_WRITTEN=false
NOTIFY_ENABLED=true
LOCK_HELD=false

CHROME_DISABLED_EXIT=20
LOGIN_REQUIRED_EXIT=21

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

if skip_result="$(bash "$PROJECT_DIR/scripts/is_skip_date.sh" "$TODAY")"; then
  STATUS="skipped"
  REASON="skip_date"
  DETAIL="$skip_result"
  RESULT='{"skipped":true}'
  write_result
  printf 'session_check_skipped %s\n' "$skip_result"
  exit 0
fi

blocked_reason="$(
  if [[ -f "$STATE_PATH" ]]; then
    python3 - "$STATE_PATH" "$TODAY" <<'PY'
import json
import sys

path, today = sys.argv[1:]
try:
    with open(path, encoding="utf-8") as handle:
        state = json.load(handle)
except Exception:
    raise SystemExit

if state.get("date") == today:
    print(str(state.get("automationBlockedReason") or ""))
PY
  fi
)"
if [[ -n "$blocked_reason" ]]; then
  STATUS="skipped"
  REASON="automation_blocked"
  DETAIL="reason=$blocked_reason"
  RESULT='{"skipped":true}'
  write_result
  printf 'session_check_skipped automation_blocked reason=%s\n' "$blocked_reason"
  exit 0
fi

notify_result() {
  TIMECARD_EVENT="session_check" \
    TIMECARD_STATUS="$STATUS" \
    TIMECARD_TIMESTAMP="$TS" \
    TIMECARD_REASON="$REASON" \
    TIMECARD_DETAIL="$DETAIL" \
    bash "$NOTIFY_SCRIPT" >/dev/null 2>&1 || true
}

release_automation_lock() {
  if [[ "$LOCK_HELD" == "true" ]]; then
    rm -f "$LOCK_DIR/pid"
    rmdir "$LOCK_DIR" 2>/dev/null || true
    LOCK_HELD=false
  fi
}

acquire_automation_lock() {
  if mkdir "$LOCK_DIR" 2>/dev/null; then
    printf '%s\n' "$$" >"$LOCK_DIR/pid"
    LOCK_HELD=true
    return 0
  fi

  if [[ -f "$LOCK_DIR/pid" ]]; then
    lock_pid="$(cat "$LOCK_DIR/pid" 2>/dev/null || true)"
    if [[ "$lock_pid" =~ ^[0-9]+$ ]] && ! kill -0 "$lock_pid" 2>/dev/null; then
      rm -f "$LOCK_DIR/pid"
      rmdir "$LOCK_DIR" 2>/dev/null || true
      if mkdir "$LOCK_DIR" 2>/dev/null; then
        printf '%s\n' "$$" >"$LOCK_DIR/pid"
        LOCK_HELD=true
        return 0
      fi
    fi
  fi

  return 1
}

persist_automation_block() {
  local reason="$1"

  python3 - "$STATE_PATH" "$TODAY" "$reason" "$TS" <<'PY'
import json
import os
import sys

path, today, reason, blocked_at = sys.argv[1:]
state = {}
try:
    with open(path, encoding="utf-8") as handle:
        state = json.load(handle)
except Exception:
    pass

if state.get("date") != today:
    state = {"date": today, "didArrive": False, "didLeave": False}
state["automationBlockedReason"] = reason
state["automationBlockedAt"] = blocked_at

os.makedirs(os.path.dirname(path), exist_ok=True)
temporary = f"{path}.tmp"
with open(temporary, "w", encoding="utf-8") as handle:
    json.dump(state, handle, ensure_ascii=False)
    handle.write("\n")
os.replace(temporary, path)
PY
}

stop_active_monitor() {
  if "$PRESENCE_PGREP_BIN" -x presence-native >/dev/null 2>&1; then
    "$PRESENCE_PKILL_BIN" -x presence-native || true
  fi
}

cleanup_files() {
  [[ -n "$JS_FILE" ]] && rm -f "$JS_FILE"
  [[ -n "$OSASCRIPT_ERROR_FILE" ]] && rm -f "$OSASCRIPT_ERROR_FILE"
  release_automation_lock
}

on_exit() {
  local exit_code="$?"
  set +e
  if [[ "$RESULT_WRITTEN" != "true" ]]; then
    write_result
  fi
  if [[ "$STATUS" != "success" && "$NOTIFY_ENABLED" == "true" ]]; then
    notify_result
  fi
  cleanup_files
  exit "$exit_code"
}

trap on_exit EXIT

if ! acquire_automation_lock; then
  STATUS="skipped"
  REASON="automation_busy"
  DETAIL="另一個 Chrome 自動化程序仍在執行"
  RESULT='{"skipped":true}'
  NOTIFY_ENABLED=false
  write_result
  printf '%s\n' 'session_check_skipped automation_busy'
  exit 0
fi

bash "$PROJECT_DIR/scripts/prepare_chrome_for_timecard.sh" >/dev/null 2>&1 || true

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
  if (
    location.hostname.includes("bsignin.104.com.tw") ||
    location.pathname.includes("/signin") ||
    bodyText.includes("登入")
  ) {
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

JS_FILE="$(mktemp "${TMPDIR:-/tmp}/timecard_104_session.XXXXXX.js")"
OSASCRIPT_ERROR_FILE="$(mktemp "${TMPDIR:-/tmp}/timecard_104_session.XXXXXX.log")"
printf '%s' "$js_payload" > "$JS_FILE"

set +e
RESULT="$(
  osascript \
    -e "$(cat "$SCRIPT_DIR/104_home.applescript")" \
    -e 'set jsSource to read POSIX file "'"$JS_FILE"'"' \
    -e 'tell application "Google Chrome"' \
    -e 'set homeIDs to {}' \
    -e 'repeat with candidateWindow in windows' \
    -e 'repeat with candidateTab in tabs of candidateWindow' \
    -e 'if my isHomeURL(URL of candidateTab) then set end of homeIDs to id of candidateTab' \
    -e 'end repeat' \
    -e 'end repeat' \
    -e 'if (count of homeIDs) is not 1 then return "{\"reason\":\"home_tab_unavailable\"}"' \
    -e 'repeat with windowIndex from 1 to count of windows' \
    -e 'set w to window windowIndex' \
    -e 'repeat with tabIndex from 1 to count of tabs of w' \
    -e 'set t to tab tabIndex of w' \
    -e 'set tabUrl to URL of t' \
    -e 'if (id of t is item 1 of homeIDs) and (my isHomeURL(tabUrl)) then' \
    -e 'repeat 20 times' \
    -e 'if loading of t is false then exit repeat' \
    -e 'delay 1' \
    -e 'end repeat' \
    -e 'return execute t javascript jsSource' \
    -e 'end if' \
    -e 'end repeat' \
    -e 'end repeat' \
    -e 'return "{\"url\":null,\"title\":null,\"loginRequired\":false,\"hasPunchButton\":false,\"reason\":\"no_existing_pro_104_tab\"}"' \
    -e 'end tell' \
    2>"$OSASCRIPT_ERROR_FILE"
)"
osascript_exit="$?"
set -e

if [[ "$osascript_exit" -ne 0 ]]; then
  osascript_error="$(tail -c 2000 "$OSASCRIPT_ERROR_FILE")"
  if [[ "$osascript_error" == *"透過 AppleScript 執行 JavaScript 的功能已關閉"* ]] || \
    [[ "$osascript_error" == *"JavaScript from Apple Events is turned off"* ]]; then
    REASON="chrome_javascript_disabled"
    DETAIL='Chrome 壞掉：已關閉「允許 Apple 事件的 JavaScript」。請在 Chrome 開啟後執行 bash scripts/clear_timecard_block.sh；guard 會在下次巡檢恢復。'
    persist_automation_block "$REASON"
    stop_active_monitor
    write_result
    exit "$CHROME_DISABLED_EXIT"
  fi

  REASON="chrome_automation_failed"
  DETAIL="${osascript_error:-osascript exit=$osascript_exit}"
  write_result
  exit 1
fi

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
  # 與提交前相同，唯一出勤頁及穩定當日完整明細才算就緒。
  if readiness="$(bash "$SCRIPT_DIR/inspect_104_dom.sh" --ready 2>"$OSASCRIPT_ERROR_FILE")"; then
    STATUS="success"
    DETAIL="session_ready"
  else
    REASON="calendar_baseline_not_ready"
    DETAIL="出勤入口可讀，但當日完整明細尚未穩定；未提交。${readiness:-}"
  fi
elif [[ "$REASON" == "login_required" ]]; then
  DETAIL='104 登入失效：已停止自動打卡。請重新登入後執行 bash scripts/clear_timecard_block.sh；guard 會在下次巡檢恢復。'
  persist_automation_block "$REASON"
  stop_active_monitor
  write_result
  exit "$LOGIN_REQUIRED_EXIT"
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
