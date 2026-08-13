#!/usr/bin/env bash
set -euo pipefail

click_x="${1:-}"
click_y="${2:-}"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
NATIVE_BIN="${TIMECARD_NATIVE_BIN:-$PROJECT_DIR/PresenceNative.app/Contents/MacOS/presence-native}"

if [[ ! "$click_x" =~ ^[0-9]+$ ]] || [[ ! "$click_y" =~ ^[0-9]+$ ]]; then
  printf 'invalid_screen_point x=%s y=%s\n' "$click_x" "$click_y" >&2
  exit 2
fi

if [[ ! -x "$NATIVE_BIN" ]]; then
  printf 'native_click_binary_unavailable path=%s\n' "$NATIVE_BIN" >&2
  exit 3
fi

"$NATIVE_BIN" --click-screen-point "$click_x" "$click_y"
