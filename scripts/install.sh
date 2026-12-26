#!/bin/bash
set -euo pipefail
TASK_SOURCE="$(cd "$(dirname "$0")" && pwd)"
if [[ ! -d "$TASK_SOURCE/NightWatch.app" ]]; then TASK_SOURCE="$TASK_SOURCE/../dist"; fi
TASK_APP="$HOME/Applications/NightWatch.app"
TASK_AGENT="$HOME/Library/LaunchAgents/local.nightwatch.agent.plist"
TASK_UID="$(id -u)"
TASK_LOGS="$HOME/Library/Logs/NightWatch"
if [[ ! -x "$TASK_SOURCE/NightWatch.app/Contents/MacOS/NightWatch" ]]; then
    printf 'Build the app first: ./scripts/build.sh\n' >&2; exit 1
fi
codesign --verify --deep --strict "$TASK_SOURCE/NightWatch.app"
mkdir -p "$HOME/Applications" "$HOME/Library/LaunchAgents" "$TASK_LOGS"
launchctl bootout "gui/$TASK_UID/local.nightwatch.agent" 2>/dev/null || true
# Only our own process is stopped during an update. Other apps are never quit.
pkill -u "$TASK_UID" -x NightWatch 2>/dev/null || true
TASK_STAGE="$HOME/Applications/.NightWatch-install-$$.app"
trap 'rm -rf "$TASK_STAGE"' EXIT
ditto "$TASK_SOURCE/NightWatch.app" "$TASK_STAGE"
if [[ -e "$TASK_APP" ]]; then rm -rf "$TASK_APP"; fi
mv "$TASK_STAGE" "$TASK_APP"
# plistlib handles paths containing spaces, quotes, XML characters and non-ASCII text.
/usr/bin/python3 - "$TASK_APP" "$TASK_AGENT" "$TASK_LOGS" <<'PY'
import sys, plistlib, pathlib
app, target, logs = sys.argv[1:]
binary = app + '/Contents/MacOS/NightWatch'
agent = {
 'Label': 'local.nightwatch.agent',
 'ProgramArguments': [binary],
 'RunAtLoad': True,
 'KeepAlive': {'PathState': {binary: True}},
 'ThrottleInterval': 2,
 'LimitLoadToSessionType': 'Aqua',
 'StandardOutPath': logs + '/stdout.log',
 'StandardErrorPath': logs + '/stderr.log',
}
pathlib.Path(target).write_bytes(plistlib.dumps(agent))
PY
chmod 644 "$TASK_AGENT"
launchctl bootstrap "gui/$TASK_UID" "$TASK_AGENT"
open "$TASK_APP"
printf '\nNightWatch installed. Enable the schedule in its window.\n'
printf 'Removal: %s/Uninstall.command\n' "$TASK_SOURCE"
