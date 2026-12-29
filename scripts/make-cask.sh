#!/bin/bash
# Writes the Homebrew cask for a released version: scripts/make-cask.sh 0.2.0 dist/GhostState-0.2.0.dmg
# Copy the result to Casks/ghost-state.rb in the tap repository (SaturdaysinthePark/homebrew-tap); then
#   brew install --cask saturdaysinthepark/tap/ghost-state
# Only for a signed and notarized DMG: Homebrew quarantines apps, and macOS refuses to open an unsigned one.
set -euo pipefail
VERSION="${1:?version, e.g. 0.2.0}"; DMG="${2:?path to the DMG}"
xcrun stapler validate "$DMG" >/dev/null 2>&1 || { [ "${ALLOW_UNSIGNED:-}" = 1 ] || { echo "$DMG is not notarized" >&2; exit 1; }; }
SHA="$(shasum -a 256 "$DMG" | cut -d' ' -f1)"
cat <<CASK
cask "ghost-state" do
  version "$VERSION"
  sha256 "$SHA"

  url "https://github.com/SaturdaysinthePark/ghost-state/releases/download/v#{version}/GhostState-#{version}.dmg"
  name "Ghost State"
  desc "Runs and routes local AI models and engines"
  homepage "https://github.com/SaturdaysinthePark/ghost-state"

  livecheck do
    url :url
    strategy :github_latest
  end

  depends_on arch: :arm64
  depends_on macos: ">= :sonoma"

  app "Ghost State.app"
  binary "#{appdir}/Ghost State.app/Contents/MacOS/ghoststate"

  uninstall quit: "app.ghoststate.GhostState"

  # The models in ~/.ghoststate/models are left alone: they are large, and yours.
  zap trash: [
    "~/Library/Application Support/GhostState",
    "~/Library/Preferences/app.ghoststate.GhostState.plist",
  ]
end
CASK
