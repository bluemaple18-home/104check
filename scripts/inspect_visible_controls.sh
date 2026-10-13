#!/usr/bin/env bash
set -euo pipefail

JS_FILE="$(mktemp "${TMPDIR:-/tmp}/inspect_controls.XXXXXX.js")"
trap 'rm -f "$JS_FILE"' EXIT

cat > "$JS_FILE" <<'JS'
JSON.stringify(Array.from(document.querySelectorAll("input, button, a, [role=button], .btn, select, textarea"))
  .map((el, i) => {
    const r = el.getBoundingClientRect();
    const s = getComputedStyle(el);
    return {
      i,
      tag: el.tagName,
      type: el.type || "",
      value: el.value || "",
      placeholder: el.placeholder || "",
      text: (el.innerText || el.textContent || "").replace(/\s+/g, " ").trim(),
      cls: String(el.className || "").slice(0, 100),
      visible: r.width > 0 && r.height > 0 && s.display !== "none" && s.visibility !== "hidden",
      rect: { x: r.x, y: r.y, w: r.width, h: r.height }
    };
  })
  .filter((item) => item.visible)
  .slice(-80))
JS

osascript \
  -e 'set jsSource to read POSIX file "'"$JS_FILE"'"' \
  -e 'tell application "Google Chrome"' \
  -e 'set activeWindow to front window' \
  -e 'set activeTab to active tab of activeWindow' \
  -e 'return execute activeTab javascript jsSource' \
  -e 'end tell'
