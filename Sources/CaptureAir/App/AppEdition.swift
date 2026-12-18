import CaptureAirCore

/// Compile-time edition switch (`CaptureAir` full workspace vs `CaptureAir Lite` focused capture suite).
/// Lite keeps the exact full-power implementations of Screenshot, Scrolling Capture, Screen Recording/GIF,
/// and OCR/Translate while stripping secondary workspaces (Library, Clipboard, Evidence, Pins, Whiteboard,
/// Live Mirror, AI, Super Actions, Project Kits) and their background monitors.
enum AppEdition {
    #if CAPTURE_AIR_LITE
    static let isLite = true
    #else
    static let isLite = false
    #endif

    static var appName: String {
        isLite ? L10n.t("拾屏 Lite", "Capture Air Lite") : L10n.appName
    }
}
