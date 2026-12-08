import AppKit
import CaptureAirCore
import SwiftUI

@MainActor
final class RecordingSetupWindow {
    enum Scope {
        case region
        case window
    }

    private let preferences: AppPreferences
    private var window: NSWindow?

    init(preferences: AppPreferences) {
        self.preferences = preferences
    }

    func present(
        format: RecordingFormat, scope: Scope, summary: String,
        onStart: @escaping (RecordingOptions) -> Void
    ) {
        close()
        let setupView = RecordingSetupView(
            options: initialOptions(for: format, scope: scope),
            targetSummary: summary,
            onStart: { [weak self] options in
                guard let self else { return }
                self.savePreferences(options, scope: scope)
                self.close()
                onStart(options)
            },
            onCancel: { [weak self] in self?.close() }
        )
        let window = NSWindow(contentViewController: NSHostingController(rootView: setupView))
        window.title = switch (scope, format) {
        case (.region, .gif): L10n.t("录制 GIF 设置", "GIF Recording Setup")
        case (.region, .mp4): L10n.t("屏幕录制设置", "Screen Recording Setup")
        case (.window, .gif): L10n.t("录制指定窗口 (GIF)", "Record Window (GIF)")
        case (.window, .mp4): L10n.t("录制指定窗口 (MP4)", "Record Window (MP4)")
        }
        window.styleMask = [.titled, .closable]
        window.isReleasedWhenClosed = false
        AirTheme.styleWindow(window, unifiedToolbar: false, level: AirTheme.WindowPriority.popup)
        window.center()
        self.window = window
        AirTheme.presentWindow(window, level: AirTheme.WindowPriority.popup)
    }

    private func close() {
        window?.close()
        window = nil
    }

    private func initialOptions(for format: RecordingFormat, scope: Scope) -> RecordingOptions {
        RecordingOptions(
            format: format,
            quality: RecordingQuality(rawValue: preferences.recordQualityRaw) ?? .hd1080p,
            captureSystemAudio: format == .mp4 && preferences.recordSystemAudio,
            captureMicrophone: format == .mp4 && preferences.recordMicrophone,
            microphoneDeviceID: preferences.recordMicrophoneDeviceID,
            showClickRipple: scope == .region && preferences.recordShowClickRipple,
            showMouseTrail: scope == .region && preferences.recordShowMouseTrail,
            showKeystrokes: scope == .region && preferences.recordShowKeystrokes,
            showWebcam: scope == .region && preferences.recordShowWebcam,
            hideDesktopIcons: preferences.recordHideDesktopIcons,
            countdownSeconds: preferences.recordCountdownSeconds
        )
    }

    private func savePreferences(_ options: RecordingOptions, scope: Scope) {
        if options.format == .mp4 {
            preferences.recordQualityRaw = options.quality.rawValue
            preferences.recordSystemAudio = options.captureSystemAudio
            preferences.recordMicrophone = options.captureMicrophone
            preferences.recordMicrophoneDeviceID = options.microphoneDeviceID
        }
        if scope == .region {
            preferences.recordShowClickRipple = options.showClickRipple
            preferences.recordShowMouseTrail = options.showMouseTrail
            preferences.recordShowKeystrokes = options.showKeystrokes
            preferences.recordShowWebcam = options.showWebcam
        }
        preferences.recordHideDesktopIcons = options.hideDesktopIcons
        preferences.recordCountdownSeconds = options.countdownSeconds
    }
}
