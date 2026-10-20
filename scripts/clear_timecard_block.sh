#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
STATE_PATH="${TIMECARD_STATE_PATH:-$PROJECT_DIR/logs/presence_state.json}"
TODAY="${TODAY:-$(date +"%Y-%m-%d")}"

python3 - "$STATE_PATH" "$TODAY" <<'PY'
import json
import os
import sys

path, today = sys.argv[1:]
try:
    with open(path, encoding="utf-8") as handle:
        state = json.load(handle)
except Exception:
    state = {"date": today, "didArrive": False, "didLeave": False}

if state.get("date") != today:
    state = {"date": today, "didArrive": False, "didLeave": False}

previous = str(state.pop("automationBlockedReason", "") or "")
state.pop("automationBlockedAt", None)
# 明確解除頁面保護時同步解除兩個事件的點擊前阻擋；不清除 unknown／完成旗標。
state.pop("automationBlockedArriveReason", None)
state.pop("automationBlockedLeaveReason", None)

os.makedirs(os.path.dirname(path), exist_ok=True)
temporary = f"{path}.tmp"
with open(temporary, "w", encoding="utf-8") as handle:
    json.dump(state, handle, ensure_ascii=False)
    handle.write("\n")
os.replace(temporary, path)

print(f"timecard_block_cleared previous={previous or '-'}")
PY
