#!/usr/bin/env bash
set -euo pipefail

JS_FILE="$(mktemp "${TMPDIR:-/tmp}/close_104_dialog.XXXXXX.js")"
trap 'rm -f "$JS_FILE"' EXIT

cat > "$JS_FILE" <<'JS'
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
JS

osascript \
  -e 'set jsSource to read POSIX file "'"$JS_FILE"'"' \
  -e 'tell application "Google Chrome" to execute active tab of front window javascript jsSource'
