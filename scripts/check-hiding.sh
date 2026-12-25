#!/bin/bash
set -euo pipefail
TASK_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
TASK_WORK="$TASK_ROOT/.build/hiding-check"
TASK_FIXTURE="$TASK_WORK/Fixture.app"
mkdir -p "$TASK_FIXTURE/Contents/MacOS"
cp "$TASK_ROOT/scripts/check-hiding.swift" "$TASK_WORK/main.swift"
sed '/^import NightWatchCore$/d' "$TASK_ROOT/Sources/NightWatch/AppHider.swift" > "$TASK_WORK/AppHider.swift"
CLANG_MODULE_CACHE_PATH="$TASK_ROOT/.build/module-cache" swiftc -swift-version 5 "$TASK_WORK/main.swift" "$TASK_WORK/AppHider.swift" "$TASK_ROOT/Sources/NightWatchCore/HideAttempt.swift" -o "$TASK_WORK/probe"
cp "$TASK_WORK/probe" "$TASK_FIXTURE/Contents/MacOS/Fixture"
cat > "$TASK_FIXTURE/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?><plist version="1.0"><dict><key>CFBundleIdentifier</key><string>local.nightwatch.fixture</string><key>CFBundleExecutable</key><string>Fixture</string><key>CFBundlePackageType</key><string>APPL</string><key>CFBundleName</key><string>NightWatch Fixture</string></dict></plist>
PLIST
codesign --force --sign - "$TASK_FIXTURE"
"$TASK_WORK/probe" "$TASK_FIXTURE/Contents/MacOS/Fixture" "$@"
