#!/bin/bash
# Builds "Ghost State.app" into dist/: the app, its background helper and the CLI, ad-hoc signed.
# Usage: scripts/build-app.sh [debug|release]   (default: release)
set -euo pipefail

CONFIG="${1:-release}"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

BUNDLE_ID="${GHOSTSTATE_BUNDLE_ID:-app.ghoststate.GhostState}"
VERSION="$(sed -n 's/^public let ghostStateVersion = "\(.*\)"/\1/p' Sources/GhostCore/GhostService.swift)"
SHORT_VERSION="${VERSION%%-*}"
APP="dist/Ghost State.app"

echo "Building $CONFIG ($VERSION)…"
swift build -c "$CONFIG" --product GhostStateApp
swift build -c "$CONFIG" --product ghoststated
swift build -c "$CONFIG" --product ghoststate
swift build -c "$CONFIG" --product ghoststate-apple
BIN="$(swift build -c "$CONFIG" --show-bin-path)"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN/GhostStateApp" "$APP/Contents/MacOS/Ghost State"
cp "$BIN/ghoststated" "$BIN/ghoststate" "$BIN/ghoststate-apple" "$APP/Contents/MacOS/"
# Debug symbols name the folders of the Mac that built them; people who download the app don't need either.
[ "$CONFIG" = debug ] || strip -S "$APP/Contents/MacOS/"*

# Icons: drawn by a script, so there is no binary art to keep in sync. Violet is the app's own icon;
# dark is the other choice in Settings (AppIconChoice loads it by this name).
ICONS="$(mktemp -d)"
swift scripts/make-icon.swift "$ICONS/AppIcon.iconset" violet >/dev/null
swift scripts/make-icon.swift "$ICONS/AppIconDark.iconset" dark >/dev/null
iconutil -c icns "$ICONS/AppIcon.iconset" -o "$APP/Contents/Resources/AppIcon.icns"
iconutil -c icns "$ICONS/AppIconDark.iconset" -o "$APP/Contents/Resources/AppIconDark.icns"

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>Ghost State</string>
  <key>CFBundleDisplayName</key><string>Ghost State</string>
  <key>CFBundleIdentifier</key><string>$BUNDLE_ID</string>
  <key>CFBundleExecutable</key><string>Ghost State</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleURLTypes</key>
  <array><dict>
    <key>CFBundleURLName</key><string>Ghost State link</string>
    <key>CFBundleURLSchemes</key><array><string>ghoststate</string></array>
  </dict></array>
  <key>CFBundleShortVersionString</key><string>$SHORT_VERSION</string>
  <key>CFBundleVersion</key><string>$VERSION</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSApplicationCategoryType</key><string>public.app-category.developer-tools</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSMicrophoneUsageDescription</key><string>Ghost State records when you press Record on the Transcribe screen, and turns it into text on this Mac.</string>
  <key>NSHumanReadableCopyright</key><string>Apache License 2.0</string>
</dict>
</plist>
PLIST

# Ad-hoc signature (inside out) so macOS keeps permissions such as notifications between launches.
# Release builds for others are signed with a Developer ID and notarized instead.
for exe in ghoststated ghoststate ghoststate-apple; do
  codesign --force --options runtime --sign - "$APP/Contents/MacOS/$exe"
done
# Only the app itself may use the microphone (Transcribe), and only once macOS has asked.
ENTITLEMENTS="$ICONS/app.entitlements"
cat > "$ENTITLEMENTS" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict><key>com.apple.security.device.audio-input</key><true/></dict></plist>
PLIST
codesign --force --options runtime --entitlements "$ENTITLEMENTS" --sign - "$APP"
codesign --verify --strict "$APP"
echo "Built $APP"
