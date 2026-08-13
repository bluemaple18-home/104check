#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TMP_DIR="$(mktemp -d "${TMPDIR:-/tmp}/104check-cleanup-test.XXXXXX")"
trap 'rm -rf "$TMP_DIR"' EXIT

PROJECT_DIR="$TMP_DIR/project"
mkdir -p "$PROJECT_DIR/scripts" "$PROJECT_DIR/logs" "$PROJECT_DIR/config" "$TMP_DIR/bin"
cp "$ROOT_DIR/scripts/cleanup_logs.sh" "$PROJECT_DIR/scripts/"
cp "$ROOT_DIR/scripts/ensure_workday_monitor.sh" "$PROJECT_DIR/scripts/"
cp "$ROOT_DIR/scripts/is_skip_date.sh" "$PROJECT_DIR/scripts/"
: >"$PROJECT_DIR/config/skip_dates.txt"

python3 - "$PROJECT_DIR/logs/native_ble.jsonl" "$PROJECT_DIR/logs/small.log" <<'PY'
import sys

large_path, small_path = sys.argv[1:]
with open(large_path, "w", encoding="utf-8") as handle:
    handle.write("x" * 256)
with open(small_path, "w", encoding="utf-8") as handle:
    handle.write("ok\n")
PY

set +e
dry_output="$(MAX_LOG_BYTES=128 bash "$PROJECT_DIR/scripts/cleanup_logs.sh")"
dry_exit="$?"
set -e
if [[ "$dry_exit" -ne 2 ]]; then
  printf 'expected dry-run capacity failure exit=2, got %s\n' "$dry_exit" >&2
  exit 1
fi
grep -q 'would_rotate .*native_ble.jsonl' <<<"$dry_output"
[[ -f "$PROJECT_DIR/logs/native_ble.jsonl" ]]

apply_output="$(MAX_LOG_BYTES=128 bash "$PROJECT_DIR/scripts/cleanup_logs.sh" --delete)"
grep -q 'rotated .*native_ble.jsonl .*logs/archive/native_ble\.' <<<"$apply_output"
[[ ! -f "$PROJECT_DIR/logs/native_ble.jsonl" ]]
[[ -f "$PROJECT_DIR/logs/small.log" ]]

rotated_path="$(find "$PROJECT_DIR/logs/archive" -type f -name 'native_ble.*.jsonl' -print -quit)"
[[ -n "$rotated_path" ]]
touch -t 202001010000 "$rotated_path"

delete_output="$(RETENTION_DAYS=0 MAX_LOG_BYTES=128 bash "$PROJECT_DIR/scripts/cleanup_logs.sh" --delete)"
grep -q 'deleted .*logs/archive/native_ble\.' <<<"$delete_output"
[[ ! -e "$rotated_path" ]]

set +e
total_output="$(MAX_LOG_BYTES=1024 MAX_TOTAL_BYTES=2 bash "$PROJECT_DIR/scripts/cleanup_logs.sh")"
total_exit="$?"
set -e
if [[ "$total_exit" -ne 2 ]]; then
  printf 'expected total-byte capacity failure exit=2, got %s\n' "$total_exit" >&2
  exit 1
fi
grep -q 'capacity_exceeded total_bytes=' <<<"$total_output"

printf 'more\n' >"$PROJECT_DIR/logs/other.log"
set +e
count_output="$(MAX_LOG_BYTES=1024 MAX_TOTAL_BYTES=1024 MAX_LOG_FILE_COUNT=1 bash "$PROJECT_DIR/scripts/cleanup_logs.sh")"
count_exit="$?"
set -e
if [[ "$count_exit" -ne 2 ]]; then
  printf 'expected file-count capacity failure exit=2, got %s\n' "$count_exit" >&2
  exit 1
fi
grep -q 'capacity_exceeded file_count=' <<<"$count_output"

set +e
disk_output="$(FILESYSTEM_TOTAL_KB=1000 FILESYSTEM_AVAILABLE_KB=99 MIN_FREE_PERCENT=10 \
  MAX_LOG_BYTES=1024 MAX_TOTAL_BYTES=1024 MAX_LOG_FILE_COUNT=100 \
  bash "$PROJECT_DIR/scripts/cleanup_logs.sh")"
disk_exit="$?"
set -e
if [[ "$disk_exit" -ne 2 ]]; then
  printf 'expected filesystem capacity failure exit=2, got %s\n' "$disk_exit" >&2
  exit 1
fi
grep -q 'capacity_exceeded filesystem_available_kb=99 required_kb=100' <<<"$disk_output"

cat >"$TMP_DIR/bin/pgrep" <<'SH'
#!/usr/bin/env bash
exit 0
SH
cat >"$TMP_DIR/bin/pkill" <<'SH'
#!/usr/bin/env bash
printf '%s\n' "$*" >"$PKILL_CAPTURE"
SH
chmod +x "$TMP_DIR/bin/pgrep" "$TMP_DIR/bin/pkill"

printf '{"date":"2026-08-11","didArrive":true,"didLeave":false}\n' >"$PROJECT_DIR/logs/presence_state.json"
PKILL_CAPTURE="$TMP_DIR/pkill.capture" \
  PRESENCE_PGREP_BIN="$TMP_DIR/bin/pgrep" \
  PRESENCE_PKILL_BIN="$TMP_DIR/bin/pkill" \
  TODAY=2026-08-11 WEEKDAY=2 CURRENT_MINUTES=1100 MAX_LOG_BYTES=1 \
  bash "$PROJECT_DIR/scripts/ensure_workday_monitor.sh"

grep -q -- '-x presence-native' "$TMP_DIR/pkill.capture"
grep -q 'stop active_monitor capacity_guard' "$PROJECT_DIR/logs/workday_guard.log"

printf '%s\n' 'cleanup log tests passed'
