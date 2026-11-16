#!/bin/bash
# Builds "build/AI Watcher.app", a menu-bar-only app (no Dock icon).
set -euo pipefail
cd "$(dirname "$0")"

swift build -c release

APP="build/AI Watcher.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS"
cp .build/release/AIWatcher "$APP/Contents/MacOS/AIWatcher"
cp Info.plist "$APP/Contents/Info.plist"
codesign --force --sign - "$APP"

echo "Built $APP"
