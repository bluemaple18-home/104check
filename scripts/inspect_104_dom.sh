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
    matches: items.filter((item) => item.contains).slice(-120)
  });
})()
JS

osascript \
  -e 'set jsSource to read POSIX file "'"$JS_FILE"'"' \
  -e 'tell application "Google Chrome"' \
  -e 'set activeWindow to front window' \
  -e 'set activeTab to active tab of activeWindow' \
  -e 'return execute activeTab javascript jsSource' \
  -e 'end tell'
