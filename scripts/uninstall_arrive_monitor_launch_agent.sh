#!/usr/bin/env bash
set -euo pipefail

PLIST_PATH="$HOME/Library/LaunchAgents/com.example.104check.arrive-monitor.plist"
LABEL="com.example.104check.arrive-monitor"
UID_VALUE="$(id -u)"

/bin/launchctl bootout "gui/$UID_VALUE" "$PLIST_PATH" >/dev/null 2>&1 || true
rm -f "$PLIST_PATH"

printf 'launch_agent_removed label=%s\n' "$LABEL"
