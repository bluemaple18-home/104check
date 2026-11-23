#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
SKIP_DATES_PATH="${SKIP_DATES_PATH:-$(git -C "$PROJECT_DIR" config --local --get presence.skipDatesPath 2>/dev/null || true)}"
SKIP_DATES_PATH="${SKIP_DATES_PATH:-$PROJECT_DIR/config/skip_dates.txt}"
CHECK_DATE="${1:-${CHECK_DATE:-$(date +"%Y-%m-%d")}}"

if [[ ! -f "$SKIP_DATES_PATH" ]]; then
  exit 1
fi

while IFS= read -r raw_line || [[ -n "$raw_line" ]]; do
  line="${raw_line%%#*}"
  # shellcheck disable=SC2086
  set -- $line
  [[ $# -eq 0 ]] && continue

  skip_date="$1"
  reason="${2:-skip}"
  if [[ "$skip_date" == "$CHECK_DATE" ]]; then
    printf 'skip_date date=%s reason=%s\n' "$CHECK_DATE" "$reason"
    exit 0
  fi
done < "$SKIP_DATES_PATH"

exit 1
