#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TMP_DIR="$(mktemp -d "${TMPDIR:-/tmp}/104check-cleanup-test.XXXXXX")"
trap 'rm -rf "$TMP_DIR"' EXIT
export CLEANUP_TMP_ROOT="$TMP_DIR/cleanup-root"
mkdir -p "$CLEANUP_TMP_ROOT"
inside="$CLEANUP_TMP_ROOT/104check-stale.jsonl"
sentinel="$TMP_DIR/104check-outside.jsonl"
printf 'inside\n' > "$inside"
printf 'sentinel\n' > "$sentinel"
touch -t 202001010000 "$inside" "$sentinel"

PROJECT_DIR="$TMP_DIR/project"
mkdir -p "$PROJECT_DIR/scripts" "$PROJECT_DIR/logs" "$PROJECT_DIR/config" "$TMP_DIR/bin"
cp "$ROOT_DIR/scripts/cleanup_logs.sh" "$PROJECT_DIR/scripts/"
cp "$ROOT_DIR/scripts/ensure_workday_monitor.sh" "$PROJECT_DIR/scripts/"
cp "$ROOT_DIR/scripts/stop_mismatched_presence_monitor.sh" "$PROJECT_DIR/scripts/"
cp "$ROOT_DIR/scripts/is_skip_date.sh" "$PROJECT_DIR/scripts/"
: >"$PROJECT_DIR/config/skip_dates.txt"

export AI_CORE_DIR="$TMP_DIR/ai-core"
mkdir -p "$AI_CORE_DIR/scripts"
cat >"$AI_CORE_DIR/scripts/host_capacity_sensor.py" <<'PY'
import os
from types import SimpleNamespace

def measure_host_capacity(_):
    if os.environ.get("TEST_SENSOR_FAIL"):
        raise RuntimeError("fixture_sensor_unavailable")
    return SimpleNamespace(total_bytes=int(os.environ.get("TEST_TOTAL_BYTES", 50 * 1024**3)),
                           physical_available_bytes=1024**3,
                           admission_available_bytes=int(os.environ.get("TEST_ADMISSION_BYTES", 30 * 1024**3)))
PY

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
grep -Fq "would_delete $inside" <<<"$dry_output"
if grep -Fq "$sentinel" <<<"$dry_output"; then
  printf 'unexpected outside cleanup candidate\n' >&2; exit 1
fi
[[ -f "$inside" && -f "$sentinel" ]]
[[ -f "$PROJECT_DIR/logs/native_ble.jsonl" ]]

apply_output="$(MAX_LOG_BYTES=128 bash "$PROJECT_DIR/scripts/cleanup_logs.sh" --delete)"
grep -q 'rotated .*native_ble.jsonl .*logs/archive/native_ble\.' <<<"$apply_output"
grep -Fq "deleted $inside" <<<"$apply_output"
if grep -Fq "$sentinel" <<<"$apply_output"; then
  printf 'unexpected outside cleanup deletion\n' >&2; exit 1
fi
[[ ! -e "$inside" && "$(cat "$sentinel")" == sentinel ]]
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
disk_output="$(TEST_ADMISSION_BYTES=10737418240 MIN_FREE_PERCENT=10 \
  MAX_LOG_BYTES=1024 MAX_TOTAL_BYTES=1024 MAX_LOG_FILE_COUNT=100 \
  bash "$PROJECT_DIR/scripts/cleanup_logs.sh")"
disk_exit="$?"
set -e
if [[ "$disk_exit" -ne 2 ]]; then
  printf 'expected filesystem capacity failure exit=2, got %s\n' "$disk_exit" >&2
  exit 1
fi
grep -q 'capacity_exceeded volume=internal admission_available_bytes=10737418240' <<<"$disk_output"

# raw 低於保留線、admission 剛好達線仍通過；大卷採百分比而非固定20GiB。
TEST_ADMISSION_BYTES=21474836480 bash "$PROJECT_DIR/scripts/cleanup_logs.sh" >/dev/null
TEST_TOTAL_BYTES=536870912000 TEST_ADMISSION_BYTES=53687091200 \
  bash "$PROJECT_DIR/scripts/cleanup_logs.sh" >/dev/null
for scenario in percent_reserve sensor_failure invalid_percent; do
  set +e
  case "$scenario" in
    percent_reserve) result="$(TEST_TOTAL_BYTES=536870912000 TEST_ADMISSION_BYTES=42949672960 bash "$PROJECT_DIR/scripts/cleanup_logs.sh" 2>&1)" ;;
    sensor_failure) result="$(TEST_SENSOR_FAIL=1 bash "$PROJECT_DIR/scripts/cleanup_logs.sh" 2>&1)" ;;
    invalid_percent) result="$(MIN_FREE_PERCENT=9 bash "$PROJECT_DIR/scripts/cleanup_logs.sh" 2>&1)" ;;
  esac
  code="$?"
  set -e
  [[ "$code" -eq 2 ]] || { printf 'expected capacity rejection: %s\n' "$scenario" >&2; exit 1; }
  case "$scenario" in
    percent_reserve) grep -q 'required_bytes=53687091200' <<<"$result" ;;
    sensor_failure) grep -q 'fixture_sensor_unavailable' <<<"$result" ;;
    invalid_percent) grep -q 'min_free_percent_invalid' <<<"$result" ;;
  esac
done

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
[[ "$(cat "$sentinel")" == sentinel ]]
