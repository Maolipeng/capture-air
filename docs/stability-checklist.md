# Stability hardening / 稳定性专项

This branch is intentionally incremental. No version bump or release.

## Implemented
- AI requests: HTTPS or HTTP loopback only, reject URL credentials, no redirects, ephemeral session without cookies/cache; update Keychain items before attempting insertion.
- Screenshot staging files: owner-only permissions.
- Opt-in Developer ID signing with hardened runtime and secure timestamp.

## Before merge
- Run `swift test` and `./scripts/build-app.sh` on macOS with Swift 6.
- Verify streaming and nonstreaming AI responses; a redirect must fail without sending to its target.
- Verify local HTTP model endpoints and existing Keychain entries.
- Verify screenshot save collision handling, permissions, copy/paste, editor, history, and material kits.
- Test multi-monitor 1x/2x, display hotplug, sleep/wake, 60/120Hz, 500 captures and 60-minute recording; record peak RSS, disk usage, dropped frames and A/V sync.
- Distribution: explicitly select Developer ID Application identity with `CAPTURE_AIR_DISTRIBUTION=1 CAPTURE_AIR_SIGN_IDENTITY=...`. Notarization, stapling and updater remain separate tasks.

## Remaining
- Opt-in privacy mode must cover history originals, clipboard, stash, thumbnails, OCR, AI and project kits; do not silently change editable history semantics.
- GIF crash recovery must distinguish active archives from abandoned archives (including multiple instances).
- Split capture/editor/store/recorder modules in small behavior-preserving PRs.
- Add automated macOS build/test and release validation. No performance improvement claims without measurements.
