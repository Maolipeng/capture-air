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

## Batch 2: rendering and temporary file correctness
- GIF export requests a target-size ImageIO decode when the stored frame is larger than the requested output; smaller frames are not upscaled. The original archive is unchanged. No claim about PNG decoder peak RSS without Instruments.
- Pixel effect cache uses a single retained source identity, exact parameter keys, and locked invalidation; at most one extra source image is retained until source switch or cache clear. Alternating documents may reduce hit rate. Compare peak RSS and hit rate on 5K/dual-display workflows before merge.
- Temporary screenshot paths and stitched MP4 filenames use UUIDs to avoid same-second collisions.
- Regression assertions cover GIF no-upscale/zero limit and effect cache identity, parameter distinction, and clear behavior.

## Batch 3: behavior-preserving source extraction
- Extract image document models, preview zoom, library models, recording sink/setup UI, image editor model/canvas and feedback/diff sheets into dedicated files. Only cross-file top-level visibility is widened to module-internal; private implementation stays private. No public API or storage format changes intended.
- Regression tests cover Codable round-trip of all annotation shapes, redaction count, zoom boundaries and clipboard transforms. Existing core regression suite remains in place.
- Run the full macOS CI suite after extraction; manual editor, capture, recording and sheet interaction checks are still required.

- CI run 48022830352 stopped at compilation because the macOS runner SDK lacks CIContext Sendable conformance. Use a narrow nonisolated(unsafe) declaration for the documented thread-safe shared context; do not disable Swift 6 concurrency checks globally. Re-run the full suite before merge.

- CI 48023034715 progressed past the shared CIContext error but found a canvas access-level issue and macOS 15 SDK compatibility errors for SCShareableContent, AVAssetTrack and TranslationError.notInstalled. Narrow access level to fileprivate, use scoped preconcurrency imports at framework boundaries, and retain a missing-language-pack fallback compatible with the older SDK. No global concurrency flags changed. Full test execution is still pending.
