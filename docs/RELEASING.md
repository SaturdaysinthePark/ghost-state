# Releasing Ghost State

There are two tracks:

| | Version | On GitHub | Who is offered it |
|---|---|---|---|
| **Preview** | `0.4.0-beta.1` | **Set as a pre-release** ticked | Those with **Include preview versions** on in Settings › Updates; it starts on for anyone who installs a preview |
| **Main** | `0.4.0` | **Set as the latest release** ticked | Everyone |

Publish previews until one holds up, then the same code as the main release. Preview users are offered main releases too.

1. Set the version in `Sources/GhostCore/GhostService.swift` (`ghostStateVersion`, for example `0.2.0`) and commit.
2. Tag and push: `git tag v0.2.0 && git push origin v0.2.0`.
3. The **Release** workflow builds `GhostState-0.2.0.dmg`, its `.sha256`, and creates a **draft** release.
4. Review the draft on GitHub (notes, files), then publish it. The workflow marks it as a preview or a main release from its
   version; check that the box is right. The app's update check picks it up from there.
5. Update the README: replace the **Download** block's status note with a link to the release's DMG and
   one line on first launch (if the DMG isn't notarized, macOS needs System Settings › Privacy & Security ›
   Open Anyway the first time; Right-click › Open does it only on macOS 14).
6. Move the changes under **Unreleased** in `CHANGELOG.md` to a section for the new version, with its date.
7. If screens changed, refresh the README screenshots: `"dist/Ghost State.app/Contents/MacOS/Ghost State"
   --snapshot DIR` renders every screen with live data. Shoot them while a model is answering, with
   models whose names you are happy to publish, and check each image for anything private.

## Updates and Homebrew

- **In the app:** Settings › Updates offers **Install and Reopen** when the running app is signed with a
  Developer ID. It downloads the release's DMG and installs it only if the app inside is signed by the same
  team and is newer. Unsigned builds only link to the release page. So keep the same team for every
  release: people on an older one can't update across a change of team.
- **Homebrew:** `scripts/make-cask.sh 0.2.0 dist/GhostState-0.2.0.dmg > ghost-state.rb` writes the cask;
  put it in `Casks/` of the `SaturdaysinthePark/homebrew-tap` repository. It refuses a DMG that isn't notarized.

## Signing and notarization

Without signing, macOS warns people who download the DMG ("cannot be opened because the
developer cannot be verified"). To ship a DMG that opens cleanly you need an Apple Developer
account (USD 99 a year) and these repository secrets:

| Secret | What |
|---|---|
| `MACOS_CERTIFICATE` | Your "Developer ID Application" certificate exported as .p12, base64-encoded (`base64 -i cert.p12 \| pbcopy`) |
| `MACOS_CERTIFICATE_PWD` | The .p12 password |
| `DEVELOPER_ID` | The certificate's name, e.g. `Developer ID Application: Your Name (TEAMID)` |
| `NOTARY_APPLE_ID` | The Apple ID of the developer account |
| `NOTARY_TEAM_ID` | The team ID |
| `NOTARY_PASSWORD` | An app-specific password for that Apple ID |

Locally, the same script works: `DEVELOPER_ID="…" NOTARY_PROFILE=… scripts/make-dmg.sh`
(create the profile once with `xcrun notarytool store-credentials`).

Verify a download: `shasum -a 256 -c GhostState-0.2.0.dmg.sha256`.
