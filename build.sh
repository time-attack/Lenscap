#!/bin/bash
# Build a local macOS app bundle without changing an existing installation.
set -euo pipefail
cd "$(dirname "$0")"
CONFIG=${CONFIG:-release}
swift build -c "$CONFIG"
BIN=$(swift build -c "$CONFIG" --show-bin-path)/Lenscap
APP=build/Lenscap.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/Lenscap"
cp Resources/Info.plist "$APP/Contents/Info.plist"
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
codesign --force --options runtime --timestamp=none --entitlements Resources/Lenscap.entitlements --sign "${IDENTITY:--}" "$APP"
codesign --verify --strict --verbose=1 "$APP"
echo "Built $APP"
