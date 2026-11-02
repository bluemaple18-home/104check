#!/usr/bin/env bash
set -euo pipefail

if [[ "${1:-}" == "--ready" ]]; then
  fixed_id="$(bash "$0" --resolve-only)"
  TIMECARD_TARGET_TAB_ID="$fixed_id" python3 - "$0" "${TODAY:-$(date +%F)}" <<'PY_READY'
import json
import subprocess
import sys

previous = None
try:
    for _ in range(2):
        # 由既有inspection的錯誤handler收回自建分頁，不在外層只殺父shell而留下Chrome操作。
        result = subprocess.run(["bash", sys.argv[1], "--fresh"], capture_output=True, text=True, check=True)
        snapshot = json.loads(result.stdout)["calendar"]
        history = snapshot.get("history")
        if not isinstance(history, dict) or history.get("date") != sys.argv[2] or not isinstance(history.get("times"), list):
            raise ValueError("當日完整明細尚未就緒")
        if previous is not None and previous != history:
            raise ValueError("當日完整明細尚未穩定")
        previous = history
    print(json.dumps({"ready": True, "reason": "session_ready"}))
except (ValueError, KeyError, subprocess.SubprocessError) as error:
    print(json.dumps({"ready": False, "reason": "calendar_baseline_not_ready", "detail": str(error)}))
    raise SystemExit(1)
PY_READY
  exit
fi

# 只接受唯一出勤首頁及實測首頁重載參數 m=b；不接受其他模組或任意 query。
if [[ "${1:-}" == "--resolve-only" ]]; then
  osascript \
    -e "$(cat "$(dirname "$0")/104_home.applescript")" \
    -e 'considering case' \
    -e 'tell application "Google Chrome"' \
    -e 'set homeIDs to {}' \
    -e 'repeat with w in windows' \
    -e 'repeat with t in tabs of w' \
    -e 'if my isHomeURL(URL of t) then set end of homeIDs to id of t' \
    -e 'end repeat' \
    -e 'end repeat' \
    -e 'if (count of homeIDs) is 0 then error "104 home tab missing"' \
    -e 'if (count of homeIDs) is greater than 1 then error "104 home tab ambiguous"' \
    -e 'return item 1 of homeIDs' \
    -e 'end tell' \
    -e 'end considering'
  exit
fi
TARGET_TAB_ID="${TIMECARD_TARGET_TAB_ID:-$(bash "$0" --resolve-only)}"
[[ "$TARGET_TAB_ID" =~ ^[0-9]+$ ]] || { echo '104 target tab ID invalid' >&2; exit 1; }

JS_FILE="$(mktemp "${TMPDIR:-/tmp}/inspect_104_dom.XXXXXX")"
trap 'rm -f "$JS_FILE"' EXIT

cat > "$JS_FILE" <<'JS'
(() => {
  const punchText = "\u6253\u5361";
  const roots = [{ label: "document", root: document }];
  document.querySelectorAll("iframe").forEach((frame, i) => {
    try {
      if (frame.contentDocument) roots.push({ label: `iframe:${i}`, root: frame.contentDocument });
    } catch (error) {}
  });

  const items = [];
  const visit = (rootLabel, root) => {
    Array.from(root.querySelectorAll("*")).forEach((el) => {
      if (el.shadowRoot) visit(`${rootLabel}:shadow:${el.tagName}`, el.shadowRoot);
      const rect = el.getBoundingClientRect();
      const text = (el.innerText || el.textContent || "").replace(/\s+/g, " ").trim();
      items.push({
        root: rootLabel,
        tag: el.tagName,
        id: el.id || "",
        cls: String(el.className || "").slice(0, 120),
        text: text.slice(0, 120),
        exact: text === punchText,
        contains: text.includes(punchText),
        rect: { x: rect.x, y: rect.y, w: rect.width, h: rect.height },
        visible: rect.width > 0 && rect.height > 0 && getComputedStyle(el).display !== "none" && getComputedStyle(el).visibility !== "hidden"
      });
    });
  };

  roots.forEach(({ label, root }) => visit(label, root));
  return JSON.stringify({
    url: location.href,
    title: document.title,
    bodyHasPunch: document.body.innerText.includes(punchText),
    iframeCount: document.querySelectorAll("iframe").length,
    dailyViews: Array.from(document.querySelectorAll(".dailyView")).map((el) => el.outerHTML.slice(0, 16000)),
    todayTargets: Array.from(document.querySelectorAll(".date.today .date-panel-text")).map((el) => el.outerHTML),
    historyNodes: Array.from(document.querySelectorAll(".dailyView, .dailyView .viewDate, .dailyView .clockInSection, .dailyView .clockIn .time, .dailyView .clockOut .time, .dailyView .timeItem, .dailyView .timeItem .time")).map((el) => ({cls:el.className,text:el.innerText,rect:{w:el.getBoundingClientRect().width,h:el.getBoundingClientRect().height},display:getComputedStyle(el).display,visibility:getComputedStyle(el).visibility})),
    matches: items.filter((item) => item.contains).slice(-120)
  });
})()
JS

# 與正式流程共用唯讀探針，避免診斷與打卡採用不同的明細判斷。
python3 - "$(dirname "$0")/punch_104_chrome.sh" "$JS_FILE" "${1:-}" <<'PY'
from pathlib import Path
import sys
from datetime import date
source = Path(sys.argv[1]).read_text()
probe = source.split("calendar_payload='", 1)[1].split("\n'\n\nJS_FILE=", 1)[0]
path = Path(sys.argv[2])
diagnostic = path.read_text()
prefix = source.split("calendar_open_payload='", 1)[1].split("\n'\n\ncalendar_payload=", 1)[0] if sys.argv[3] == '--fresh' else ''
prefix = prefix.replace('__TIMECARD_TODAY__', date.today().isoformat())
result = '{}' if sys.argv[3] == '--fresh' else 'JSON.parse(' + diagnostic + ')'
path.write_text(prefix + "\n(() => { const result = " + result + "; result.calendar = JSON.parse(" + probe + "); return JSON.stringify(result); })()")
PY

# 新頁先用本機唯一標記識別；不使用 Chrome make 回傳的暫時索引參照。
INSPECTION_MARKER="about:blank#104-inspect-$(basename "$JS_FILE")"
osascript \
  -e 'on closeInspection(windowID, freshID, markerURL, originalID)' \
  -e 'tell application "Google Chrome"' \
  -e 'set w to window id windowID' \
  -e 'repeat with candidate in tabs of w' \
  -e 'set candidateID to id of candidate as text' \
  -e 'if (freshID is not missing value and candidateID is freshID) or URL of candidate is markerURL then' \
  -e 'set restoreFocus to ((id of active tab of w as text) is candidateID)' \
  -e 'try' \
  -e 'close (tab id candidateID of w)' \
  -e 'on error closeMessage number closeNumber' \
  -e 'repeat with remainingTab in tabs of w' \
  -e 'if (id of remainingTab as text) is candidateID then error closeMessage number closeNumber' \
  -e 'end repeat' \
  -e 'end try' \
  -e 'if restoreFocus then' \
  -e 'repeat with restoreIndex from 1 to count of tabs of w' \
  -e 'if (id of tab restoreIndex of w as text) is originalID then' \
  -e 'set active tab index of w to restoreIndex' \
  -e 'exit repeat' \
  -e 'end if' \
  -e 'end repeat' \
  -e 'end if' \
  -e 'return true' \
  -e 'end if' \
  -e 'end repeat' \
  -e 'end tell' \
  -e 'end closeInspection' \
  -e "$(cat "$(dirname "$0")/104_home.applescript")" \
  -e 'set jsSource to read POSIX file "'"$JS_FILE"'" as «class utf8»' \
  -e 'considering case' \
  -e 'set markerURL to "'"$INSPECTION_MARKER"'"' \
  -e 'tell application "Google Chrome"' \
  -e 'repeat with w in windows' \
  -e 'repeat with t in tabs of w' \
  -e 'if (id of t as text) is "'"$TARGET_TAB_ID"'" and (my isHomeURL(URL of t)) then' \
  -e 'if "'"${1:-}"'" is not "--fresh" then return execute (tab id "'"$TARGET_TAB_ID"'" of w) javascript jsSource' \
  -e 'set sourceWindowID to id of w' \
  -e 'set w to window id sourceWindowID' \
  -e 'set originalTabID to id of active tab of w as text' \
  -e 'set freshTabID to missing value' \
  -e 'set inspectionStage to "create"' \
  -e 'try' \
  -e 'make new tab at end of tabs of w with properties {URL:markerURL}' \
  -e 'set inspectionStage to "resolve"' \
  -e 'repeat 20 times' \
  -e 'repeat with candidate in tabs of w' \
  -e 'if URL of candidate is markerURL then set freshTabID to id of candidate as text' \
  -e 'end repeat' \
  -e 'if freshTabID is not missing value then exit repeat' \
  -e 'delay 0.1' \
  -e 'end repeat' \
  -e 'if freshTabID is missing value then error "104 inspection tab ID unavailable"' \
  -e 'set inspectionStage to "navigate"' \
  -e 'set URL of tab id freshTabID of w to "https://pro.104.com.tw/psc2"' \
  -e 'repeat 30 times' \
  -e 'delay 1' \
  -e 'set inspectionStage to "loading"' \
  -e 'if loading of tab id freshTabID of w is false then' \
  -e 'set inspectionStage to "read"' \
  -e 'set inspection to execute (tab id freshTabID of w) javascript jsSource' \
  -e 'if inspection does not contain "\"history\":null" then exit repeat' \
  -e 'end if' \
  -e 'end repeat' \
  -e 'set inspectionStage to "cleanup"' \
  -e 'my closeInspection(sourceWindowID, freshTabID, markerURL, originalTabID)' \
  -e 'return inspection' \
  -e 'on error errorMessage number errorNumber' \
  -e 'set errorMessage to "104 inspection " & inspectionStage & ": " & errorMessage' \
  -e 'try' \
  -e 'my closeInspection(sourceWindowID, freshTabID, markerURL, originalTabID)' \
  -e 'on error cleanupMessage' \
  -e 'set errorMessage to errorMessage & "; inspection cleanup: " & cleanupMessage' \
  -e 'end try' \
  -e 'error errorMessage number errorNumber' \
  -e 'end try' \
  -e 'end if' \
  -e 'end repeat' \
  -e 'end repeat' \
  -e 'error "104 home tab not found"' \
  -e 'end tell' \
  -e 'end considering'
