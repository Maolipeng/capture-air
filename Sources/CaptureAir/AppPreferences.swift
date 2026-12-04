import AppKit
import CaptureAirCore
import Observation
import ServiceManagement

enum AppearanceMode: String, CaseIterable, Identifiable {
    case system, light, dark

    var id: String { rawValue }

    var title: String {
        switch self {
        case .system: "跟随系统"
        case .light: "浅色"
        case .dark: "深色"
        }
    }

    var nsAppearance: NSAppearance? {
        switch self {
        case .system: nil
        case .light: NSAppearance(named: .aqua)
        case .dark: NSAppearance(named: .darkAqua)
        }
    }
}

enum ColorCopyFormat: String, CaseIterable, Identifiable {
    case hex, rgb

    var id: String { rawValue }
    var title: String { self == .hex ? "HEX (#RRGGBB)" : "RGB" }
}

@MainActor
@Observable
final class AppPreferences {
    private let defaults = UserDefaults.standard

    var appearance: AppearanceMode {
        didSet {
            defaults.set(appearance.rawValue, forKey: "appearanceMode")
            applyAppearance()
        }
    }

    var copyScale: ExportScale {
        didSet { defaults.set(copyScale.rawValue, forKey: "copyScale") }
    }

    var saveScale: ExportScale {
        didSet { defaults.set(saveScale.rawValue, forKey: "saveScale") }
    }

    var quickSaveDirectoryPath: String {
        didSet { defaults.set(quickSaveDirectoryPath, forKey: "quickSaveDirectoryPath") }
    }

    var filenameTemplate: String {
        didSet { defaults.set(filenameTemplate, forKey: "filenameTemplate") }
    }

    var copyAlsoSaves: Bool {
        didSet { defaults.set(copyAlsoSaves, forKey: "copyAlsoSaves") }
    }

    var historyEnabled: Bool {
        didSet { defaults.set(historyEnabled, forKey: "historyEnabled") }
    }

    var clipboardHistoryEnabled: Bool {
        didSet { defaults.set(clipboardHistoryEnabled, forKey: "clipboardHistoryEnabled") }
    }

    var quickOverlayEnabled: Bool {
        didSet { defaults.set(quickOverlayEnabled, forKey: "quickOverlayEnabled") }
    }

    var colorFormat: ColorCopyFormat {
        didSet { defaults.set(colorFormat.rawValue, forKey: "colorCopyFormat") }
    }

    // Screen Recording Defaults (persisted across sessions)
    var recordQualityRaw: String {
        didSet { defaults.set(recordQualityRaw, forKey: "recordQualityRaw") }
    }

    var recordSystemAudio: Bool {
        didSet { defaults.set(recordSystemAudio, forKey: "recordSystemAudio") }
    }

    var recordMicrophone: Bool {
        didSet { defaults.set(recordMicrophone, forKey: "recordMicrophone") }
    }

    var recordMicrophoneDeviceID: String {
        didSet { defaults.set(recordMicrophoneDeviceID, forKey: "recordMicrophoneDeviceID") }
    }

    var recordShowClickRipple: Bool {
        didSet { defaults.set(recordShowClickRipple, forKey: "recordShowClickRipple") }
    }

    var recordShowMouseTrail: Bool {
        didSet { defaults.set(recordShowMouseTrail, forKey: "recordShowMouseTrail") }
    }

    var recordCountdownSeconds: Int {
        didSet { defaults.set(recordCountdownSeconds, forKey: "recordCountdownSeconds") }
    }

    var launchAtLogin: Bool {
        didSet {
            guard launchAtLogin != oldValue else { return }
            updateLoginItem(enabled: launchAtLogin)
        }
    }

    var loginItemError: String?

    @ObservationIgnored private var lastSelections: [String: CGRect] = [:]

    init() {
        appearance = AppearanceMode(rawValue: defaults.string(forKey: "appearanceMode") ?? "") ?? .system
        copyScale = ExportScale(rawValue: defaults.string(forKey: "copyScale") ?? "") ?? .original2x
        saveScale = ExportScale(rawValue: defaults.string(forKey: "saveScale") ?? "") ?? .original2x
        let defaultDir = FileManager.default.urls(for: .picturesDirectory, in: .userDomainMask).first?
            .appending(path: "拾屏", directoryHint: .isDirectory).path
            ?? (NSHomeDirectory() + "/Pictures/拾屏")
        quickSaveDirectoryPath = defaults.string(forKey: "quickSaveDirectoryPath") ?? defaultDir
        filenameTemplate = defaults.string(forKey: "filenameTemplate") ?? "拾屏 {date} {time} {app}"
        copyAlsoSaves = defaults.bool(forKey: "copyAlsoSaves")
        historyEnabled = defaults.object(forKey: "historyEnabled") as? Bool ?? true
        clipboardHistoryEnabled = defaults.bool(forKey: "clipboardHistoryEnabled")
        quickOverlayEnabled = defaults.object(forKey: "quickOverlayEnabled") as? Bool ?? true
        colorFormat = ColorCopyFormat(rawValue: defaults.string(forKey: "colorCopyFormat") ?? "") ?? .hex
        recordQualityRaw = defaults.string(forKey: "recordQualityRaw") ?? "hd1080p"
        recordSystemAudio = defaults.bool(forKey: "recordSystemAudio")
        recordMicrophone = defaults.bool(forKey: "recordMicrophone")
        recordMicrophoneDeviceID = defaults.string(forKey: "recordMicrophoneDeviceID") ?? ""
        recordShowClickRipple = defaults.bool(forKey: "recordShowClickRipple")
        recordShowMouseTrail = defaults.bool(forKey: "recordShowMouseTrail")
        recordCountdownSeconds = defaults.object(forKey: "recordCountdownSeconds") as? Int ?? 3
        launchAtLogin = SMAppService.mainApp.status == .enabled
    }

    var quickSaveDirectoryURL: URL {
        URL(fileURLWithPath: quickSaveDirectoryPath, isDirectory: true)
    }

    func applyAppearance() {
        NSApp?.appearance = appearance.nsAppearance
    }

    func recordSelection(_ rect: CGRect, for displayKey: String) {
        lastSelections[displayKey] = rect
    }

    func lastSelection(for displayKey: String) -> CGRect? {
        lastSelections[displayKey]
    }

    func hasLastSelection(for displayKey: String) -> Bool {
        lastSelections[displayKey] != nil
    }

    private func updateLoginItem(enabled: Bool) {
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
            loginItemError = nil
        } catch {
            loginItemError = "未能更新登录自启：\(error.localizedDescription)"
            // Sync back actual status without recursing.
            let actual = SMAppService.mainApp.status == .enabled
            if actual != launchAtLogin {
                launchAtLogin = actual
            }
        }
    }
}
