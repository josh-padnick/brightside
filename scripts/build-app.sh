#!/usr/bin/env bash
# Builds build/Brightside.app from the Swift package.
set -euo pipefail

cd "$(dirname "$0")/.."

CONFIGURATION="${CONFIGURATION:-release}"
APP="build/Brightside.app"

swift build -c "$CONFIGURATION"
BIN_DIR="$(swift build -c "$CONFIGURATION" --show-bin-path)"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN_DIR/Brightside" "$APP/Contents/MacOS/Brightside"
cp Resources/Info.plist "$APP/Contents/Info.plist"
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
plutil -lint "$APP/Contents/Info.plist" >/dev/null

# Ad-hoc by default: macOS then ties Accessibility access to this exact binary, so no other
# code can inherit it, at the cost of granting access again after each rebuild. To keep the grant
# across rebuilds, set SIGNING_IDENTITY to a code-signing identity you control and protect, such
# as an Apple Development certificate in your login keychain. Never use a key that other
# programs can read: anything signed with it would inherit Brightside's access.
codesign --force --options runtime --timestamp=none --sign "${SIGNING_IDENTITY:--}" "$APP"
codesign --verify --strict "$APP"

echo "Built $APP"
