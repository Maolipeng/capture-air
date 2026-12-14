enum CaptureMode {
    case region
    case scrolling
    case window
    case fullScreen
    case colorPicker
    case measure
    case silentOCR
    case recordRegion
    case recordFullScreen
    case recordGIF
    case recordWindow
    case recordWindowGIF
    case mirrorRegion
    case mirrorWindow

    var usesLiveArea: Bool {
        switch self {
        case .scrolling, .recordRegion, .recordFullScreen, .recordGIF, .recordWindow, .recordWindowGIF, .mirrorRegion, .mirrorWindow:
            true
        default:
            false
        }
    }
}
