# Capture Air (拾屏)

<p align="left">
  <strong>English</strong> | <a href="./README.zh-CN.md">简体中文</a>
</p>

A **native, zero-dependency, local-first** macOS menu-bar visual productivity suite built with Swift 6, SwiftUI, AppKit, ScreenCaptureKit, Vision, AVFoundation, and SQLite3.  
Capture across displays, annotate with 16 non-destructive tools, stitch scrolling screenshots, run on-device OCR and translation, and record demos with webcam PiP and click auto-zoom. Organize deliveries in Project Material Kits and preserve original files in Evidence & Verification.

## Download & Install

**macOS 14 Sonoma or later.** Choose Apple Silicon for M-series Macs or Universal for Intel Macs. Both architectures are available on the [official download page](https://maolipeng.github.io/capture-air/#download).

| v0.6.7 | LZMA DMG | ZIP |
| --- | --- | --- |
| Apple Silicon (M-series) | [4.08 MiB](https://github.com/Maolipeng/capture-air/releases/download/v0.6.7/CaptureAir-v0.6.7-arm64.dmg) | [5.00 MiB](https://github.com/Maolipeng/capture-air/releases/download/v0.6.7/CaptureAir-v0.6.7-arm64.zip) |
| Universal (Apple Silicon + Intel) | [6.63 MiB](https://github.com/Maolipeng/capture-air/releases/download/v0.6.7/CaptureAir-v0.6.7-universal.dmg) | [8.58 MiB](https://github.com/Maolipeng/capture-air/releases/download/v0.6.7/CaptureAir-v0.6.7-universal.zip) |

This release uses an Apple Development signature and has not been notarized by Apple.

Open the DMG or extract the ZIP, then drag Capture Air into Applications. [Release notes](https://github.com/Maolipeng/capture-air/releases/tag/v0.6.7) · [SHA-256 checksums](https://github.com/Maolipeng/capture-air/releases/download/v0.6.7/SHA256SUMS.txt) · [All releases](https://github.com/Maolipeng/capture-air/releases)

---

## Built For

* **Engineers & QA**: Verify UI alignment with **Visual Diff (PNG/JPG/PSD)** and **Auto-Spacing Crosshair Pixel Measurement**; record bug repros with isolated single-window capture, keystroke overlay, 60fps cursor trail, and press `⌘C` to paste MP4 directly into Slack/Linear; export privacy-safe **Bug Feedback Bundles** and auto-redact API keys/tokens before sharing.
* **Product Managers & Designers**: Pin reference mockups at 1:1 Retina scale with **Ghost Mode (click-through)**; compare 2–4 screenshots side-by-side with **Multi-Image Collage**, 2× circular Loupe magnification, and 8 gradient beautify presets; reopen past screenshots from History with **non-destructive annotation re-editing**.
* **Educators, DevRel & Content Creators**: Record polished product demos with a **circular Webcam PiP bubble**, **click-driven Auto-Zoom (with live GPU preview & per-click editing)**, **gradient video canvas**, **mid-clip cuts**, and live `⌥⇧M` step markers that auto-generate Markdown visual guides.
* **Everyday Knowledge Workers**: Freeze any screen for instant **silent OCR (`⌥⇧O`)**, **on-device offline translation (macOS 15+)**, **floating clipboard (`⌥⇧V`)** with password-manager exclusion, and **Project Material Kits** that auto-collect, rename, and ZIP deliverables.

---

## Feature Overview

**Crop in the image editor.** Trim excess content from scrolling captures or any screenshot. Drag the edges or corners, press Return to apply or Esc to cancel, and use ⌘Z to undo.

| Area | Highlights |
| --- | --- |
| **Instant & Cross-Display Capture** | `⌥⇧A` freezes **all connected displays in parallel** — capture directly on any secondary screen or **drag seamlessly across displays with automatic mixed-DPI stitching** (2× Retina + 1× external). `Space` toggles Area/Window, hold `Space` while dragging to reposition or `⌥` to resize from center, `⌘+Drag` moves in edit mode, arrow keys nudge 1pt/10pt (`⌥+arrows` resize), `Return` copies immediately, `⌥⇧F` captures full screen, `⌥⇧R` reuses last selection; configurable cursor inclusion, shutter sound, full-screen crosshair guides, transparent window shadows, 1-click window copy, `3s/5s/10s` delay, default save format (PNG/JPEG/WebP), and draggable top Mode Bar. |
| **16 Non-Destructive Annotations & Studio Editor** | All **16 source-pixel tools** laid out in a zero-jitter fixed 2-row toolbar (Move, Arrow, Line, Rectangle, Ellipse, Freehand, Highlighter, Text, Callout, Counter, Review Stamps `✓/✕/★/?`, **2× Circular Loupe**, Spotlight, **Gaussian Blur**, Pixelate, Solid Redact). Unified drag-resize handles, **1-click redaction style switching** (`Blur ↔ Pixelate ↔ Solid`), double-click inline text re-editing, `⌥`-drag any layer without switching tools, per-tool color memory, GPU pixel-effect caching, 8 gradient beautify backgrounds, auto-contrast watermarks, and Display P3 color preservation. |
| **Non-Destructive History & Stacked Quick Overlay** | **Re-open historical screenshots with original clean pixels & live vector annotations intact**; transactional SQLite history deletion protects Stash & Project Kit items; **stacked bottom-right Quick Overlay (up to 4 cards)** with drag-to-send auto-dismiss, keyboard shortcuts (`⌘C`/`⌘S`/`⌘E`/`⌘W`/`Esc`), pin-lock, batch stash, and inline Project Kit labeling; **Project Material Kits** auto-collect & export sequentially numbered folders, ZIPs, and Markdown manifests. |
| **Auto-Scroll Long Screenshots** | One-click **adaptive Auto-Scroll Capture** (closed-loop step control adapts to Safari, Electron, Xcode, and chat apps; auto-stops at bottom; instant manual takeover) + **bidirectional manual scroll stitching (up & down)** with fast-scroll bridging and **in-place lazy-load frame refresh**; **Scroll Cleanup** menu to **auto-remove moving scrollbars**, **freeze or auto-crop fixed sidebars**, **trim sticky footers/input bars**, suppress floating badges, prefer **blank-row seams with subtle feathering**, or switch to Raw Evidence Mode; **live scrollable preview panel** with Seam Inspect, up to 16,000 px height, plus **smart whitespace-aware multi-page export (Chat HD / 3:4 / 16:9 / A4 PDF)** in the editor. |
| **Light-Demo Screen Recorder & GIF** | Area, Full-Screen, and **Single-Window isolated recording (MP4 & GIF — notifications stay out of frame)**; **Circular/Rounded Webcam PiP bubble** (zero export overhead); **privacy-safe Keystroke Overlay** (shortcuts & action keys only, never plain typing/passwords); crash-safe **Auto-Hide Desktop Icons**; System Audio + Microphone (macOS 15+) auto-mixed into a single universal stereo AAC track; partial MP4 segment recovery & retry fallback; 60fps cursor trail & click ripples; **GIF Studio target-size export (≤5 MB / ≤10 MB for WeChat, Slack & GitHub)**; **MP4 Studio with live GPU preview for Click Auto-Zoom (per-click toggle/focus/scale editing), Gradient Beautify, Mid-Clip Cuts, lossless trim, `⌘C` copy, and `⌥⇧M` Markdown Step Guides**. |
| **On-Device OCR, Smart Redaction & Offline Translate** | Single-pass Apple Vision OCR + QR/Barcode detection; **`⌥⇧O` Silent OCR straight to clipboard**, **1-click Unwrap Hard Line Breaks**, **Code Indentation**, **Markdown & TSV tables**; substring-level **Smart Redaction** for emails, phones, API keys, and JWTs; macOS 15+ **on-device `TranslationSession`** with auto-detection, multi-line layout preservation, and **1-click Bilingual Copy**. |
| **Precision Dev & QA Utilities** | 11×11 Loupe Color Picker (HEX/RGB + arrow nudge), **Shottr-style Auto-Spacing Crosshair Pixel Measurement** (hover to measure 4-way distance to nearest UI edges + drag diagonal ruler + `⌘C` copy), **Visual Diff (import PNG/JPG/PSD baselines, 4 compare modes, 1x/2x scale alignment)**, and **Bug Feedback Bundles**. |
| **Evidence & Verification** | Archive originals with a SHA-256 manifest, optionally request RFC 3161 timestamps, and export a folder that recipients can verify independently. |
| **Whiteboard, Live Mirror, AI & Automation** | **`⌥⇧D` Full-Screen Transparent Whiteboard**, **Live Area/Window PiP Mirror**, Keychain-backed **AI Assistant** with pre-send preview, and **Super Actions** with Shortcuts and local script steps. English and Simplified Chinese are available throughout the app. |

---

## Evidence & Verification

Open **Library & Pins → Evidence & Verification…** to archive files such as screenshots and recordings. Capture Air keeps a local copy and records each file’s SHA-256 hash in a manifest.

- The image editor offers separate archive actions for the unedited original and the edited or stitched output when available. These records describe what was archived and include source and device-reported capture metadata when available.
- **Timestamp → Mainland China** supports configurable RFC 3161 endpoints and a portal workflow. Export `manifest.json`, select File/Data Certification and Confidential Certification in the [UniTrust portal](https://ipr.tsa.cn/), then import the DER-encoded `.tsa` issued for that manifest with an independently obtained trust anchor. Leave the original request blank if issuance did not use a `.tsq`. Direct access uses the endpoint, certificate, and any credentials supplied by the provider.
- **Set Up UniTrust…** prefills UniTrust’s PDF timestamp endpoint and HTTP Basic authentication. Use credentials authorized for evidence manifest timestamping and the corresponding root certificate, or enter a dedicated HTTPS endpoint supplied by UniTrust. After saving, request timestamps directly from **Timestamp → Mainland China**. Passwords are stored in macOS Keychain. [UniTrust API onboarding](https://www.tsa.cn/hangye/235.html)
- **Timestamp → International** offers Sectigo, DFN-PKI, FreeTSA, and configured international RFC 3161 services. After confirmation, direct requests send the manifest hash, protocol fields, and any configured service credentials. The provider can see the request IP. Files, filenames, and the manifest stay on the Mac.
- **Timestamp → Export Timestamp Request…** saves the immutable manifest and an RFC 3161 request for a provider of your choice. **Attach External Timestamp…** accepts a DER response or token, an independently obtained trust anchor, and the original request if available. With no original request, verification reports that the nonce could not be checked.
- An archive can carry timestamps from several issuers over the same immutable manifest. Use the Timestamp menu to request or attach another one. The evidence folder preserves each response and reports its verification separately.
- **Evidence → Auto Timestamp** is off by default. Choose a service to archive unedited screenshots and completed MP4/GIF recordings before requesting a timestamp in the background. The manifest records the source app when known, device capture time, and recording end time. Originals are kept on the Mac, including pixels before annotations or redactions. Failed timestamp requests can be retried from the archive. Right-click an archive to delete it.
- **Export Folder…** adds a machine-readable `verification.json` report and a Mainland China submission worksheet, `CN-evidence-index.txt`. Recipients can choose **Verify Folder…** and independently select an anchor for an external issuer. The folder carries the original timestamp material.
- Add case names, evidence numbers, source descriptions, and related notes to the record before export. Capture Air saves these separately in `annotations.json` and uses them to fill the submission worksheet. Changes to these notes leave the timestamped manifest intact.
- The Chinese verification guide, `中文核验说明.txt`, lists the signing organization, UTC issuance time, and receipt for each timestamp, with OpenSSL commands for independent verification.
- A valid timestamp establishes that the matching bytes existed by issuance. Verification reports the trust anchor, request match, and limits of offline revocation checking. Service qualification, including under [eIDAS Articles 41–42](https://eur-lex.europa.eu/eli/reg/2014/910/2024-05-20), requires checking the relevant service and its status at issuance.

## Super Actions

From the image editor, run a workflow that chains built-in actions, a configured macOS shortcut, or a local Bash, Zsh, or Python script. Check the step’s input, output, and timeout settings before running it. Retry keeps completed steps for the same workflow and input. Pinning, Stash, and AI preview steps require the Super Actions window.

## Requirements & Privacy

* **Minimum OS**: macOS 14.0 Sonoma (Apple Silicon & Intel supported).
* **Progressive Enhancements**:
  * **macOS 14+**: Full capture, annotations, Studio Editor, scrolling capture, Vision OCR, QR, smart redaction, SQLite library, MP4/GIF recording, system audio, webcam PiP, auto-zoom studio, whiteboard, live mirror, AI panel, and Super Actions.
  * **macOS 15+**: On-device offline translation (`TranslationSession`) and native ScreenCaptureKit microphone track.
  * **macOS 15.4+**: System clipboard access behavior detection (`NSPasteboard.accessBehavior`).
  * **Classic Frosted** on macOS 14 and 15 supports dragging across capture modes and opening the More menu with Tab.
  * **macOS 26+**: Liquid Glass on supported surfaces. Choose **Auto**, **Classic**, or **Liquid Glass** under the app’s surface settings when available.
* **On-Demand Permissions (100% Local-First)**:
  * **Screen Recording**: Requested on first capture/recording/mirror; quick link in menu bar.
  * **Microphone & Camera**: Requested only when you explicitly turn on narration or webcam PiP; hardware capture stops immediately when recording ends.
  * **Accessibility (Optional)**: Only needed for double-click auto-paste in the Floating Clipboard or Auto-Scroll; gracefully falls back to copy/manual scroll without it.
  * **Network**: Offline by default. HTTPS requests are made after confirming an AI or timestamp request, or when automatic timestamping is enabled.

---

## Keyboard Shortcuts

| Context | Action | Shortcut |
| --- | --- | --- |
| **Global Hotkeys** (modifier `⌥⇧`/`⌃⌥`/`⌃⇧`/`⌘⇧`/`⌃⌥⇧` & keys customizable) | Area / Cross-Display Capture (opens Mode Bar) | `⌥⇧A` |
| | Capture Window | `⌥⇧W` |
| | Capture Full Screen | `⌥⇧F` |
| | Scrolling Long Capture | `⌥⇧L` |
| | Reuse Last Selection | `⌥⇧R` |
| | Silent OCR to Clipboard | `⌥⇧O` |
| | Floating Clipboard Panel | `⌥⇧V` |
| | Pin Clipboard Image to Screen | `⌥⇧P` |
| | Screen Whiteboard (Start / Toggle Click-Through) | `⌥⇧D` |
| **Capture Mode Bar** | Switch Area / Scroll / Video / GIF / OCR | `1` / `2` / `3` / `4` / `5` |
| **Selection & Canvas** | Toggle Area ↔ Window | `Space` |
| | Move Selection While Dragging / Resize From Center | `Hold Space` / `Hold ⌥` |
| | Move Area in Edit Mode / Reselect Outside | `⌘ + Drag` / Click outside |
| | Copy Screenshot | `Return` or `⌘C` |
| | Quick Save / Save As | `⌘S` / `⇧⌘S` |
| | Undo / Redo Annotation | `⌘Z` / `⇧⌘Z` |
| | Open in Studio Image Editor | `⌘E` |
| | OCR & QR Detection | `⌘O` |
| | Move Layer Without Switching Tool | `⌥ + Drag` |
| | Nudge Selection / Resize Selection | `↑ ↓ ← →` (`⇧` 10pt, `⌥` resize) |
| **Quick Overlay** | Copy / Save / Edit / Close (after clicking main card) | `⌘C` / `⌘S` / `⌘E` / `⌘W` or `Esc` |
| **Studio Editor** | Fit Window / Fit Width / Actual Size (100%) | `⌘0` / `⌘9` / `⌘1` |
| | Select multiple annotations with the Move tool | `⇧ + Click` |
| | Group / Ungroup annotations | `⌘G` / `⇧⌘G` |
| | Copy / Paste annotation color and stroke width | `⌥⌘C` / `⌥⌘V` |
| | Zoom / Toggle Inspector / Pan | `⌘+` `⌘-` / `⌥⌘I` / `Space + Drag` |
| **While Recording** | Add Visual Step Marker (released on stop) | `⌥⇧M` |
| **App Windows** | Open Library / Settings / Quit | `⌘L` / `⌘,` / `⌘Q` |

---

## Build, Sign & Test

Requires Xcode or Swift 6 toolchain on macOS 14+.

### Run Unit Tests

```sh
swift test
```

### Build Signed `.app` Bundle

```sh
./scripts/build-app.sh
```

* Builds optimized Release binary with bilingual `.lproj` resources into `dist/拾屏.app` (displayed as **Capture Air** on English macOS and **拾屏** on Chinese macOS).
* Automatically signs with your local `Apple Development` certificate (preserving macOS TCC Screen Recording & Keychain permissions across rebuilds), falling back to ad-hoc signing if none is found.
* Build a Universal (Apple Silicon + Intel) binary:

```sh
CAPTURE_AIR_UNIVERSAL=1 ./scripts/build-app.sh
```

### Build `.dmg` & `.zip` Installers

```sh
./scripts/build-dmg.sh
```

Outputs LZMA-compressed DMGs (`ULMO`) and ZIP archives for Apple Silicon (`arm64`) and Universal (`universal`) into `dist/`.

---

## License

MIT License — see [LICENSE](./LICENSE).
