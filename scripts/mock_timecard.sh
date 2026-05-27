#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
cd "$PROJECT_DIR"

mkdir -p logs
printf '{"timestamp":"%s","mock_timecard_event":"%s"}\n' \
  "${TIMECARD_TIMESTAMP:-unknown}" \
  "${TIMECARD_EVENT:-unknown}" >> logs/mock_timecard.jsonl
