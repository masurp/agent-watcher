#!/bin/bash
# Builds "build/Agent Watcher.app", a menu-bar-only app (no Dock icon).
set -euo pipefail
cd "$(dirname "$0")"

swift build -c release

APP="build/Agent Watcher.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS"
cp .build/release/AIWatcher "$APP/Contents/MacOS/AIWatcher"
cp Info.plist "$APP/Contents/Info.plist"

# App icon, drawn by the app itself so it matches the menu bar and panel mark.
mkdir -p "$APP/Contents/Resources"
ICONSET="$(mktemp -d)/AppIcon.iconset"
.build/release/AIWatcher --make-iconset "$ICONSET"
iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/AppIcon.icns"
rm -rf "$(dirname "$ICONSET")"
codesign --force --sign - "$APP"
# Let Finder, Spotlight and Login Items pick up a changed icon.
touch "$APP"
/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "$APP" >/dev/null 2>&1 || true

echo "Built $APP"
