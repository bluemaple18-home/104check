#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
LABEL_PREFIX="${PRESENCE_LAUNCH_LABEL_PREFIX:-$(git -C "$PROJECT_DIR" config --local --get presence.launchLabelPrefix 2>/dev/null || true)}"
LABEL_PREFIX="${LABEL_PREFIX:-com.example.104check}"
LABEL="$LABEL_PREFIX.arrive-monitor"
PLIST_PATH="$HOME/Library/LaunchAgents/$LABEL.plist"
UID_VALUE="$(id -u)"

/bin/launchctl bootout "gui/$UID_VALUE" "$PLIST_PATH" >/dev/null 2>&1 || true
rm -f "$PLIST_PATH"

printf 'launch_agent_removed label=%s\n' "$LABEL"
