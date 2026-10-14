#!/usr/bin/env bash
set -euo pipefail

EXPECTED_MODE="${1:-}"
case "$EXPECTED_MODE" in
  arrive|leave) ;;
  *)
    printf 'invalid expected mode: %s\n' "$EXPECTED_MODE" >&2
    exit 2
    ;;
esac

PGREP_BIN="${PRESENCE_PGREP_BIN:-/usr/bin/pgrep}"
PS_BIN="${PRESENCE_PS_BIN:-/bin/ps}"
KILL_BIN="${PRESENCE_KILL_BIN:-/bin/kill}"

pids="$($PGREP_BIN -x presence-native 2>/dev/null || true)"
[[ -n "$pids" ]] || exit 0

while IFS= read -r pid; do
  [[ "$pid" =~ ^[0-9]+$ ]] || continue
  command_line="$($PS_BIN -p "$pid" -o command= 2>/dev/null || true)"
  case "$command_line" in
    *--stop-after-arrive*) actual_mode="arrive" ;;
    *--stop-after-leave*) actual_mode="leave" ;;
    *) actual_mode="unknown" ;;
  esac

  if [[ "$actual_mode" != "unknown" && "$actual_mode" != "$EXPECTED_MODE" ]]; then
    "$KILL_BIN" -TERM "$pid"
    printf 'stopped_mismatched_monitor pid=%s actual=%s expected=%s\n' "$pid" "$actual_mode" "$EXPECTED_MODE"
  fi
done <<<"$pids"
