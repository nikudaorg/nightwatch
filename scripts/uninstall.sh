#!/bin/bash
set -euo pipefail
TASK_UID="$(id -u)"
TASK_AGENT="$HOME/Library/LaunchAgents/local.nightwatch.agent.plist"
launchctl bootout "gui/$TASK_UID/local.nightwatch.agent" 2>/dev/null || true
rm -f "$TASK_AGENT"
# This only targets NightWatch, never any app managed by NightWatch.
pkill -u "$TASK_UID" -x NightWatch 2>/dev/null || true
rm -rf "$HOME/Applications/NightWatch.app"
printf 'NightWatch removed. Saved allowances remain in ~/Library/Application Support/NightWatch.\n'
