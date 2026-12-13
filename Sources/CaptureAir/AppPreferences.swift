import AppKit
import CaptureAirCore
import Observation
import ServiceManagement

enum AppearanceMode: String, CaseIterable, Identifiable {
    case system, light, dark

    var id: String { rawValue }

    var title: String {
        switch self {
        case .system: L10n.t("跟随系统", "System")
        case .light: L10n.t("浅色", "Light")
        case .dark: L10n.t("深色", "Dark")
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

enum QuickOverlayDuration: Double, CaseIterable, Identifiable {
    case seconds5 = 5
    case seconds10 = 10
    case seconds15 = 15
    case seconds30 = 30
    case manual = 0

    var id: Double { rawValue }

    var title: String {
        switch self {
        case .seconds5: L10n.t("5 秒", "5s")
        case .seconds10: L10n.t("10 秒", "10s")
        case .seconds15: L10n.t("15 秒", "15s")
        case .seconds30: L10n.t("30 秒", "30s")
        case .manual: L10n.t("手动关闭", "Manual")
        }
    }
}

enum CaptureModeDockPosition: String, CaseIterable, Identifiable {
    case topCenter
    case topLeft
    case topRight
    case bottomCenter

    var id: String { rawValue }

    var title: String {
        switch self {
        case .topCenter: L10n.t("顶部居中", "Top Center")
        case .topLeft: L10n.t("顶部左侧", "Top Left")
        case .topRight: L10n.t("顶部右侧", "Top Right")
        case .bottomCenter: L10n.t("底部居中", "Bottom Center")
        }
    }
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

    var surfaceStyle: VisualSurfaceStyle {
        didSet {
            defaults.set(surfaceStyle.rawValue, forKey: "visualSurfaceStyle")
            AirGlassRuntime.shared.style = surfaceStyle
        }
    }

    var appLanguage: AppLanguage {
        didSet {
            L10n.setOverride(appLanguage)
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

    var savedCaptureRegions: [SavedCaptureRegion] = [] {
        didSet { defaults.set(try? JSONEncoder().encode(savedCaptureRegions), forKey: "savedCaptureRegions") }
    }

    var editorExportPresets: [EditorExportPreset] = [] {
        didSet { defaults.set(try? JSONEncoder().encode(editorExportPresets), forKey: "editorExportPresets") }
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

    var skipSensitiveClipboard: Bool {
        didSet { defaults.set(skipSensitiveClipboard, forKey: "skipSensitiveClipboard") }
    }

    var quickOverlayEnabled: Bool {
        didSet { defaults.set(quickOverlayEnabled, forKey: "quickOverlayEnabled") }
    }

    var quickOverlayDuration: QuickOverlayDuration {
        didSet { defaults.set(quickOverlayDuration.rawValue, forKey: "quickOverlayDurationSeconds") }
    }

    var closeEditorAfterCopyOrSave: Bool {
        didSet { defaults.set(closeEditorAfterCopyOrSave, forKey: "closeEditorAfterCopyOrSave") }
    }

    // Screenshot behaviour
    var saveFormat: ExportFormat {
        didSet { defaults.set(saveFormat.rawValue, forKey: "screenshotSaveFormat") }
    }
    var captureIncludeCursor: Bool {
        didSet { defaults.set(captureIncludeCursor, forKey: "captureIncludeCursor") }
    }
    var captureShutterSound: Bool {
        didSet { defaults.set(captureShutterSound, forKey: "captureShutterSound") }
    }
    var captureCrosshairGuides: Bool {
        didSet { defaults.set(captureCrosshairGuides, forKey: "captureCrosshairGuides") }
    }
    var windowCaptureShadow: Bool {
        didSet { defaults.set(windowCaptureShadow, forKey: "windowCaptureShadow") }
    }
    var windowClickToOutput: Bool {
        didSet { defaults.set(windowClickToOutput, forKey: "windowClickToOutput") }
    }
    var captureDelaySeconds: Int {
        didSet { defaults.set(captureDelaySeconds, forKey: "captureDelaySeconds") }
    }

    var colorFormat: ColorCopyFormat {
        didSet { defaults.set(colorFormat.rawValue, forKey: "colorCopyFormat") }
    }

    // Capture Mode Dock Settings
    var showCaptureModeDock: Bool {
        didSet { defaults.set(showCaptureModeDock, forKey: "showCaptureModeDock") }
    }

    var captureModeDockPosition: CaptureModeDockPosition {
        didSet {
            defaults.set(captureModeDockPosition.rawValue, forKey: "captureModeDockPosition")
            if oldValue != captureModeDockPosition {
                resetCaptureModeDockCustomPosition()
            }
        }
    }

    var captureModeDockRememberDrag: Bool {
        didSet {
            defaults.set(captureModeDockRememberDrag, forKey: "captureModeDockRememberDrag")
            if !captureModeDockRememberDrag {
                resetCaptureModeDockCustomPosition()
            }
        }
    }

    var dockOrder: [QuickCaptureTab] {
        didSet { defaults.set(dockOrder.map(\.rawValue), forKey: "captureModeDockOrder") }
    }

    var captureModeDockHiddenTabs: Set<String> {
        didSet { defaults.set(Array(captureModeDockHiddenTabs), forKey: "captureModeDockHiddenTabs") }
    }

    var hasCustomModeDockOrigin: Bool {
        captureModeDockCustomOriginRatio != nil
    }

    var captureModeDockCustomOriginRatio: CGPoint? {
        didSet {
            if let pt = captureModeDockCustomOriginRatio {
                defaults.set(Double(pt.x), forKey: "captureModeDockCustomX")
                defaults.set(Double(pt.y), forKey: "captureModeDockCustomY")
            } else {
                defaults.removeObject(forKey: "captureModeDockCustomX")
                defaults.removeObject(forKey: "captureModeDockCustomY")
            }
        }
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
    var recordShowKeystrokes: Bool {
        didSet { defaults.set(recordShowKeystrokes, forKey: "recordShowKeystrokes") }
    }
    var recordShowWebcam: Bool {
        didSet { defaults.set(recordShowWebcam, forKey: "recordShowWebcam") }
    }
    var recordHideDesktopIcons: Bool {
        didSet { defaults.set(recordHideDesktopIcons, forKey: "recordHideDesktopIcons") }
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

    var toolColors: [String: String] {
        didSet { defaults.set(toolColors, forKey: "annotationToolColorsV1") }
    }

    var activeProjectKitIDString: String {
        didSet { defaults.set(activeProjectKitIDString, forKey: "activeProjectKitID") }
    }
    var hasCompletedOnboarding: Bool {
        didSet { defaults.set(hasCompletedOnboarding, forKey: "hasCompletedOnboardingV1") }
    }

    var activeProjectKitID: UUID? {
        get { UUID(uuidString: activeProjectKitIDString) }
        set { activeProjectKitIDString = newValue?.uuidString ?? "" }
    }

    @ObservationIgnored private var lastSelections: [String: CGRect] = [:]

    init() {
        if let data = defaults.data(forKey: "savedCaptureRegions"),
           let regions = try? JSONDecoder().decode([SavedCaptureRegion].self, from: data) {
            savedCaptureRegions = regions
        }
        if let data = defaults.data(forKey: "editorExportPresets"),
           let presets = try? JSONDecoder().decode([EditorExportPreset].self, from: data) {
            editorExportPresets = presets
        }
        if let savedSelections = defaults.data(forKey: "lastSelectionsByDisplay"),
           let decoded = try? JSONDecoder().decode([String: CGRect].self, from: savedSelections) {
            lastSelections = decoded
        }
        appearance = AppearanceMode(rawValue: defaults.string(forKey: "appearanceMode") ?? "") ?? .system
        let savedSurface = VisualSurfaceStyle(rawValue: defaults.string(forKey: "visualSurfaceStyle") ?? "") ?? .auto
        // Leave the saved choice intact for the next launch on a supported OS.
        let resolvedSurface = savedSurface == .liquidGlass && !AirGlassRuntime.isSystemSupported ? .auto : savedSurface
        surfaceStyle = resolvedSurface
        AirGlassRuntime.shared.style = resolvedSurface
        appLanguage = L10n.currentOverride
        copyScale = ExportScale(rawValue: defaults.string(forKey: "copyScale") ?? "") ?? .original2x
        saveScale = ExportScale(rawValue: defaults.string(forKey: "saveScale") ?? "") ?? .original2x
        let defaultDir = FileManager.default.urls(for: .picturesDirectory, in: .userDomainMask).first?
            .appending(path: L10n.appName, directoryHint: .isDirectory).path
            ?? (NSHomeDirectory() + "/Pictures/" + L10n.appName)
        quickSaveDirectoryPath = defaults.string(forKey: "quickSaveDirectoryPath") ?? defaultDir
        filenameTemplate = defaults.string(forKey: "filenameTemplate") ?? "\(L10n.appName) {date} {time} {app}"
        copyAlsoSaves = defaults.bool(forKey: "copyAlsoSaves")
        historyEnabled = defaults.object(forKey: "historyEnabled") as? Bool ?? true
        clipboardHistoryEnabled = defaults.bool(forKey: "clipboardHistoryEnabled")
        skipSensitiveClipboard = defaults.object(forKey: "skipSensitiveClipboard") as? Bool ?? true
        quickOverlayEnabled = defaults.object(forKey: "quickOverlayEnabled") as? Bool ?? true
        if let rawDuration = defaults.object(forKey: "quickOverlayDurationSeconds") as? Double,
           let parsedDuration = QuickOverlayDuration(rawValue: rawDuration) {
            quickOverlayDuration = parsedDuration
        } else {
            quickOverlayDuration = .seconds10
        }
        closeEditorAfterCopyOrSave = defaults.object(forKey: "closeEditorAfterCopyOrSave") as? Bool ?? true
        saveFormat = ExportFormat(rawValue: defaults.string(forKey: "screenshotSaveFormat") ?? "") ?? .png
        captureIncludeCursor = defaults.bool(forKey: "captureIncludeCursor")
        captureShutterSound = defaults.bool(forKey: "captureShutterSound")
        captureCrosshairGuides = defaults.bool(forKey: "captureCrosshairGuides")
        windowCaptureShadow = defaults.object(forKey: "windowCaptureShadow") as? Bool ?? true
        windowClickToOutput = defaults.bool(forKey: "windowClickToOutput")
        captureDelaySeconds = defaults.object(forKey: "captureDelaySeconds") as? Int ?? 3
        colorFormat = ColorCopyFormat(rawValue: defaults.string(forKey: "colorCopyFormat") ?? "") ?? .hex
        showCaptureModeDock = defaults.object(forKey: "showCaptureModeDock") as? Bool ?? true
        captureModeDockPosition = CaptureModeDockPosition(rawValue: defaults.string(forKey: "captureModeDockPosition") ?? "") ?? .topCenter
        captureModeDockRememberDrag = defaults.object(forKey: "captureModeDockRememberDrag") as? Bool ?? true
        var order = [QuickCaptureTab]()
        for key in defaults.stringArray(forKey: "captureModeDockOrder") ?? [] {
            if let tab = QuickCaptureTab(rawValue: key), !order.contains(tab) { order.append(tab) }
        }
        dockOrder = order + QuickCaptureTab.allCases.filter { !order.contains($0) }
        captureModeDockHiddenTabs = Set(defaults.stringArray(forKey: "captureModeDockHiddenTabs") ?? [])
        if let cx = defaults.object(forKey: "captureModeDockCustomX") as? Double,
           let cy = defaults.object(forKey: "captureModeDockCustomY") as? Double {
            captureModeDockCustomOriginRatio = CGPoint(x: cx, y: cy)
        } else {
            captureModeDockCustomOriginRatio = nil
        }
        recordQualityRaw = defaults.string(forKey: "recordQualityRaw") ?? "hd1080p"
        recordSystemAudio = defaults.bool(forKey: "recordSystemAudio")
        recordMicrophone = defaults.bool(forKey: "recordMicrophone")
        recordMicrophoneDeviceID = defaults.string(forKey: "recordMicrophoneDeviceID") ?? ""
        recordShowClickRipple = defaults.bool(forKey: "recordShowClickRipple")
        recordShowMouseTrail = defaults.bool(forKey: "recordShowMouseTrail")
        recordShowKeystrokes = defaults.bool(forKey: "recordShowKeystrokes")
        recordShowWebcam = defaults.bool(forKey: "recordShowWebcam")
        recordHideDesktopIcons = defaults.bool(forKey: "recordHideDesktopIcons")
        recordCountdownSeconds = defaults.object(forKey: "recordCountdownSeconds") as? Int ?? 3
        toolColors = defaults.dictionary(forKey: "annotationToolColorsV1") as? [String: String] ?? [:]
        activeProjectKitIDString = defaults.string(forKey: "activeProjectKitID") ?? ""
        hasCompletedOnboarding = defaults.bool(forKey: "hasCompletedOnboardingV1")
        launchAtLogin = SMAppService.mainApp.status == .enabled
    }

    var quickSaveDirectoryURL: URL {
        URL(fileURLWithPath: quickSaveDirectoryPath, isDirectory: true)
    }

    func applyAppearance() {
        NSApp?.appearance = appearance.nsAppearance
    }

    func recordSelection(_ rect: CGRect, for displayKey: String) {
        guard !rect.isEmpty, !rect.isInfinite else { return }
        lastSelections[displayKey] = rect
        if let data = try? JSONEncoder().encode(lastSelections) {
            defaults.set(data, forKey: "lastSelectionsByDisplay")
        }
    }

    func lastSelection(for displayKey: String) -> CGRect? {
        lastSelections[displayKey]
    }

    var visibleCaptureModeTabs: [QuickCaptureTab] {
        let filtered = dockOrder.filter { !captureModeDockHiddenTabs.contains($0.rawValue) }
        return filtered.isEmpty ? [.region] : filtered
    }

    func isDockTabVisible(_ tab: QuickCaptureTab) -> Bool {
        !captureModeDockHiddenTabs.contains(tab.rawValue)
    }

    func setDockTab(_ tab: QuickCaptureTab, visible: Bool) {
        if visible {
            captureModeDockHiddenTabs.remove(tab.rawValue)
        } else {
            // Keep at least one primary tab visible on the dock.
            let remaining = QuickCaptureTab.allCases.filter { $0 != tab && !captureModeDockHiddenTabs.contains($0.rawValue) }
            guard !remaining.isEmpty else { return }
            captureModeDockHiddenTabs.insert(tab.rawValue)
        }
    }

    func resetCaptureModeDockCustomPosition() {
        captureModeDockCustomOriginRatio = nil
    }

    func preferredColor(for tool: AnnotationTool) -> AnnotationColor {
        if let raw = toolColors[tool.rawValue], let saved = AnnotationColor(rawValue: raw) {
            return saved
        }
        return tool.defaultColor
    }

    func setPreferredColor(_ color: AnnotationColor, for tool: AnnotationTool) {
        guard tool.supportsColor else { return }
        toolColors[tool.rawValue] = color.rawValue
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
            loginItemError = L10n.t("未能更新登录自启：\(error.localizedDescription)", "Couldn't update Launch at Login: \(error.localizedDescription)")
            // Sync back actual status without recursing.
            let actual = SMAppService.mainApp.status == .enabled
            if actual != launchAtLogin {
                launchAtLogin = actual
            }
        }
    }
}
