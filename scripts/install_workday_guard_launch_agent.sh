#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
LOG_DIR="$PROJECT_DIR/logs"
LAUNCH_AGENTS_DIR="$HOME/Library/LaunchAgents"
PLIST_PATH="$LAUNCH_AGENTS_DIR/com.example.104check.workday-guard.plist"
LABEL="com.example.104check.workday-guard"
WRAPPER="$PROJECT_DIR/scripts/ensure_workday_monitor.sh"
STDOUT_LOG="$LOG_DIR/launchd.workday_guard.stdout.log"
STDERR_LOG="$LOG_DIR/launchd.workday_guard.stderr.log"
UID_VALUE="$(id -u)"
START_INTERVAL_SECONDS="${START_INTERVAL_SECONDS:-300}"

mkdir -p "$LAUNCH_AGENTS_DIR" "$LOG_DIR"
chmod +x \
  "$WRAPPER" \
  "$PROJECT_DIR/scripts/start_workday_monitor.sh" \
  "$PROJECT_DIR/scripts/start_arrive_monitor.sh" \
  "$PROJECT_DIR/scripts/start_leave_monitor.sh"

cat >"$PLIST_PATH" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key>
  <string>$LABEL</string>
  <key>ProgramArguments</key>
  <array>
    <string>$WRAPPER</string>
  </array>
  <key>WorkingDirectory</key>
  <string>$PROJECT_DIR</string>
  <key>RunAtLoad</key>
  <true/>
  <key>StartInterval</key>
  <integer>$START_INTERVAL_SECONDS</integer>
  <key>StandardOutPath</key>
  <string>$STDOUT_LOG</string>
  <key>StandardErrorPath</key>
  <string>$STDERR_LOG</string>
</dict>
</plist>
PLIST

/bin/launchctl bootout "gui/$UID_VALUE" "$PLIST_PATH" >/dev/null 2>&1 || true
/bin/launchctl bootstrap "gui/$UID_VALUE" "$PLIST_PATH"
/bin/launchctl enable "gui/$UID_VALUE/$LABEL"

printf 'launch_agent_installed label=%s plist=%s interval=%s\n' \
  "$LABEL" \
  "$PLIST_PATH" \
  "$START_INTERVAL_SECONDS"
