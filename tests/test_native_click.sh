#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TMP_DIR="$(mktemp -d "${TMPDIR:-/tmp}/104check-native-click-test.XXXXXX")"
trap 'rm -rf "$TMP_DIR"' EXIT

cat >"$TMP_DIR/presence-native" <<'SH'
#!/usr/bin/env bash
printf '%s\n' "$*" >"$NATIVE_CLICK_CAPTURE"
SH
chmod +x "$TMP_DIR/presence-native"

NATIVE_CLICK_CAPTURE="$TMP_DIR/capture.txt" \
  TIMECARD_NATIVE_BIN="$TMP_DIR/presence-native" \
  bash "$ROOT_DIR/scripts/click_screen_point.sh" 500 300

grep -qx -- '--click-screen-point 500 300' "$TMP_DIR/capture.txt"

NATIVE_CLICK_CAPTURE="$TMP_DIR/access-capture.txt" \
  "$TMP_DIR/presence-native" --check-click-access
grep -qx -- '--check-click-access' "$TMP_DIR/access-capture.txt"

set +e
TIMECARD_NATIVE_BIN="$TMP_DIR/presence-native" \
  bash "$ROOT_DIR/scripts/click_screen_point.sh" invalid 300 >/dev/null 2>&1
invalid_exit="$?"
set -e
[[ "$invalid_exit" -eq 2 ]]

printf '%s\n' 'native click tests passed'
