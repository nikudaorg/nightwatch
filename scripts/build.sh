#!/bin/bash
set -euo pipefail
TASK_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$TASK_ROOT"
./scripts/swift.sh build -c release --product NightWatch -debug-info-format none
TASK_BIN="$(./scripts/swift.sh build -c release --show-bin-path)"
TASK_APP="$TASK_ROOT/dist/NightWatch.app"
mkdir -p "$TASK_APP/Contents/MacOS" "$TASK_APP/Contents/Resources"
cp "$TASK_BIN/NightWatch" "$TASK_APP/Contents/MacOS/NightWatch"
cp Resources/Info.plist "$TASK_APP/Contents/Info.plist"
TASK_REVISION="$(git rev-parse HEAD)"
/usr/bin/plutil -insert NightWatchSourceRevision -string "$TASK_REVISION" "$TASK_APP/Contents/Info.plist"
cp scripts/install.sh dist/Install.command
cp scripts/uninstall.sh dist/Uninstall.command
cp README.md dist/README.md
chmod +x "$TASK_APP/Contents/MacOS/NightWatch" dist/Install.command dist/Uninstall.command
codesign --force --sign - --identifier local.nightwatch.app "$TASK_APP"
TASK_STAGE="$TASK_ROOT/.build/distribution/NightWatch"
rm -rf "$TASK_STAGE"
mkdir -p "$TASK_STAGE"
ditto "$TASK_APP" "$TASK_STAGE/NightWatch.app"
cp dist/Install.command dist/Uninstall.command dist/README.md "$TASK_STAGE/"
if [[ -f VERIFICATION.md ]]; then
    cp VERIFICATION.md "$TASK_STAGE/VERIFICATION.md"
fi
ditto -c -k --sequesterRsrc --keepParent "$TASK_STAGE" "$TASK_ROOT/dist/NightWatch.zip"
printf 'Built %s\n' "$TASK_APP"
