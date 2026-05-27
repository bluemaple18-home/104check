#!/usr/bin/env bash
set -euo pipefail

RETENTION_DAYS="${RETENTION_DAYS:-7}"
MODE="dry-run"

if [[ "${1:-}" == "--delete" ]]; then
  MODE="delete"
fi

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

printf 'mode=%s\n' "$MODE"
printf 'retention_days=%s\n' "$RETENTION_DAYS"

collect_candidates() {
  if [[ -d "$ROOT_DIR/logs" ]]; then
    find "$ROOT_DIR/logs" \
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

if [[ "$MODE" == "delete" ]]; then
  collect_candidates | while IFS= read -r path; do
    rm -f "$path"
    printf 'deleted %s\n' "$path"
  done
else
  collect_candidates | while IFS= read -r path; do
    printf 'would_delete %s\n' "$path"
  done
fi
