#!/bin/bash
# Builds "Ghost State.app" and packages it as dist/GhostState-VERSION.dmg (drag to Applications),
# with a .sha256 file next to it.
#
# Signing for distribution is optional and driven by the environment:
#   DEVELOPER_ID     "Developer ID Application: Your Name (TEAMID)" (from your keychain)
#   NOTARY_PROFILE   a profile saved with: xcrun notarytool store-credentials NAME ...
# Without DEVELOPER_ID the app is signed ad hoc: fine for testing, but other Macs will warn.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

scripts/build-app.sh release
VERSION="$(sed -n 's/^public let ghostStateVersion = "\(.*\)"/\1/p' Sources/GhostCore/GhostService.swift)"
APP="dist/Ghost State.app"
DMG="dist/GhostState-$VERSION.dmg"

if [ -n "${DEVELOPER_ID:-}" ]; then
  echo "Signing with $DEVELOPER_ID…"
  for exe in ghoststated ghoststate ghoststate-apple "Ghost State"; do
    codesign --force --options runtime --preserve-metadata=entitlements --timestamp --sign "$DEVELOPER_ID" "$APP/Contents/MacOS/$exe"
  done
  codesign --force --options runtime --preserve-metadata=entitlements --timestamp --sign "$DEVELOPER_ID" "$APP"   # keeps the microphone (Transcribe)
  codesign --verify --strict --deep "$APP"
fi

STAGE="$(mktemp -d)"
trap 'rm -rf "$STAGE"' EXIT
cp -R "$APP" "$STAGE/"
ln -s /Applications "$STAGE/Applications"
rm -f "$DMG"
hdiutil create -volname "Ghost State" -srcfolder "$STAGE" -ov -format UDZO "$DMG" >/dev/null

if [ -n "${DEVELOPER_ID:-}" ]; then
  codesign --force --timestamp --sign "$DEVELOPER_ID" "$DMG"
  if [ -n "${NOTARY_PROFILE:-}" ]; then
    echo "Notarizing (this takes a few minutes)…"
    xcrun notarytool submit "$DMG" --keychain-profile "$NOTARY_PROFILE" --wait
    xcrun stapler staple "$DMG"
  fi
fi

(cd dist && shasum -a 256 "$(basename "$DMG")" > "$(basename "$DMG").sha256")
echo "Built $DMG"
[ -n "${DEVELOPER_ID:-}" ] || echo "Note: signed ad hoc only. Set DEVELOPER_ID (and NOTARY_PROFILE) for a release others can open without warnings."
