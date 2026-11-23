#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
LOG_DIR="$PROJECT_DIR/logs"
LAUNCH_AGENTS_DIR="$HOME/Library/LaunchAgents"
LABEL_PREFIX="${PRESENCE_LAUNCH_LABEL_PREFIX:-$(git -C "$PROJECT_DIR" config --local --get presence.launchLabelPrefix 2>/dev/null || true)}"
LABEL_PREFIX="${LABEL_PREFIX:-com.example.104check}"
LABEL="$LABEL_PREFIX.arrive-monitor"
PLIST_PATH="$LAUNCH_AGENTS_DIR/$LABEL.plist"
WRAPPER="$PROJECT_DIR/scripts/run_arrive_monitor_once.sh"
STDOUT_LOG="$LOG_DIR/launchd.arrive_monitor.stdout.log"
STDERR_LOG="$LOG_DIR/launchd.arrive_monitor.stderr.log"
UID_VALUE="$(id -u)"
CHECKIN_HOUR="${CHECKIN_HOUR:-9}"
CHECKIN_MINUTE="${CHECKIN_MINUTE:-0}"

mkdir -p "$LAUNCH_AGENTS_DIR" "$LOG_DIR"
chmod +x \
  "$WRAPPER" \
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
  <key>StartCalendarInterval</key>
  <array>
    <dict>
      <key>Weekday</key>
      <integer>1</integer>
      <key>Hour</key>
      <integer>$CHECKIN_HOUR</integer>
      <key>Minute</key>
      <integer>$CHECKIN_MINUTE</integer>
    </dict>
    <dict>
      <key>Weekday</key>
      <integer>2</integer>
      <key>Hour</key>
      <integer>$CHECKIN_HOUR</integer>
      <key>Minute</key>
      <integer>$CHECKIN_MINUTE</integer>
    </dict>
    <dict>
      <key>Weekday</key>
      <integer>3</integer>
      <key>Hour</key>
      <integer>$CHECKIN_HOUR</integer>
      <key>Minute</key>
      <integer>$CHECKIN_MINUTE</integer>
    </dict>
    <dict>
      <key>Weekday</key>
      <integer>4</integer>
      <key>Hour</key>
      <integer>$CHECKIN_HOUR</integer>
      <key>Minute</key>
      <integer>$CHECKIN_MINUTE</integer>
    </dict>
    <dict>
      <key>Weekday</key>
      <integer>5</integer>
      <key>Hour</key>
      <integer>$CHECKIN_HOUR</integer>
      <key>Minute</key>
      <integer>$CHECKIN_MINUTE</integer>
    </dict>
  </array>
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

printf 'launch_agent_installed label=%s plist=%s schedule=%02d:%02d\n' \
  "$LABEL" \
  "$PLIST_PATH" \
  "$CHECKIN_HOUR" \
  "$CHECKIN_MINUTE"
