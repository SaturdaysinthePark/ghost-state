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

# Icon: drawn by a script, so there is no binary art to keep in sync.
ICONSET="$(mktemp -d)/AppIcon.iconset"
swift scripts/make-icon.swift "$ICONSET" >/dev/null
iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/AppIcon.icns"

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
  <key>NSHumanReadableCopyright</key><string>Apache License 2.0</string>
</dict>
</plist>
PLIST

# Ad-hoc signature (inside out) so macOS keeps permissions such as notifications between launches.
# Release builds for others are signed with a Developer ID and notarized instead.
for exe in ghoststated ghoststate ghoststate-apple "Ghost State"; do
  codesign --force --options runtime --sign - "$APP/Contents/MacOS/$exe"
done
codesign --force --options runtime --sign - "$APP"
codesign --verify --strict "$APP"
echo "Built $APP"
