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
STATE_PATH="${TIMECARD_STATE_PATH:-$LOG_DIR/presence_state.json}"
TODAY="${TODAY:-$(date +"%Y-%m-%d")}"
LOCK_DIR="${TIMECARD_LOCK_DIR:-$LOG_DIR/.punch_104.lock}"
STATUS="failure"
REASON="script_error"
DETAIL=""
RESULT="{}"
CONFIRM_RESULT="{}"
BASELINE_RESULT="{}"
CALENDAR_RESULT="{}"
CALENDAR_BASELINE_ERROR=""
CALENDAR_RECONCILIATION_ERROR=""
JS_FILE=""
CONFIRM_JS_FILE=""
CALENDAR_JS_FILE=""
OSASCRIPT_ERROR_FILE=""
RESULT_WRITTEN=false
NOTIFY_ENABLED="${TIMECARD_NOTIFY_ENABLED:-true}"
LOCK_HELD=false
PUNCH_DISPATCHED=false
CALENDAR_POLL_INTERVAL_SECONDS="${TIMECARD_CALENDAR_POLL_INTERVAL_SECONDS:-1}"
CALENDAR_POLL_ATTEMPTS="${TIMECARD_CALENDAR_POLL_ATTEMPTS:-20}"

if [[ ! "$CALENDAR_POLL_INTERVAL_SECONDS" =~ ^[0-9]+$ ]]; then
  CALENDAR_POLL_INTERVAL_SECONDS=1
fi
if [[ ! "$CALENDAR_POLL_ATTEMPTS" =~ ^[1-9][0-9]*$ ]]; then
  CALENDAR_POLL_ATTEMPTS=20
fi

CHROME_DISABLED_EXIT=20
LOGIN_REQUIRED_EXIT=21
PAUSED_EXIT=22
LOCK_BUSY_EXIT=23
PUNCH_OUTCOME_UNKNOWN_EXIT=24
PAGE_CONTRACT_BROKEN_EXIT=25
AUTOMATION_BLOCKED_EXIT=26

write_result() {
  python3 - "$RESULT_LOG" "$TS" "$EVENT" "$STATUS" "$REASON" "$DETAIL" "$RESULT" "$CONFIRM_RESULT" "$BASELINE_RESULT" "$CALENDAR_RESULT" <<'PY'
import json
import sys

path, timestamp, event, status, reason, detail, result_raw, confirm_raw, baseline_raw, calendar_raw = sys.argv[1:]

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

if status == "skipped" and reason == "already_recorded":
    verification = "existing_recorded"
elif status == "skipped" and reason == "automatic_already_completed":
    verification = "automatic_recorded"
elif status == "success":
    verification = "calendar_recorded" if "calendar_recorded" in detail else ("ui_confirmation_only" if confirm.get("closed") is True else "ui_click_only")
else:
    verification = "not_verified"

record = {
    "timestamp": timestamp,
    "event": event,
    "status": status,
    "reason": reason,
    "detail": detail,
    "verification": verification,
    "result": result,
    "confirm": confirm,
}
for key, raw in (("baseline", baseline_raw), ("calendar", calendar_raw)):
    try:
        record[key] = json.loads(raw)
    except Exception:
        record[key] = {"reason": "invalid_snapshot_json"}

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
    "verification": "not_verified",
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

persist_automation_block() {
  local reason="$1"
  local blocked_at="$2"

  python3 - "$STATE_PATH" "$TODAY" "$reason" "$blocked_at" "$EVENT" <<'PY'
import json
import os
import sys

path, today, reason, blocked_at, event = sys.argv[1:]
payload = {}
try:
    with open(path, encoding="utf-8") as handle:
        payload = json.load(handle)
except Exception:
    pass

if payload.get("date") != today:
    payload = {
        "date": today,
        "didArrive": False,
        "didLeave": False,
    }

# 僅點擊前 baseline/probe 失敗可以限制於單一事件；其他保護仍是全域。
if reason in ("calendar_baseline_not_ready", "calendar_probe_error") and event in ("arrive", "leave"):
    payload["automationBlocked" + event.capitalize() + "Reason"] = reason
else:
    payload["automationBlockedReason"] = reason
    payload["automationBlockedAt"] = blocked_at

os.makedirs(os.path.dirname(path), exist_ok=True)
temporary = f"{path}.tmp"
with open(temporary, "w", encoding="utf-8") as handle:
    json.dump(payload, handle, ensure_ascii=False)
    handle.write("\n")
os.replace(temporary, path)
PY
}

persist_punch_outcome_unknown() {
  local occurred_at="$1"

  python3 - "$STATE_PATH" "$TODAY" "$EVENT" "$occurred_at" "${2:-true}" "${3:-false}" <<'PY'
import json
import os
import sys

path, today, event, occurred_at, unknown, completed = sys.argv[1:]
payload = {}
try:
    with open(path, encoding="utf-8") as handle:
        payload = json.load(handle)
except Exception:
    pass

if payload.get("date") != today:
    payload = {"date": today, "didArrive": False, "didLeave": False}

field = {
    "arrive": "punchOutcomeUnknownArrive",
    "leave": "punchOutcomeUnknownLeave",
}.get(event, "punchOutcomeUnknownManual")
if unknown == "true":
    payload[field] = True
    payload[f"{field}At"] = occurred_at
else:
    payload.pop(field, None)
    payload.pop(f"{field}At", None)
    if completed == "true" and event in ("arrive", "leave"):
        payload["didArrive" if event == "arrive" else "didLeave"] = True

os.makedirs(os.path.dirname(path), exist_ok=True)
temporary = f"{path}.tmp"
with open(temporary, "w", encoding="utf-8") as handle:
    json.dump(payload, handle, ensure_ascii=False)
    handle.write("\n")
os.replace(temporary, path)
PY
}

release_punch_lock() {
  if [[ "$LOCK_HELD" == "true" ]]; then
    rm -f "$LOCK_DIR/pid"
    rmdir "$LOCK_DIR" 2>/dev/null || true
    LOCK_HELD=false
  fi
}

acquire_punch_lock() {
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

cleanup_files() {
  [[ -n "$JS_FILE" ]] && rm -f "$JS_FILE"
  [[ -n "$CONFIRM_JS_FILE" ]] && rm -f "$CONFIRM_JS_FILE"
  [[ -n "$CALENDAR_JS_FILE" ]] && rm -f "$CALENDAR_JS_FILE"
  [[ -n "$OSASCRIPT_ERROR_FILE" ]] && rm -f "$OSASCRIPT_ERROR_FILE"
  release_punch_lock
}

on_exit() {
  local exit_code="$?"
  set +e
  if [[ "$PUNCH_DISPATCHED" == "true" && "$RESULT_WRITTEN" != "true" ]]; then
    STATUS="failure"
    REASON="punch_outcome_unknown"
    DETAIL="打卡派送後流程中止；保留結果不明保護，禁止自動重送。"
    RESULT='{"clicked":null,"reason":"punch_outcome_unknown"}'
    persist_punch_outcome_unknown "$TS"
    write_result
    exit_code="$PUNCH_OUTCOME_UNKNOWN_EXIT"
  fi
  if [[ "$RESULT_WRITTEN" != "true" ]]; then
    write_fallback_result
  fi
  if [[ "$NOTIFY_ENABLED" == "true" ]]; then
    notify_result
  fi
  cleanup_files
  exit "$exit_code"
}

trap on_exit EXIT
trap 'exit 143' TERM
trap 'exit 130' INT

if ! acquire_punch_lock; then
  STATUS="skipped"
  REASON="punch_in_progress"
  DETAIL="另一個打卡程序仍在執行"
  NOTIFY_ENABLED=false
  write_fallback_result
  exit "$LOCK_BUSY_EXIT"
fi

blocked_reason="$(
  if [[ -f "$STATE_PATH" ]]; then
    python3 - "$STATE_PATH" "$TODAY" "$EVENT" <<'PY'
import json
import sys

path, today, event = sys.argv[1:]
try:
    with open(path, encoding="utf-8") as handle:
        state = json.load(handle)
except Exception:
    raise SystemExit

if state.get("date") == today:
    reason = state.get("automationBlockedReason")
    if reason in ("calendar_baseline_not_ready", "calendar_probe_error"):
        at = state.get("automationBlockedAt")
        matches = [e for e in ("arrive", "leave") if at and state.get("last" + e.capitalize() + "AttemptAt") == at]
        if len(matches) == 1 and matches[0] != event:
            reason = None
    print(str(reason or state.get("automationBlocked" + event.capitalize() + "Reason") or ""))
PY
  fi
)"
if [[ -n "$blocked_reason" ]]; then
  STATUS="skipped"
  REASON="automation_blocked"
  DETAIL="reason=$blocked_reason"
  NOTIFY_ENABLED=false
  write_fallback_result
  exit "$AUTOMATION_BLOCKED_EXIT"
fi

event_outcome_unknown="$(
  if [[ -f "$STATE_PATH" ]]; then
    python3 - "$STATE_PATH" "$TODAY" "$EVENT" <<'PY'
import json
import sys

path, today, event = sys.argv[1:]
try:
    with open(path, encoding="utf-8") as handle:
        state = json.load(handle)
except Exception:
    raise SystemExit

field = {"arrive": "punchOutcomeUnknownArrive", "leave": "punchOutcomeUnknownLeave"}.get(event, "punchOutcomeUnknownManual")
if state.get("date") == today and state.get(field) is True:
    print("true")
PY
  fi
)"
if [[ "$event_outcome_unknown" == "true" ]]; then
  STATUS="skipped"
  REASON="punch_outcome_unknown"
  DETAIL="同一事件先前結果不明，已停止自動重送"
  NOTIFY_ENABLED=false
  write_fallback_result
  exit "$PUNCH_OUTCOME_UNKNOWN_EXIT"
fi

if [[ "${TIMECARD_AUTOMATIC:-false}" == "true" && ( "$EVENT" == "arrive" || "$EVENT" == "leave" ) ]]; then
  automatic_completed="$(python3 - "$STATE_PATH" "$TODAY" "$EVENT" <<'PY'
import json, sys
try:
    with open(sys.argv[1], encoding="utf-8") as handle:
        state = json.load(handle)
    field = "didArrive" if sys.argv[3] == "arrive" else "didLeave"
    print(str(state.get("date") == sys.argv[2] and state.get(field) is True).lower())
except (OSError, ValueError):
    print("false")
PY
  )"
  if [[ "$automatic_completed" == "true" ]]; then
    STATUS="skipped"
    REASON="automatic_already_completed"
    DETAIL="本系統今日已完成此自動事件；不再次打卡。"
    RESULT='{"clicked":false,"reason":"automatic_already_completed"}'
    NOTIFY_ENABLED=false
    write_result
    exit 0
  fi
fi

bash "$PROJECT_DIR/scripts/prepare_chrome_for_timecard.sh" >/dev/null 2>&1 || true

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

  if (
    location.hostname.includes("bsignin.104.com.tw") ||
    location.pathname.includes("/signin") ||
    document.body.innerText.includes("登入")
  ) {
    result.reason = "login_required";
    return JSON.stringify(result);
  }

  if (location.hostname !== "pro.104.com.tw" || !/^\/psc2\/?$/.test(location.pathname)) {
    result.reason = "unexpected_page";
    return JSON.stringify(result);
  }

  const nodes = Array.from(document.querySelectorAll("button, a, [role=button], .btn"));
  const candidates = nodes
    .filter((el) => textOf(el) === punchText && visible(el))
    .map((el) => {
      const rect = el.getBoundingClientRect();
      return {
        el,
        tag: el.tagName,
        cls: String(el.className || "").slice(0, 120),
        area: rect.width * rect.height,
        x: rect.x,
        y: rect.y,
        w: rect.width,
        h: rect.height
      };
    })
    .sort((a, b) => b.area - a.area);

  result.candidates = candidates.slice(0, 5).map(({ tag, cls, area, x, y, w, h }) => ({
    tag,
    cls,
    area,
    x,
    y,
    w,
    h
  }));
  const target = candidates[0]?.el;
  if (!target) {
    result.reason = "button_not_found";
    return JSON.stringify(result);
  }

  const clickable = target.closest("button, a, [role=button], .btn") || target;
  result.target = {
    tag: target.tagName,
    cls: String(target.className || "").slice(0, 120),
    clickableTag: clickable.tagName,
    clickableClass: String(clickable.className || "").slice(0, 120)
  };
  clickable.scrollIntoView({ block: "center", inline: "center" });
  const clickableRect = clickable.getBoundingClientRect();
  const horizontalChrome = Math.max(0, (window.outerWidth - window.innerWidth) / 2);
  const verticalChrome = Math.max(0, window.outerHeight - window.innerHeight);
  result.clickPoint = {
    x: Math.round(window.screenX + horizontalChrome + clickableRect.left + clickableRect.width / 2),
    y: Math.round(window.screenY + verticalChrome + clickableRect.top + clickableRect.height / 2)
  };
  result.clickedAt = new Date().toISOString();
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
  if (location.hostname !== "pro.104.com.tw" || !/^\/psc2\/?$/.test(location.pathname)) {
    return JSON.stringify({ closed: false, reason: "unexpected_page" });
  }
  const okTexts = new Set(["\u78ba\u5b9a", "\u78ba\u8a8d", "\u597d", "\u77e5\u9053\u4e86", "\u6211\u77e5\u9053\u4e86", "OK"]);
  const visible = (el) => {
    const r = el.getBoundingClientRect();
    const s = getComputedStyle(el);
    return r.width > 0 && r.height > 0 && s.display !== "none" && s.visibility !== "hidden";
  };
  const textOf = (el) => (el.innerText || el.textContent || "").replace(/\s+/g, " ").trim();
  // 104 的非同步 POST 尚在處理時，不關閉視窗或重新載入頁面。
  const widgets = Array.from(document.querySelectorAll(".PSC-ClockIn")).filter(visible);
  const pending = widgets.some((el) => textOf(el).includes("打卡中"));
  if (pending) {
    return JSON.stringify({ closed: false, pending: true, reason: "punch_request_pending" });
  }
  const dialogs = Array.from(document.querySelectorAll("[role=dialog], [aria-modal=true], .modal, .dialog, .swal2-container, .ant-modal, .el-dialog"))
    .filter(visible);
  const completedDialogs = dialogs.filter((dialog) => textOf(dialog).includes("打卡成功"));
  const candidates = completedDialogs.flatMap((dialog) => Array.from(dialog.querySelectorAll("button, a, [role=button], .btn, span, div")))
    .filter((el) => visible(el) && okTexts.has(textOf(el)));
  const target = candidates.pop();
  if (!target) {
    // 元件消失不代表請求完成；保持唯讀等待，不得重載或重送。
    if (!dialogs.length && !widgets.length) {
      return JSON.stringify({ closed: false, pending: true, reason: "punch_completion_unobserved" });
    }
    return JSON.stringify({
      closed: false,
      pending: false,
      reason: dialogs.length ? "confirm_action_not_found" : "no_confirmation_needed",
      dialogCount: dialogs.length
    });
  }
  (target.closest("button, a, [role=button], .btn") || target).click();
  return JSON.stringify({ closed: true, pending: false, reason: "punch_completed", text: textOf(target) });
})()
'

calendar_open_payload='
(() => {
  const expected = "__TIMECARD_TODAY__";
  const visible = (el) => {
    const rect = el.getBoundingClientRect();
    const style = getComputedStyle(el);
    return rect.width > 0 && rect.height > 0 && style.display !== "none" && style.visibility !== "hidden";
  };
  const views = Array.from(document.querySelectorAll(".dailyView")).filter(visible);
  if (views.length > 1) return;
  const date = views[0]?.querySelector(".viewDate");
  if (date && visible(date) && (date.innerText || "").trim().split(/\s/)[0] === expected.replace(/-/g, ".")) return;
  const rows = Array.from(document.querySelectorAll(".date.today")).filter(visible);
  const target = rows.length === 1 && rows[0].querySelector(".date-panel-text");
  // 只開月曆日期，不接觸網路打卡按鈕；完整年月日仍由後續明細驗證。
  if (target && visible(target) && (target.innerText || "").trim() === String(Number(expected.slice(-2)))) target.click();
})();
'

calendar_payload='
(() => {
  const timePattern = /\b(?:[01]?\d|2[0-3]):[0-5]\d\b/g;
  const visible = (el) => {
    const rect = el.getBoundingClientRect();
    const style = getComputedStyle(el);
    return rect.width > 0 && rect.height > 0 && style.display !== "none" && style.visibility !== "hidden";
  };
  const row = Array.from(document.querySelectorAll(".date.today")).find(visible);
  const punchPanels = row ? Array.from(row.querySelectorAll(".event-panel.punch")) : [];
  const todayTimes = [...new Set(punchPanels.flatMap((panel) => {
    const text = panel.getAttribute("title") || panel.innerText || "";
    return text.match(timePattern) || [];
  }))];
  // 日期與空白訊息必須來自同一個可見明細；月曆「未比對」不算空白證據。
  const emptyDayDates = Array.from(document.querySelectorAll(".dailyView"))
    .filter(visible).flatMap((view) => {
      const date = view.querySelector(".viewDate");
      const section = view.querySelector(".clockInSection");
      if (!date || !section || !visible(date) || !visible(section)) return [];
      const match = (date.innerText || "").trim().match(/^(\d{4})\.(\d{2})\.(\d{2})(?:\s|$)/);
      const text = section.innerText || "";
      return match && text.includes("本日無打卡資料") && !text.match(timePattern)
        ? [match.slice(1).join("-")] : [];
    });
  // 月曆只有分鐘摘要；驗證只使用同一可見當日明細的完整秒級歷程。
  const views = Array.from(document.querySelectorAll(".dailyView")).filter(visible);
  let history = null;
  if (views.length === 1) {
    const view = views[0];
    const date = view.querySelector(".viewDate");
    const section = view.querySelector(".clockInSection");
    const match = date && visible(date) && (date.innerText || "").trim().match(/^(\d{4})\.(\d{2})\.(\d{2})(?:\s|$)/);
    if (match && section && visible(section)) {
      const day = match.slice(1).join("-");
      const timePattern = /^(?:[01]\d|2[0-3]):[0-5]\d:[0-5]\d$/;
      const items = Array.from(section.querySelectorAll(".timeList .timeItem"));
      const times = items.map((item) => {
        const time = item.querySelector(".time");
        return visible(item) && time && visible(time) ? (time.innerText || "").trim() : "";
      });
      const clockIn = section.querySelector(".clockIn .time");
      const clockOut = section.querySelector(".clockOut .time");
      const arrive = clockIn && visible(clockIn) ? (clockIn.innerText || "").trim() : null;
      const leave = clockOut && visible(clockOut) ? (clockOut.innerText || "").trim() : null;
      const empty = emptyDayDates.includes(day) && !items.length;
      const slotsValid = [arrive, leave].every((time) => time === "未打卡" || timePattern.test(time));
      if ((empty && !todayTimes.length && [arrive, leave].every((time) => time === "未打卡")) ||
          (!emptyDayDates.includes(day) && times.length && times.every((time) => timePattern.test(time)) && slotsValid &&
           [arrive, leave].every((time) => time === "未打卡" || times.includes(time)))) {
        history = { date: day, times, arrive: arrive === "未打卡" ? null : arrive, leave: leave === "未打卡" ? null : leave };
      }
    }
  }
  return JSON.stringify({
    todayRowReady: Boolean(row),
    todayPunchReady: punchPanels.length > 0,
    todayTimes,
    emptyDayDates,
    history,
    observedAt: new Date().toISOString(),
    todayRowText: (row?.innerText || "").slice(0, 500)
  });
})()
'

JS_FILE="$(mktemp "${TMPDIR:-/tmp}/timecard_104_js.XXXXXX")"
CONFIRM_JS_FILE="$(mktemp "${TMPDIR:-/tmp}/timecard_104_confirm.XXXXXX")"
CALENDAR_JS_FILE="$(mktemp "${TMPDIR:-/tmp}/timecard_104_calendar.XXXXXX")"
OSASCRIPT_ERROR_FILE="$(mktemp "${TMPDIR:-/tmp}/timecard_104_osascript.XXXXXX")"
printf '%s' "$js_payload" > "$JS_FILE"
printf '%s' "$close_dialog_payload" > "$CONFIRM_JS_FILE"
printf '%s\n%s' "${calendar_open_payload//__TIMECARD_TODAY__/$TODAY}" "$calendar_payload" > "$CALENDAR_JS_FILE"

calendar_snapshot() {
  local reload="$1"

  osascript \
      -e 'set jsSource to read POSIX file "'"$CALENDAR_JS_FILE"'" as «class utf8»' \
      -e 'considering case' \
      -e 'tell application "Google Chrome"' \
      -e 'repeat with windowIndex from 1 to count of windows' \
      -e 'set w to window windowIndex' \
      -e 'repeat with tabIndex from 1 to count of tabs of w' \
      -e 'set t to tab tabIndex of w' \
      -e 'set tabUrl to URL of t' \
      -e 'if (id of t as text) is "'"$TARGET_TAB_ID"'" and (tabUrl is "https://pro.104.com.tw/psc2" or tabUrl is "https://pro.104.com.tw/psc2/" or tabUrl is "https://pro.104.com.tw/psc2?m=b" or tabUrl is "https://pro.104.com.tw/psc2/?m=b") then' \
    -e 'set t to tab id "'"$TARGET_TAB_ID"'" of w' \
      -e 'if "'"$reload"'" = "true" then set URL of t to tabUrl' \
      -e 'repeat 20 times' \
      -e 'if loading of t is false then exit repeat' \
      -e 'delay 1' \
      -e 'end repeat' \
      -e 'return execute t javascript jsSource' \
      -e 'end if' \
      -e 'end repeat' \
      -e 'end repeat' \
      -e 'return "{\"reloaded\":false,\"calendarTimes\":[]}"' \
      -e 'end tell' \
      -e 'end considering'
}

calendar_reconciled() {
  local attempt reload calendar_exit calendar_valid calendar_recorded calendar_stderr

  CALENDAR_RECONCILIATION_ERROR=""

  for ((attempt = 1; attempt <= CALENDAR_POLL_ATTEMPTS; attempt++)); do
    reload=false
    # 只有明確成功回應才允許首次重載；元件恢復或無視窗都不足以證明完成。
    [[ "$attempt" -eq 1 && "${confirm_reason:-}" == "punch_completed" ]] && reload=true
    printf '' >"$OSASCRIPT_ERROR_FILE"
    set +e
    if [[ "${confirm_reason:-}" == "no_confirmation_needed" ]]; then
      # 原頁面可能保留打卡前快取；另開唯讀明細，不干擾原元件或再次點擊。
      CALENDAR_RESULT="$(TIMECARD_TARGET_TAB_ID="$TARGET_TAB_ID" bash "$SCRIPT_DIR/inspect_104_dom.sh" --fresh 2>"$OSASCRIPT_ERROR_FILE" |
        python3 -c 'import json,sys; print(json.dumps(json.load(sys.stdin)["calendar"]))' 2>>"$OSASCRIPT_ERROR_FILE")"
    else
      CALENDAR_RESULT="$(calendar_snapshot "$reload" 2>"$OSASCRIPT_ERROR_FILE")"
    fi
    calendar_exit="$?"
    set -e

    if [[ "$calendar_exit" -ne 0 ]]; then
      calendar_stderr="$(tail -c 2000 "$OSASCRIPT_ERROR_FILE")"
      CALENDAR_RECONCILIATION_ERROR="exit code=$calendar_exit${calendar_stderr:+; stderr=$calendar_stderr}"
      return 1
    fi
    IFS=$'\t' read -r calendar_valid calendar_recorded < <(
    python3 - "$BASELINE_RESULT" "$CALENDAR_RESULT" "$RESULT" "$EVENT" "$TODAY" "${TIMECARD_AUTOMATIC:-false}" <<'PY'
from collections import Counter
from datetime import datetime
import json
import sys
from zoneinfo import ZoneInfo

try:
    before_payload = json.loads(sys.argv[1])
    after_payload = json.loads(sys.argv[2])
    before = before_payload["history"]
    after = after_payload["history"]
    event, today = sys.argv[4:6]
    automatic_event = sys.argv[6] == "true" and event in ("arrive", "leave")
    if event not in ("arrive", "leave", "manual") or not before["date"] == after["date"] == today:
        raise ValueError("事件或日期無法確認")
    old, new = Counter(before["times"]), Counter(after["times"])
    added = list((new - old).elements())
    if old - new or len(added) != 1 or added[0] in old:
        raise ValueError("歷程未保留或非單一新增")
    if event == "manual":
        matched = [key for key in ("arrive", "leave") if after[key] == added[0] and before[key] != after[key]]
        if len(matched) != 1:
            raise ValueError("手動事件無法唯一對應到上下班欄位")
        event = matched[0]
    other = "leave" if event == "arrive" else "arrive"
    if automatic_event and before["arrive"] is not None:
        # 自動事件由 BLE 決定；完整歷程證明追加，摘要下班可尚未更新或等於新增時間。
        if after["arrive"] != before["arrive"] or after["leave"] not in (before["leave"], added[0]):
            raise ValueError("追加紀錄與首筆上班及下班摘要不一致")
    elif after[event] != added[0] or before[event] == after[event] or before[other] != after[other]:
        raise ValueError("新增紀錄與事件欄位不一致")
    # 不以事件起始 TS 代替點擊；以 104 紀錄提供的秒精度比較，不額外放寬時間窗。
    clicked = datetime.fromisoformat(json.loads(sys.argv[3])["clickedAt"].replace("Z", "+00:00"))
    observed = datetime.fromisoformat(after_payload["observedAt"].replace("Z", "+00:00"))
    zone = ZoneInfo("Asia/Taipei")
    recorded = datetime.strptime(today + "T" + added[0], "%Y-%m-%dT%H:%M:%S").replace(tzinfo=zone)
    if clicked.utcoffset() is None or observed.utcoffset() is None:
        raise ValueError("缺少時區")
    if observed < clicked or not clicked.astimezone(zone).date() == observed.astimezone(zone).date() == recorded.date() or not clicked.replace(microsecond=0) <= recorded <= observed:
        raise ValueError("紀錄不在本次當日點擊視窗")
except Exception:
    print("false\tfalse")
    raise SystemExit

print("true\ttrue")
PY
    )
    if [[ "$calendar_valid" == "true" && "$calendar_recorded" == "true" ]]; then
      return 0
    fi
    [[ "$attempt" -eq "$CALENDAR_POLL_ATTEMPTS" ]] || sleep "$CALENDAR_POLL_INTERVAL_SECONDS"
  done

  return 1
}

calendar_baseline_ready() {
  local attempt reload calendar_exit baseline_valid baseline_ready baseline_times calendar_stderr previous_times="" previous_ready=false

  for ((attempt = 1; attempt <= CALENDAR_POLL_ATTEMPTS; attempt++)); do
    # 尚未點打卡時先刷新一次，避免跨日常駐頁仍把昨天標成 today。
    reload=false
    [[ "$attempt" -eq 1 ]] && reload=true
    printf '' >"$OSASCRIPT_ERROR_FILE"
    set +e
    BASELINE_RESULT="$(calendar_snapshot "$reload" 2>"$OSASCRIPT_ERROR_FILE")"
    calendar_exit="$?"
    set -e
    if [[ "$calendar_exit" -ne 0 ]]; then
      calendar_stderr="$(tail -c 2000 "$OSASCRIPT_ERROR_FILE")"
      CALENDAR_BASELINE_ERROR="exit code=$calendar_exit${calendar_stderr:+; stderr=$calendar_stderr}"
      return 1
    fi
    IFS=$'\t' read -r baseline_valid baseline_ready baseline_times < <(
      python3 - "$BASELINE_RESULT" "$TODAY" <<'PY'
import json
import sys

try:
    payload = json.loads(sys.argv[1])
    history = payload.get("history")
    ready = isinstance(history, dict) and history.get("date") == sys.argv[2] and isinstance(history.get("times"), list)
    print(f"true\t{str(ready).lower()}\t{json.dumps(history if ready else None, sort_keys=True)}")
except Exception:
    print("false\tfalse\t[]")
PY
    )
    if [[ "$baseline_valid" == "true" && "$baseline_ready" == "true" && "$previous_ready" == "true" && "$baseline_times" == "$previous_times" ]]; then
      return 0
    fi
    if [[ "$baseline_valid" == "true" && "$baseline_ready" == "true" ]]; then
      previous_times="$baseline_times"
      previous_ready=true
    else
      previous_times=""
      previous_ready=false
    fi
    [[ "$attempt" -eq "$CALENDAR_POLL_ATTEMPTS" ]] || sleep "$CALENDAR_POLL_INTERVAL_SECONDS"
  done
  return 1
}

if skip_result="$(bash "$PROJECT_DIR/scripts/is_skip_date.sh" "$TODAY")"; then
  STATUS="skipped"
  REASON="skip_date"
  DETAIL="$skip_result"
  NOTIFY_ENABLED=false
  write_fallback_result
  exit "$PAUSED_EXIT"
fi

# 在任何頁面讀取／點擊前固定分頁；後續不按分頁順序重新猜測。
if ! TARGET_TAB_ID="$(bash "$SCRIPT_DIR/inspect_104_dom.sh" --resolve-only 2>"$OSASCRIPT_ERROR_FILE")" || [[ ! "$TARGET_TAB_ID" =~ ^[0-9]+$ ]]; then
  REASON="home_tab_unavailable"
  DETAIL="104 出勤首頁不存在或不唯一；未執行打卡。$(tail -c 1000 "$OSASCRIPT_ERROR_FILE")"
  write_result
  exit "$PAGE_CONTRACT_BROKEN_EXIT"
fi

if ! calendar_baseline_ready; then
  if [[ "$CALENDAR_BASELINE_ERROR" == *"JavaScript from Apple Events is turned off"* || "$CALENDAR_BASELINE_ERROR" == *"透過 AppleScript 執行 JavaScript 的功能已關閉"* ]]; then
    REASON="chrome_javascript_disabled"
    DETAIL="Chrome 未允許 Apple 事件 JavaScript；點擊前停止，保留全域保護。$CALENDAR_BASELINE_ERROR"
    persist_automation_block "$REASON" "$TS"
    write_result
    exit "$CHROME_DISABLED_EXIT"
  fi
  if [[ -n "$CALENDAR_BASELINE_ERROR" ]]; then
    REASON="calendar_probe_error"
    DETAIL="104 今天出勤列探針執行失敗；未執行打卡或原生備援。錯誤：$CALENDAR_BASELINE_ERROR"
  else
    REASON="calendar_baseline_not_ready"
    DETAIL="104 今日完整歷程尚未穩定載入，或缺乏可見今日明細的「本日無打卡資料」證據；未執行打卡或原生備援。"
    # 保留最後一筆唯讀頁面快照，供定位 DOM 變更或載入異常。
    RESULT="$BASELINE_RESULT"
  fi
  persist_automation_block "$REASON" "$TS"
  write_result
  exit "$PAGE_CONTRACT_BROKEN_EXIT"
fi

# 僅供明確禁止新增的唯讀驗證；正常自動事件不因手動紀錄跳過。
if [[ "${TIMECARD_EXISTING_ONLY:-false}" == "true" && "${TIMECARD_AUTOMATIC:-false}" == "true" && ( "$EVENT" == "arrive" || "$EVENT" == "leave" ) ]]; then
  existing_recorded="$(python3 - "$BASELINE_RESULT" "$TODAY" "$EVENT" <<'PY'
import json
import re
import sys

history = json.loads(sys.argv[1]).get("history") or {}
value = history.get(sys.argv[3])
print(str(history.get("date") == sys.argv[2] and isinstance(value, str)
          and re.fullmatch(r"(?:[01]\d|2[0-3]):[0-5]\d:[0-5]\d", value) is not None
          and value in history.get("times", [])).lower())
PY
  )"
  if [[ "$existing_recorded" == "true" ]]; then
    STATUS="skipped"
    REASON="already_recorded"
    DETAIL="當日完整歷程已核對本事件既有紀錄；未新增打卡。"
    RESULT='{"clicked":false,"reason":"already_recorded"}'
    CALENDAR_RESULT="$BASELINE_RESULT"
    NOTIFY_ENABLED=false
    write_result
    exit 0
  fi
fi

# 實機去重驗證不可退回真實點擊；既有欄位讀不到就停止。
if [[ "${TIMECARD_EXISTING_ONLY:-false}" == "true" ]]; then
  STATUS="failure"
  REASON="existing_record_required"
  DETAIL="本輪僅驗證既有紀錄；未證明本事件紀錄，停止且不新增打卡。"
  RESULT='{"clicked":false,"reason":"existing_record_required"}'
  NOTIFY_ENABLED=false
  write_result
  exit "$PAGE_CONTRACT_BROKEN_EXIT"
fi

# 在可能點擊前先落盤；即使 SIGKILL 無法執行 trap，也不會失去重送保護。
PUNCH_DISPATCHED=true
persist_punch_outcome_unknown "$TS"
set +e
RESULT="$(
  osascript \
    -e 'set jsSource to read POSIX file "'"$JS_FILE"'" as «class utf8»' \
    -e 'considering case' \
    -e 'tell application "Google Chrome"' \
    -e 'repeat with windowIndex from 1 to count of windows' \
    -e 'set w to window windowIndex' \
    -e 'repeat with tabIndex from 1 to count of tabs of w' \
    -e 'set t to tab tabIndex of w' \
    -e 'set tabUrl to URL of t' \
    -e 'if (id of t as text) is "'"$TARGET_TAB_ID"'" and (tabUrl is "https://pro.104.com.tw/psc2" or tabUrl is "https://pro.104.com.tw/psc2/" or tabUrl is "https://pro.104.com.tw/psc2?m=b" or tabUrl is "https://pro.104.com.tw/psc2/?m=b") then' \
    -e 'set t to tab id "'"$TARGET_TAB_ID"'" of w' \
    -e 'repeat 20 times' \
    -e 'if loading of t is false then exit repeat' \
    -e 'delay 1' \
    -e 'end repeat' \
    -e 'repeat with focusIndex from 1 to count of tabs of w' \
    -e 'if (id of tab focusIndex of w as text) is "'"$TARGET_TAB_ID"'" then' \
    -e 'set active tab index of w to focusIndex' \
    -e 'exit repeat' \
    -e 'end if' \
    -e 'end repeat' \
    -e 'set index of w to 1' \
    -e 'return execute t javascript jsSource' \
    -e 'end if' \
    -e 'end repeat' \
    -e 'end repeat' \
    -e 'error "104 pinned home tab unavailable"' \
    -e 'end tell' \
    -e 'end considering' \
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
    persist_automation_block "$REASON" "$TS"
    persist_punch_outcome_unknown "$TS" false
    PUNCH_DISPATCHED=false
    write_fallback_result
    exit "$CHROME_DISABLED_EXIT"
  fi

  REASON="punch_outcome_unknown"
  DETAIL="104 打卡結果不明：Chrome 自動化失敗，無法確認是否已點擊；已停止自動重試，請人工查看 104。${osascript_error:+ 錯誤：$osascript_error}"
  persist_punch_outcome_unknown "$TS"
  write_fallback_result
  exit "$PUNCH_OUTCOME_UNKNOWN_EXIT"
fi

IFS=$'\t' read -r result_valid result_clicked PRIMARY_REASON < <(
  python3 - "$RESULT" <<'PY'
import json
import sys

try:
    payload = json.loads(sys.argv[1])
    if not isinstance(payload, dict) or not isinstance(payload.get("clicked"), bool):
        raise ValueError("clicked_not_boolean")
except Exception:
    print("false\tfalse\tinvalid_result_json")
    raise SystemExit

clicked = payload.get("clicked") is True
print(f"true\t{str(clicked).lower()}\t{str(payload.get('reason') or '')}")
PY
)

if [[ "$result_valid" != "true" ]]; then
  REASON="punch_outcome_unknown"
  DETAIL="104 打卡結果不明：Chrome 沒有回傳可解析結果；已停止自動重試，請人工查看 104。"
  persist_punch_outcome_unknown "$TS"
  write_result
  exit "$PUNCH_OUTCOME_UNKNOWN_EXIT"
fi

if [[ "$PRIMARY_REASON" == "login_required" ]]; then
  REASON="login_required"
  DETAIL='104 登入失效：已停止自動打卡。請重新登入後執行 bash scripts/clear_timecard_block.sh；guard 會在下次巡檢恢復。'
  persist_automation_block "$REASON" "$TS"
  persist_punch_outcome_unknown "$TS" false
  PUNCH_DISPATCHED=false
  write_result
  exit "$LOGIN_REQUIRED_EXIT"
fi

if [[ "$result_clicked" != "true" ]]; then
  REASON="page_contract_broken"
  DETAIL="104 頁面異常：${PRIMARY_REASON:-not_clicked}；已停止自動重試，請人工確認頁面。"
  persist_automation_block "$REASON" "$TS"
  persist_punch_outcome_unknown "$TS" false
  PUNCH_DISPATCHED=false
  write_result
  exit "$PAGE_CONTRACT_BROKEN_EXIT"
fi

sleep 3

confirm_phase="pending"
confirm_error=""
for ((confirm_attempt = 1; confirm_attempt <= CALENDAR_POLL_ATTEMPTS; confirm_attempt++)); do
printf '' >"$OSASCRIPT_ERROR_FILE"
set +e
CONFIRM_RESULT="$(
  osascript \
    -e 'set jsSource to read POSIX file "'"$CONFIRM_JS_FILE"'" as «class utf8»' \
    -e 'considering case' \
    -e 'tell application "Google Chrome"' \
    -e 'repeat with windowIndex from 1 to count of windows' \
    -e 'set w to window windowIndex' \
    -e 'repeat with tabIndex from 1 to count of tabs of w' \
    -e 'set t to tab tabIndex of w' \
    -e 'set tabUrl to URL of t' \
    -e 'if (id of t as text) is "'"$TARGET_TAB_ID"'" and (tabUrl is "https://pro.104.com.tw/psc2" or tabUrl is "https://pro.104.com.tw/psc2/" or tabUrl is "https://pro.104.com.tw/psc2?m=b" or tabUrl is "https://pro.104.com.tw/psc2/?m=b") then' \
    -e 'set t to tab id "'"$TARGET_TAB_ID"'" of w' \
    -e 'repeat with focusIndex from 1 to count of tabs of w' \
    -e 'if (id of tab focusIndex of w as text) is "'"$TARGET_TAB_ID"'" then' \
    -e 'set active tab index of w to focusIndex' \
    -e 'exit repeat' \
    -e 'end if' \
    -e 'end repeat' \
    -e 'set index of w to 1' \
    -e 'return execute t javascript jsSource' \
    -e 'end if' \
    -e 'end repeat' \
    -e 'end repeat' \
    -e 'return "{\"closed\":false,\"reason\":\"no_existing_pro_104_tab\"}"' \
    -e 'end tell' \
    -e 'end considering' \
    2>"$OSASCRIPT_ERROR_FILE"
)"
confirm_exit="$?"
set -e

if [[ "$confirm_exit" -ne 0 ]]; then
  confirm_error="$(tail -c 2000 "$OSASCRIPT_ERROR_FILE")"
  CONFIRM_RESULT="{\"closed\":false,\"reason\":\"confirm_unavailable\"}"
  confirm_phase="probe_error"
  break
fi

IFS=$'\t' read -r confirm_phase confirm_reason < <(
python3 - "$CONFIRM_RESULT" <<'PY'
import json
import sys

try:
    value = json.loads(sys.argv[1])
    if value.get("pending") is True:
        print("pending")
    elif value.get("closed") is True or value.get("reason") == "no_confirmation_needed":
        print("ready\t" + str(value.get("reason") or "closed"))
    else:
        print("unavailable")
except Exception:
    print("invalid_result")
PY
)
[[ "$confirm_phase" == "pending" ]] || break
[[ "$confirm_attempt" -eq "$CALENDAR_POLL_ATTEMPTS" ]] || sleep "$CALENDAR_POLL_INTERVAL_SECONDS"
done

if [[ "$confirm_phase" != "ready" ]]; then
  REASON="punch_outcome_unknown"
  DETAIL="104 打卡結果不明：請求仍在處理或無法確認回應（$confirm_phase${confirm_error:+; $confirm_error}）；未重新載入、未執行第二次點擊。"
  persist_punch_outcome_unknown "$TS"
  write_result
  exit "$PUNCH_OUTCOME_UNKNOWN_EXIT"
fi

if calendar_reconciled; then
  # 成功完成旗標與解除 unknown 同次原子落盤，避免 Native 尚未回寫就中斷而重打。
  persist_punch_outcome_unknown "$TS" false "${TIMECARD_AUTOMATIC:-false}"
  PUNCH_DISPATCHED=false
  STATUS="success"
  REASON=""
  DETAIL="clicked=true calendar_recorded=true confirm=${confirm_reason:-closed}"
  write_result
  printf '%s\n' "$RESULT"
  printf '%s\n' "$CONFIRM_RESULT"
  exit 0
fi

REASON="punch_outcome_unknown"
if [[ -n "$CALENDAR_RECONCILIATION_ERROR" ]]; then
  DETAIL="104 打卡結果不明：點擊後月曆探針執行失敗（${CALENDAR_RECONCILIATION_ERROR}）；未執行第二次點擊，已停止本次事件自動重試，請人工查看 104。"
else
  DETAIL="104 打卡結果不明：當日完整歷程無法證明保留舊紀錄並新增一筆符合本次事件與點擊時間的紀錄；未執行第二次點擊，已停止本次事件自動重試，請人工查看 104。"
fi
persist_punch_outcome_unknown "$TS"
write_result
exit "$PUNCH_OUTCOME_UNKNOWN_EXIT"
