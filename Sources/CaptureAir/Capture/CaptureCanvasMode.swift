import CoreGraphics

enum CaptureCanvasStage {
    case selecting
    case choosingWindow
    case loadingWindow
    case editing
    case colorPicking
    case measuring
}

struct CaptureCanvasMode {
    var stage: CaptureCanvasStage
    var purpose: CaptureSelectionPurpose

    init(_ mode: CaptureMode) {
        purpose = CaptureSelectionPurpose(mode: mode)
        switch mode {
        case .region, .scrolling, .silentOCR, .recordRegion, .recordGIF, .mirrorRegion:
            stage = .selecting
        case .window, .mirrorWindow, .recordWindow, .recordWindowGIF:
            stage = .choosingWindow
        case .fullScreen, .recordFullScreen:
            stage = .editing
        case .colorPicker:
            stage = .colorPicking
        case .measure:
            stage = .measuring
        }
    }

    mutating func initialSelection(for rect: CGRect?, in bounds: CGRect) -> CGRect? {
        if stage == .editing { return bounds }
        guard stage == .selecting, purpose == .capture,
              let rect = rect?.intersection(bounds), rect.width >= 6, rect.height >= 6 else { return nil }
        stage = .editing
        return rect
    }

    var windowToggle: QuickCaptureSwitchAction? {
        guard purpose == .capture else { return nil }
        switch stage {
        case .selecting: return .window
        case .choosingWindow: return .tab(.region)
        default: return nil
        }
    }
}

enum CaptureCanvasModeChange {
    enum DockHighlight {
        case tab(QuickCaptureTab)
        case mode(CaptureMode)
    }

    enum Command {
        case recordFullScreen, delayRegion3s, whiteboard, openLibrary, openSettings
    }

    case aspect(CaptureSelectionAspect)
    case snapping(Bool)
    case area(CaptureSelectionPurpose, DockHighlight)
    case workspace(CaptureMode)
    case command(Command)
    case cancel

    init(_ action: QuickCaptureSwitchAction) {
        switch action {
        case .selectionAspect(let aspect): self = .aspect(aspect)
        case .selectionSnapping(let enabled): self = .snapping(enabled)
        case .tab(.region): self = .area(.capture, .tab(.region))
        case .tab(.scrolling): self = .area(.scrolling, .tab(.scrolling))
        case .tab(.recordMP4): self = .area(.recordArea(.mp4), .tab(.recordMP4))
        case .tab(.recordGIF): self = .area(.recordArea(.gif), .tab(.recordGIF))
        case .tab(.ocr): self = .area(.recognizeText, .tab(.ocr))
        case .mirrorRegion: self = .area(.mirrorArea, .mode(.mirrorRegion))
        case .window: self = .workspace(.window)
        case .fullScreen: self = .workspace(.fullScreen)
        case .recordWindow: self = .workspace(.recordWindow)
        case .recordWindowGIF: self = .workspace(.recordWindowGIF)
        case .mirrorWindow: self = .workspace(.mirrorWindow)
        case .colorPicker: self = .workspace(.colorPicker)
        case .measure: self = .workspace(.measure)
        case .recordFullScreen: self = .command(.recordFullScreen)
        case .delayRegion3s: self = .command(.delayRegion3s)
        case .whiteboard: self = .command(.whiteboard)
        case .openLibrary: self = .command(.openLibrary)
        case .openSettings: self = .command(.openSettings)
        case .cancel: self = .cancel
        }
    }

    var appliesToOtherDisplays: Bool {
        switch self {
        case .aspect, .snapping, .area, .workspace: true
        case .command, .cancel: false
        }
    }
}
