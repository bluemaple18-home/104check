#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
LOG_DIR="$PROJECT_DIR/logs"
NOTIFY_LOG="$LOG_DIR/timecard_notify.jsonl"

TOOLCHAIN_PATHS="$HOME/ai-core/config/toolchain_paths.sh"
if [[ -r "$TOOLCHAIN_PATHS" ]]; then
  # launchd jobs run with a minimal PATH; keep the shared toolchain visible.
  # shellcheck source=/dev/null
  source "$TOOLCHAIN_PATHS"
fi

if [[ -z "${NODE_BIN:-}" || ! -x "${NODE_BIN:-}" ]]; then
  for candidate in "$HOME"/.nvm/versions/node/*/bin/node /opt/homebrew/bin/node /usr/local/bin/node; do
    if [[ -x "$candidate" ]]; then
      NODE_BIN="$candidate"
      export NODE_BIN
      break
    fi
  done
fi

if [[ -n "${NODE_BIN:-}" ]]; then
  PATH="$(dirname "$NODE_BIN"):$PATH"
  export PATH
fi

SOURCE="${TIMECARD_SOURCE:-104check}"
EVENT="${TIMECARD_EVENT:-manual}"
STATUS="${TIMECARD_STATUS:-failure}"
ISO_TIME="${TIMECARD_TIMESTAMP:-$(date -u +"%Y-%m-%dT%H:%M:%SZ")}"
DISPLAY_TIME="${TIMECARD_DISPLAY_TIME:-}"
REASON="${TIMECARD_REASON:-}"
DETAIL="${TIMECARD_DETAIL:-}"

if [[ -z "$DISPLAY_TIME" ]]; then
  DISPLAY_TIME="$(
    python3 - "$ISO_TIME" <<'PY'
import sys
from datetime import datetime
from zoneinfo import ZoneInfo

raw = sys.argv[1]
try:
    normalized = raw[:-1] + "+00:00" if raw.endswith("Z") else raw
    parsed = datetime.fromisoformat(normalized)
    if parsed.tzinfo is None:
        parsed = parsed.replace(tzinfo=ZoneInfo("Asia/Taipei"))
    local = parsed.astimezone(ZoneInfo("Asia/Taipei"))
    print(local.strftime("%Y-%m-%d %H:%M:%S Asia/Taipei"))
except Exception:
    print(raw)
PY
  )"
fi

DEFAULT_NEWCLAWD_DIR=""
if [[ -n "${HOME:-}" ]]; then
  DEFAULT_NEWCLAWD_DIR="$HOME/new clawd"
fi

NEWCLAWD_DIR="${NEWCLAWD_DIR:-$DEFAULT_NEWCLAWD_DIR}"
TIMECARD_REPORT_BIN="${TIMECARD_REPORT_BIN:-}"
if [[ -z "$TIMECARD_REPORT_BIN" && -n "$NEWCLAWD_DIR" ]]; then
  TIMECARD_REPORT_BIN="$NEWCLAWD_DIR/scripts/send_timecard_report.sh"
fi
TIMECARD_REPORT_TIMEOUT_SECONDS="${TIMECARD_REPORT_TIMEOUT_SECONDS:-30}"
if [[ ! "$TIMECARD_REPORT_TIMEOUT_SECONDS" =~ ^[1-9][0-9]*$ ]]; then
  TIMECARD_REPORT_TIMEOUT_SECONDS=30
fi

write_fallback_log() {
  local notify_status="$1"
  local output="$2"

  mkdir -p "$LOG_DIR"
  python3 - "$NOTIFY_LOG" "$SOURCE" "$EVENT" "$STATUS" "$ISO_TIME" "$REASON" "$DETAIL" "$notify_status" "$output" <<'PY'
import json
import sys

path, source, event, status, timestamp, reason, detail, notify_status, output = sys.argv[1:]
record = {
    "timestamp": timestamp,
    "source": source,
    "event": event,
    "status": status,
    "reason": reason,
    "detail": detail,
    "notify_status": notify_status,
    "output": output[-2000:],
}

with open(path, "a", encoding="utf-8") as file:
    file.write(json.dumps(record, ensure_ascii=False) + "\n")
PY
}

# report 上限為設定秒數 + TERM 2 秒 + drain 1 秒；local 上限為 2+2+1 秒。
# 兩段共用同一有界 seam，整條通知等待上限為 report 秒數 + 8 秒（另加啟動／記錄成本）。
run_bounded_notification() {
  /usr/bin/python3 - "$@" <<'PY'
import os
import signal
import subprocess
import sys
import time

seconds, label = int(sys.argv[1]), sys.argv[2]
try:
    process = subprocess.Popen(sys.argv[3:], stdout=subprocess.PIPE,
                               stderr=subprocess.STDOUT, start_new_session=True)
except OSError as exc:
    print(f"{label}_spawn_failed {exc}")
    raise SystemExit(1)

def signal_group(sig):
    try:
        os.killpg(process.pid, sig)
    except ProcessLookupError:
        print(f"{label}_group_vanished signal={sig}")
    except OSError as exc:
        print(f"{label}_group_signal_failed signal={sig} error={exc}")

output = b""
try:
    output, _ = process.communicate(timeout=seconds)
except subprocess.TimeoutExpired as exc:
    output = exc.output or b""
    term_deadline = time.monotonic() + 2
    signal_group(signal.SIGTERM)
    try:
        output, _ = process.communicate(timeout=max(.001, term_deadline - time.monotonic()))
    except subprocess.TimeoutExpired as exc:
        output = exc.output or output
    # leader／EOF 都不能證明 group 已清空；同群組不持 pipe 的 child 也要 KILL。
    time.sleep(max(0, term_deadline - time.monotonic()))
    drain_deadline = time.monotonic() + 1
    signal_group(signal.SIGKILL)
    try:
        output, _ = process.communicate(timeout=max(.001, drain_deadline - time.monotonic()))
    except subprocess.TimeoutExpired as exc:
        output = exc.output or output
        print(f"{label}_drain_incomplete")
    finally:
        # 脫群持 pipe 或無 signal 權限時不再等待；不宣稱脫群全樹已回收。
        if process.stdout is not None:
            process.stdout.close()
    sys.stdout.write((output or b"").decode("utf-8", errors="replace"))
    print(f"\n{label}_timeout seconds={seconds} escaped_descendants_unverified")
    raise SystemExit(124)

sys.stdout.write((output or b"").decode("utf-8", errors="replace"))
# 子命令本身 exit 124 仍屬失敗，不冒充 supervisor 的 timeout。
raise SystemExit(0 if process.returncode == 0 else 1)
PY
}

notify_local() {
  local title="104check ${EVENT} ${STATUS}"
  local message="${REASON:-$DETAIL}"
  local notify_bin="${TIMECARD_LOCAL_NOTIFY_BIN:-/usr/bin/osascript}"
  if [[ -z "$message" ]]; then
    message="$DETAIL"
  fi
  if [[ -z "$message" ]]; then
    message="$STATUS"
  fi

  run_bounded_notification 2 local_notify "$notify_bin" \
    -e 'display notification "'"${message//\"/\\\"}"'" with title "'"${title//\"/\\\"}"'"' \
    >/dev/null 2>&1 || true
}

if [[ "$STATUS" == "failure" && -z "$REASON" ]]; then
  REASON="script_error"
fi

if [[ -z "$TIMECARD_REPORT_BIN" || ! -x "$TIMECARD_REPORT_BIN" ]]; then
  write_fallback_log "missing_report_bin" "missing executable: ${TIMECARD_REPORT_BIN:-<unset>}"
  notify_local
  exit 0
fi

set +e
output="$(
  run_bounded_notification "$TIMECARD_REPORT_TIMEOUT_SECONDS" report "$TIMECARD_REPORT_BIN" \
    --source "$SOURCE" \
    --event "$EVENT" \
    --status "$STATUS" \
    --time "$DISPLAY_TIME" \
    --reason "$REASON" \
    --detail "$DETAIL"
)"
report_exit="$?"
set -e

if [[ "$report_exit" -ne 0 ]]; then
  if [[ "$report_exit" -eq 124 ]]; then
    write_fallback_log "report_timeout" "$output"
  else
    write_fallback_log "report_failed" "$output"
  fi
  notify_local
  exit 0
fi

write_fallback_log "reported" "$output"
printf '%s\n' "$output"
