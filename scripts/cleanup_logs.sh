#!/usr/bin/env bash
set -euo pipefail

RETENTION_DAYS="${RETENTION_DAYS:-7}"
MAX_LOG_BYTES="${MAX_LOG_BYTES:-20971520}"
MAX_TOTAL_BYTES="${MAX_TOTAL_BYTES:-104857600}"
MAX_LOG_FILE_COUNT="${MAX_LOG_FILE_COUNT:-100}"
MIN_FREE_PERCENT="${MIN_FREE_PERCENT:-10}"
MODE="dry-run"

if [[ "${1:-}" == "--delete" ]]; then
  MODE="delete"
fi

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
LOG_DIR="$ROOT_DIR/logs"
ARCHIVE_DIR="$LOG_DIR/archive"
# 測試可將暫存清理限制於私有目錄，避免碰觸主機的真實暫存檔。
CLEANUP_TMP_ROOT="${CLEANUP_TMP_ROOT:-/private/tmp}"

printf 'mode=%s\n' "$MODE"
printf 'retention_days=%s\n' "$RETENTION_DAYS"
printf 'max_log_bytes=%s\n' "$MAX_LOG_BYTES"
printf 'max_total_bytes=%s\n' "$MAX_TOTAL_BYTES"
printf 'max_log_file_count=%s\n' "$MAX_LOG_FILE_COUNT"
printf 'min_free_percent=%s\n' "$MIN_FREE_PERCENT"

collect_rotation_candidates() {
  if [[ -d "$LOG_DIR" ]]; then
    find "$LOG_DIR" \
      -maxdepth 1 \
      -type f \
      \( -name '*.jsonl' -o -name '*.log' \) \
      -size +"$MAX_LOG_BYTES"c \
      -print
  fi
}

rotate_log() {
  local path="$1"
  local base stem extension timestamp destination
  base="$(basename "$path")"
  stem="${base%.*}"
  extension="${base##*.}"
  timestamp="$(date +"%Y%m%dT%H%M%S")"
  destination="$ARCHIVE_DIR/$stem.$timestamp.$$.${extension}"

  mkdir -p "$ARCHIVE_DIR"
  mv "$path" "$destination"
  printf 'rotated %s %s\n' "$path" "$destination"
}

collect_candidates() {
  if [[ -d "$LOG_DIR" ]]; then
    find "$LOG_DIR" \
      -type f \
      \( -name '*.jsonl' -o -name '*.log' \) \
      -mtime +"$RETENTION_DAYS" \
      -print
  fi

  find "$CLEANUP_TMP_ROOT" \
    -maxdepth 1 \
    -type f \
    \( -name '104check-*.jsonl' -o -name 'timecard-agent-*.jsonl' \) \
    -mtime +"$RETENTION_DAYS" \
    -print
}

rotation_candidates="$(collect_rotation_candidates)"
capacity_exceeded=false

if [[ "$MODE" == "delete" ]]; then
  while IFS= read -r path; do
    [[ -z "$path" ]] && continue
    rotate_log "$path"
  done <<<"$rotation_candidates"

  collect_candidates | while IFS= read -r path; do
    rm -f "$path"
    printf 'deleted %s\n' "$path"
  done
else
  while IFS= read -r path; do
    [[ -z "$path" ]] && continue
    printf 'would_rotate %s\n' "$path"
  done <<<"$rotation_candidates"

  collect_candidates | while IFS= read -r path; do
    printf 'would_delete %s\n' "$path"
  done

  if [[ -n "$rotation_candidates" ]]; then
    capacity_exceeded=true
  fi
fi

file_count="$(find "$LOG_DIR" -type f 2>/dev/null | wc -l | tr -d ' ')"
total_bytes="$(
  find "$LOG_DIR" -type f -exec stat -f '%z' {} + 2>/dev/null \
    | awk '{ total += $1 } END { print total + 0 }'
)"

printf 'observed_total_bytes=%s\n' "$total_bytes"
printf 'observed_file_count=%s\n' "$file_count"

capacity_status=0
capacity_output="$(/usr/bin/python3 - "$ROOT_DIR" "$MIN_FREE_PERCENT" 2>&1 <<'PY'
import os
import sys
from pathlib import Path

# 沿用共用原生感測，只判定目前實際使用的內建卷；量測失敗拒絕啟動。
try:
    percent = int(sys.argv[2])
    if not 10 <= percent <= 100:
        raise ValueError("min_free_percent_invalid")
    core = Path(os.environ.get("AI_CORE_DIR", str(Path.home() / "ai-core")))
    sys.path.insert(0, str(core / "scripts"))
    from host_capacity_sensor import measure_host_capacity

    row = measure_host_capacity(Path(sys.argv[1]))
    reserve = max(20 * 1024**3, (row.total_bytes * percent + 99) // 100)
    print(f"observed_internal_total_bytes={row.total_bytes}")
    print(f"observed_internal_physical_available_bytes={row.physical_available_bytes}")
    print(f"observed_internal_admission_available_bytes={row.admission_available_bytes}")
    print(f"required_internal_available_bytes={reserve}")
    if row.admission_available_bytes < reserve:
        print(f"capacity_exceeded volume=internal admission_available_bytes={row.admission_available_bytes} required_bytes={reserve}")
        sys.exit(2)
except Exception as error:
    print(f"capacity_measurement_failed={error}", file=sys.stderr)
    sys.exit(2)
PY
)" || capacity_status=$?
printf '%s\n' "$capacity_output"
if [[ "$capacity_status" -ne 0 ]]; then
  capacity_exceeded=true
fi

if [[ "$total_bytes" -gt "$MAX_TOTAL_BYTES" ]]; then
  printf 'capacity_exceeded total_bytes=%s max_total_bytes=%s\n' "$total_bytes" "$MAX_TOTAL_BYTES"
  capacity_exceeded=true
fi

if [[ "$file_count" -gt "$MAX_LOG_FILE_COUNT" ]]; then
  printf 'capacity_exceeded file_count=%s max_log_file_count=%s\n' "$file_count" "$MAX_LOG_FILE_COUNT"
  capacity_exceeded=true
fi

if [[ "$capacity_exceeded" == "true" ]]; then
  exit 2
fi
