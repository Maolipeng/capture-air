# Capture Air (拾屏)

<p align="left">
  <strong>English</strong> | <a href="./README.zh-CN.md">简体中文</a>
</p>

A **native, zero-dependency, local-first** macOS menu-bar visual productivity suite built with Swift 6, SwiftUI, AppKit, ScreenCaptureKit, Vision, AVFoundation, and SQLite3.  
Capture across displays, annotate with 16 non-destructive tools, stitch scrolling screenshots, run on-device OCR and translation, record demos with webcam PiP and click auto-zoom, and organize your work in Project Material Kits.

## Download & Install

**macOS 14 Sonoma or later.** Choose Apple Silicon for M-series Macs or Universal for Intel Macs. Both architectures are available on the [official download page](https://maolipeng.github.io/capture-air/#download).

| v0.4.5 | LZMA DMG | ZIP |
| --- | --- | --- |
| Apple Silicon (M-series) | [1.76 MiB](https://github.com/Maolipeng/capture-air/releases/download/v0.4.5/CaptureAir-v0.4.5-arm64.dmg) | [2.17 MiB](https://github.com/Maolipeng/capture-air/releases/download/v0.4.5/CaptureAir-v0.4.5-arm64.zip) |
| Universal (Apple Silicon + Intel) | [3.46 MiB](https://github.com/Maolipeng/capture-air/releases/download/v0.4.5/CaptureAir-v0.4.5-universal.dmg) | [4.44 MiB](https://github.com/Maolipeng/capture-air/releases/download/v0.4.5/CaptureAir-v0.4.5-universal.zip) |

Open the DMG or extract the ZIP, then drag Capture Air into Applications. [Release notes](https://github.com/Maolipeng/capture-air/releases/tag/v0.4.5) · [SHA-256 checksums](https://github.com/Maolipeng/capture-air/releases/download/v0.4.5/SHA256SUMS.txt) · [All releases](https://github.com/Maolipeng/capture-air/releases)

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
| **Auto-Scroll Long Screenshots** | One-click **adaptive Auto-Scroll Capture** (closed-loop step control adapts to Safari, Electron, Xcode, and chat apps; auto-stops at bottom; instant manual takeover) + **bidirectional manual scroll stitching (up & down)** with fast-scroll bridging; automatic sticky header/footer stripping, **live scrollable long-image preview panel** (smartly placed outside the capture region) with toggleable Seam Inspect, and up to 16,000 px height. |
| **Light-Demo Screen Recorder & GIF** | Area, Full-Screen, and **Single-Window isolated recording (MP4 & GIF — notifications stay out of frame)**; **Circular/Rounded Webcam PiP bubble** (zero export overhead); **privacy-safe Keystroke Overlay** (shortcuts & action keys only, never plain typing/passwords); crash-safe **Auto-Hide Desktop Icons**; System Audio + Microphone (macOS 15+) auto-mixed into a single universal stereo AAC track; partial MP4 segment recovery & retry fallback; 60fps cursor trail & click ripples; **MP4 Studio with live GPU preview for Click Auto-Zoom (per-click toggle/focus/scale editing), Gradient Beautify, Mid-Clip Cuts, lossless trim, `⌘C` copy, and `⌥⇧M` Markdown Step Guides**. |
| **On-Device OCR, Smart Redaction & Offline Translate** | Single-pass Apple Vision OCR + QR/Barcode detection; **`⌥⇧O` Silent OCR straight to clipboard**, **Code Indentation**, **Markdown & TSV tables**; substring-level **Smart Redaction** for emails, phones, API keys, and JWTs; macOS 15+ **on-device `TranslationSession`** with auto-detection and multi-line layout preservation. |
| **Precision Dev & QA Utilities** | 11×11 Loupe Color Picker (HEX/RGB + arrow nudge), **Shottr-style Auto-Spacing Crosshair Pixel Measurement** (hover to measure 4-way distance to nearest UI edges + drag diagonal ruler + `⌘C` copy), **Visual Diff (import PNG/JPG/PSD baselines, 4 compare modes, 1x/2x scale alignment)**, and **Bug Feedback Bundles**. |
| **Whiteboard, Live Mirror, AI & Automation** | **`⌥⇧D` Full-Screen Transparent Whiteboard** (pen/arrow/highlighter/fading laser + click-through toggle), **Live Area/Window PiP Mirror**, Keychain-backed **AI Assistant** with mandatory pre-send privacy preview, idempotent **Super Actions** workflow builder, **macOS Shortcuts (App Intents)**, and full **English / Simplified Chinese** localization. |

---

## Requirements & Privacy

* **Minimum OS**: macOS 14.0 Sonoma (Apple Silicon & Intel supported).
* **Progressive Enhancements**:
  * **macOS 14+**: Full capture, annotations, Studio Editor, scrolling capture, Vision OCR, QR, smart redaction, SQLite library, MP4/GIF recording, system audio, webcam PiP, auto-zoom studio, whiteboard, live mirror, AI panel, and Super Actions.
  * **macOS 15+**: On-device offline translation (`TranslationSession`) and native ScreenCaptureKit microphone track.
  * **macOS 15.4+**: System clipboard access behavior detection (`NSPasteboard.accessBehavior`).
* **On-Demand Permissions (100% Local-First)**:
  * **Screen Recording**: Requested on first capture/recording/mirror; quick link in menu bar.
  * **Microphone & Camera**: Requested only when you explicitly turn on narration or webcam PiP; hardware capture stops immediately when recording ends.
  * **Accessibility (Optional)**: Only needed for double-click auto-paste in the Floating Clipboard or Auto-Scroll; gracefully falls back to copy/manual scroll without it.
  * **Network**: Zero background network requests. External HTTPS calls only occur when you explicitly inspect and confirm sending in the AI panel.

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
