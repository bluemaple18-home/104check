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

  find /private/tmp \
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

if [[ -z "${FILESYSTEM_TOTAL_KB:-}" ]] || [[ -z "${FILESYSTEM_AVAILABLE_KB:-}" ]]; then
  read -r FILESYSTEM_TOTAL_KB FILESYSTEM_AVAILABLE_KB < <(
    df -Pk "$ROOT_DIR" | awk 'NR == 2 { print $2, $4 }'
  )
fi
required_available_kb=$(( (FILESYSTEM_TOTAL_KB * MIN_FREE_PERCENT + 99) / 100 ))
printf 'observed_filesystem_total_kb=%s\n' "$FILESYSTEM_TOTAL_KB"
printf 'observed_filesystem_available_kb=%s\n' "$FILESYSTEM_AVAILABLE_KB"
printf 'required_filesystem_available_kb=%s\n' "$required_available_kb"

if [[ "$total_bytes" -gt "$MAX_TOTAL_BYTES" ]]; then
  printf 'capacity_exceeded total_bytes=%s max_total_bytes=%s\n' "$total_bytes" "$MAX_TOTAL_BYTES"
  capacity_exceeded=true
fi

if [[ "$file_count" -gt "$MAX_LOG_FILE_COUNT" ]]; then
  printf 'capacity_exceeded file_count=%s max_log_file_count=%s\n' "$file_count" "$MAX_LOG_FILE_COUNT"
  capacity_exceeded=true
fi

if [[ "$FILESYSTEM_AVAILABLE_KB" -lt "$required_available_kb" ]]; then
  printf 'capacity_exceeded filesystem_available_kb=%s required_kb=%s min_free_percent=%s\n' \
    "$FILESYSTEM_AVAILABLE_KB" "$required_available_kb" "$MIN_FREE_PERCENT"
  capacity_exceeded=true
fi

if [[ "$capacity_exceeded" == "true" ]]; then
  exit 2
fi
