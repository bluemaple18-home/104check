#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TMP_DIR="$(mktemp -d "${TMPDIR:-/tmp}/104check-operational-test.XXXXXX")"
trap 'rm -rf "$TMP_DIR"' EXIT

cat >"$TMP_DIR/skip_dates.txt" <<'EOF'
# YYYY-MM-DD reason
2026-07-02 leave
EOF

SKIP_DATES_PATH="$TMP_DIR/skip_dates.txt" "$ROOT_DIR/scripts/is_skip_date.sh" 2026-07-02 \
  | grep -q 'skip_date date=2026-07-02 reason=leave'

if SKIP_DATES_PATH="$TMP_DIR/skip_dates.txt" "$ROOT_DIR/scripts/is_skip_date.sh" 2026-07-03; then
  printf 'expected non-skip date to return non-zero\n' >&2
  exit 1
fi

PYTHONDONTWRITEBYTECODE=1 python3 -m unittest "$ROOT_DIR/tests/test_export_log_freshness.py"
