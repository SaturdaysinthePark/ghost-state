# Releasing Ghost State

1. Set the version in `Sources/GhostCore/GhostService.swift` (`ghostStateVersion`, for example `0.2.0`) and commit.
2. Tag and push: `git tag v0.2.0 && git push origin v0.2.0`.
3. The **Release** workflow builds `GhostState-0.2.0.dmg`, its `.sha256`, and creates a **draft** release.
4. Review the draft on GitHub (notes, files), then publish it. The app's update check picks it up
   from there.
5. Update the README: replace the **Download** block's status note with a link to the release's DMG and
   one line on first launch (if the DMG isn't notarized, macOS needs Right-click › Open the first time).
6. Move the changes under **Unreleased** in `CHANGELOG.md` to a section for the new version, with its date.
7. If screens changed, refresh the README screenshots: `"dist/Ghost State.app/Contents/MacOS/Ghost State"
   --snapshot DIR` renders every screen with live data. Shoot them while a model is answering, with
   models whose names you are happy to publish, and check each image for anything private.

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
