import AVFoundation
import CaptureAirCore
import CoreGraphics
import Foundation

enum RecordingFormat: String, CaseIterable, Identifiable {
    case mp4
    case gif

    var id: String { rawValue }
    var title: String { self == .mp4 ? L10n.t("MP4 视频", "MP4 Video") : L10n.t("GIF 动图", "GIF Animation") }
}

enum RecordingQuality: String, CaseIterable, Identifiable {
    case hd1080p
    case original

    var id: String { rawValue }
    var title: String { self == .hd1080p ? "1080p · 30fps" : L10n.t("原始分辨率 · 30fps", "Original · 30fps") }
}

struct AudioInputDevice: Identifiable, Hashable {
    let id: String
    let name: String

    static func availableMicrophones() -> [AudioInputDevice] {
        let session = AVCaptureDevice.DiscoverySession(
            deviceTypes: [.microphone, .external],
            mediaType: .audio,
            position: .unspecified
        )
        return session.devices.map { AudioInputDevice(id: $0.uniqueID, name: $0.localizedName) }
    }
}

struct RecordingOptions {
    var format: RecordingFormat
    var quality: RecordingQuality = .hd1080p
    var captureSystemAudio: Bool = false
    var captureMicrophone: Bool = false
    var microphoneDeviceID: String = ""
    var showClickRipple: Bool = false
    var showMouseTrail: Bool = false
    var showKeystrokes: Bool = false
    var showWebcam: Bool = false
    var hideDesktopIcons: Bool = false
    var countdownSeconds: Int = 3
}

struct RecordedMedia {
    enum Payload {
        case mp4(url: URL, duration: Double, width: Int, height: Int, markers: [StepMarker], clickEvents: [RecordedClickEvent])
        case gif(frames: [GIFFrameArchive.Frame], width: Int, height: Int)
    }

    let payload: Payload
    let sourceAppName: String?
    let thumbnail: CGImage?
    let isPartialRecovery: Bool
    let capturedAt: Date?
    let captureEndedAt: Date?

    init(
        payload: Payload, sourceAppName: String?, thumbnail: CGImage?, isPartialRecovery: Bool = false,
        capturedAt: Date? = nil, captureEndedAt: Date? = nil
    ) {
        self.payload = payload
        self.sourceAppName = sourceAppName
        self.thumbnail = thumbnail
        self.isPartialRecovery = isPartialRecovery
        self.capturedAt = capturedAt
        self.captureEndedAt = captureEndedAt
    }
}
