#!/usr/bin/env bash
set -euo pipefail

JS_FILE="$(mktemp "${TMPDIR:-/tmp}/inspect_104_dom.XXXXXX.js")"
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

osascript \
  -e 'set jsSource to read POSIX file "'"$JS_FILE"'" as «class utf8»' \
  -e 'tell application "Google Chrome"' \
  -e 'repeat with w in windows' \
  -e 'repeat with t in tabs of w' \
  -e 'if URL of t is "https://pro.104.com.tw/psc2" then' \
  -e 'if "'"${1:-}"'" is not "--fresh" then return execute t javascript jsSource' \
  -e 'set freshTab to make new tab at end of tabs of w with properties {URL:"https://pro.104.com.tw/psc2"}' \
  -e 'try' \
  -e 'set active tab index of w to count of tabs of w' \
  -e 'set index of w to 1' \
  -e 'repeat 30 times' \
  -e 'delay 1' \
  -e 'if loading of freshTab is false then' \
  -e 'set inspection to execute freshTab javascript jsSource' \
  -e 'if inspection does not contain "\"history\":null" then exit repeat' \
  -e 'end if' \
  -e 'end repeat' \
  -e 'close freshTab' \
  -e 'return inspection' \
  -e 'on error errorMessage number errorNumber' \
  -e 'try' \
  -e 'close freshTab' \
  -e 'end try' \
  -e 'error errorMessage number errorNumber' \
  -e 'end try' \
  -e 'end if' \
  -e 'end repeat' \
  -e 'end repeat' \
  -e 'error "104 home tab not found"' \
  -e 'end tell'
