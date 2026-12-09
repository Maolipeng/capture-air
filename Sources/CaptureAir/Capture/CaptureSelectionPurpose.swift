import AppKit
import CaptureAirCore

enum CaptureSelectionPurpose: Equatable {
    case capture, scrolling, recognizeText, silentOCR
    case recordArea(RecordingFormat), recordWindow(RecordingFormat)
    case mirrorArea, mirrorWindow

    init(mode: CaptureMode) {
        switch mode {
        case .scrolling: self = .scrolling
        case .silentOCR: self = .silentOCR
        case .recordRegion: self = .recordArea(.mp4)
        case .recordGIF: self = .recordArea(.gif)
        case .recordWindow: self = .recordWindow(.mp4)
        case .recordWindowGIF: self = .recordWindow(.gif)
        case .mirrorRegion: self = .mirrorArea
        case .mirrorWindow: self = .mirrorWindow
        default: self = .capture
        }
    }

    var allowsCrossDisplay: Bool {
        switch self {
        case .capture, .recognizeText, .silentOCR, .recordWindow: true
        case .scrolling, .recordArea, .mirrorArea, .mirrorWindow: false
        }
    }

    var areaHint: String {
        switch self {
        case .scrolling:
            L10n.t("框选可滚动的内容区域  ·  Esc 取消", "Drag to select scrollable area  ·  Esc to cancel")
        case .silentOCR:
            L10n.t("框选文字区域，松手直接静默识别并复制  ·  Esc 取消", "Drag over text to copy via Silent OCR  ·  Esc to cancel")
        case .recognizeText:
            L10n.t("框选要提取文字 / 二维码的区域，松手即识别  ·  Esc 取消", "Drag over text or QR code to recognize  ·  Esc to cancel")
        case .mirrorArea:
            L10n.t("框选要实时镜像的区域  ·  Esc 取消", "Drag to select area for Live Mirror  ·  Esc to cancel")
        case .recordArea(.gif):
            L10n.t("框选 GIF 录制区域  ·  Esc 取消", "Drag to select GIF recording area  ·  Esc to cancel")
        case .recordArea(.mp4):
            L10n.t("框选视频录制区域  ·  Esc 取消", "Drag to select video recording area  ·  Esc to cancel")
        default:
            L10n.t("拖动框选区域（支持跨屏拼接）· 空格切窗口 · 1–5 快切模式", "Drag to capture (cross-display supported) · Space: Window · 1–5: Modes")
        }
    }
}

enum CaptureAreaOperation {
    case scroll, recognizeText, silentOCR, mirror, record(RecordingFormat)

    var requiresFreshSelectionAfterSubmit: Bool { minimumSize != nil }

    func accepts(_ rect: CGRect) -> Bool {
        guard let size = minimumSize else { return true }
        return rect.width >= size.width && rect.height >= size.height
    }

    var minimumSizeHint: String? {
        switch self {
        case .scroll: L10n.t("请选择至少 48 × 64 点的滚动区域。", "Select a scrollable area of at least 48 × 64 pt.")
        case .mirror: L10n.t("请选择至少 48 × 48 点的镜像区域。", "Select a mirror area of at least 48 × 48 pt.")
        case .record: L10n.t("请选择至少 64 × 64 点的录制区域。", "Select a recording area of at least 64 × 64 pt.")
        case .recognizeText, .silentOCR: nil
        }
    }

    private var minimumSize: CGSize? {
        switch self {
        case .scroll: CGSize(width: 48, height: 64)
        case .mirror: CGSize(width: 48, height: 48)
        case .record: CGSize(width: 64, height: 64)
        case .recognizeText, .silentOCR: nil
        }
    }
}

extension CaptureSelectionPurpose {
    var areaOperation: CaptureAreaOperation? {
        switch self {
        case .scrolling: .scroll
        case .recognizeText: .recognizeText
        case .silentOCR: .silentOCR
        case .mirrorArea: .mirror
        case .recordArea(let format): .record(format)
        case .capture, .recordWindow, .mirrorWindow: nil
        }
    }
}
