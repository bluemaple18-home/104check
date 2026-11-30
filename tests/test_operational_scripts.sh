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

CURRENT_MINUTES=600 TODAY=2026-07-03 "$ROOT_DIR/scripts/start_arrive_monitor.sh" \
  | grep -q 'arrive_monitor_skipped after_arrive_cutoff'

PYTHONDONTWRITEBYTECODE=1 python3 -m unittest "$ROOT_DIR/tests/test_export_log_freshness.py"
PYTHONDONTWRITEBYTECODE=1 python3 -m unittest "$ROOT_DIR/tests/test_launch_agent_weekdays.py"
PYTHONDONTWRITEBYTECODE=1 python3 -m unittest "$ROOT_DIR/tests/test_local_settings.py"
PYTHONDONTWRITEBYTECODE=1 python3 -m unittest "$ROOT_DIR/tests/test_ensure_chrome_home.py"
bash "$ROOT_DIR/tests/test_punch_failure_control.sh"
bash "$ROOT_DIR/tests/test_session_failure_control.sh"
bash "$ROOT_DIR/tests/test_cleanup_logs.sh"
bash "$ROOT_DIR/tests/test_native_click.sh"
PYTHONDONTWRITEBYTECODE=1 python3 -m unittest "$ROOT_DIR/tests/test_inspect_tab_cleanup.py" "$ROOT_DIR/tests/test_104_home_url.py"
bash "$ROOT_DIR/tests/test_build_presence_signing.sh"
node --test "$ROOT_DIR/tests/test_punch_async_lifecycle.mjs"
node "$ROOT_DIR/tests/test_ensure_chrome_home.cjs"
bash "$ROOT_DIR/tests/test_ble_flow_native.sh"
bash "$ROOT_DIR/tests/test_ble_monitor_entries.sh"
PYTHONDONTWRITEBYTECODE=1 python3 -m unittest "$ROOT_DIR/tests/test_monitor_lifecycle.py"
