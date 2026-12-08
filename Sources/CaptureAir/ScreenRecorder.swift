import AppKit
import AVFoundation
import CaptureAirCore
import Carbon
import CoreImage
import CoreMedia
import Observation
import ScreenCaptureKit
import SwiftUI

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
}

@MainActor
@Observable
final class RecordingHUDState {
    var phase: String = L10n.t("准备中…", "Preparing…")
    var elapsedSeconds: Double = 0
    var isPaused = false
    var isFinalizing = false
    var markerCount = 0
    var statusNote: String?
    var format: RecordingFormat = .mp4
    var isSystemAudioEnabled = false
    var isMicrophoneEnabled = false
    var isMouseTrailEnabled = false
    var isKeystrokesEnabled = false
    var isWebcamEnabled = false
    var isAudioToggling = false
    var isCollapsed = false
}

// MARK: - Serial Segment Writer (MP4 + GIF)

private final class RecordingStreamSink: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    let queue = DispatchQueue(label: "com.captureair.record.writer", qos: .userInitiated)

    private let format: RecordingFormat
    private let width: Int
    private let height: Int
    private var writeSystemAudioTrack: Bool
    private var writeMicrophoneTrack: Bool
    private var systemAudioMuted: Bool
    private var microphoneMuted: Bool
    private let sessionDir: URL
    private var ciContext: CIContext { ImageDocument.sharedCIContext }

    private var writer: AVAssetWriter?
    private var videoInput: AVAssetWriterInput?
    private var sysAudioInput: AVAssetWriterInput?
    private var micAudioInput: AVAssetWriterInput?
    private var sessionStarted = false
    private var segmentStartPTS: CMTime?
    private var lastVideoPTS: CMTime?
    private var lastSysAudioPTS: CMTime?
    private var lastMicAudioPTS: CMTime?
    private var segmentURLs: [URL] = []
    private var currentSegmentURL: URL?

    private let gifArchive: GIFFrameArchive?
    private var gifFrames: [GIFFrameArchive.Frame] = []
    private var gifBaseElapsed: Double = 0
    private var gifSegmentStartTime: CFAbsoluteTime?
    private let gifMaxSeconds: Double = 20.0

    private var accepting = false
    private var latestPixelBuffer: CVPixelBuffer?
    private var onAutoStop: (@Sendable () -> Void)?
    private var onError: (@Sendable (String) -> Void)?

    init(
        format: RecordingFormat,
        width: Int,
        height: Int,
        writeSystemAudioTrack: Bool,
        systemAudioMuted: Bool,
        writeMicrophoneTrack: Bool,
        microphoneMuted: Bool,
        onAutoStop: @escaping @Sendable () -> Void,
        onError: @escaping @Sendable (String) -> Void
    ) throws {
        self.format = format
        self.gifArchive = format == .gif ? try GIFFrameArchive() : nil
        self.width = width
        self.height = height
        self.writeSystemAudioTrack = writeSystemAudioTrack
        self.systemAudioMuted = systemAudioMuted
        self.writeMicrophoneTrack = writeMicrophoneTrack
        self.microphoneMuted = microphoneMuted
        self.onAutoStop = onAutoStop
        self.onError = onError
        self.sessionDir = FileManager.default.temporaryDirectory
            .appending(path: "capture-air-rec-\(UUID())", directoryHint: .isDirectory)
        super.init()
        try FileManager.default.createDirectory(at: sessionDir, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    }

    func setSystemAudioMuted(_ muted: Bool) {
        queue.async { [self] in systemAudioMuted = muted }
    }

    func setMicrophoneMuted(_ muted: Bool) {
        queue.async { [self] in microphoneMuted = muted }
    }

    func enableMicrophoneTrack() {
        queue.async { [self] in
            writeMicrophoneTrack = true
            microphoneMuted = false
        }
    }

    func beginSegment(baseElapsed: Double) async throws {
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            queue.async { [self] in
                do {
                    if format == .mp4 {
                        try setupWriterLocked()
                    } else {
                        gifBaseElapsed = baseElapsed
                        gifSegmentStartTime = CFAbsoluteTimeGetCurrent()
                    }
                    accepting = true
                    cont.resume()
                } catch {
                    cont.resume(throwing: error)
                }
            }
        }
    }

    func setAutoStop(_ handler: @escaping @Sendable () -> Void) {
        queue.async { [self] in onAutoStop = handler }
    }

    func finishCurrentSegment() async {
        final class WriterBox: @unchecked Sendable {
            let writer: AVAssetWriter
            init(_ writer: AVAssetWriter) { self.writer = writer }
        }
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            queue.async { [self] in
                accepting = false
                guard format == .mp4, let activeWriter = writer else {
                    cont.resume()
                    return
                }
                let finishedURL = currentSegmentURL
                let hadFrames = sessionStarted
                writer = nil
                videoInput = nil
                sysAudioInput = nil
                micAudioInput = nil
                currentSegmentURL = nil
                sessionStarted = false
                segmentStartPTS = nil
                lastVideoPTS = nil
                lastSysAudioPTS = nil
                lastMicAudioPTS = nil

                if hadFrames, activeWriter.status == .writing {
                    let box = WriterBox(activeWriter)
                    activeWriter.inputs.forEach { $0.markAsFinished() }
                    box.writer.finishWriting { [self, box] in
                        queue.async {
                            if box.writer.status == .completed, let finishedURL {
                                self.segmentURLs.append(finishedURL)
                            }
                            cont.resume()
                        }
                    }
                } else {
                    activeWriter.cancelWriting()
                    if let finishedURL { try? FileManager.default.removeItem(at: finishedURL) }
                    cont.resume()
                }
            }
        }
    }

    func grabLatestSnapshot() async -> CGImage? {
        await withCheckedContinuation { cont in
            queue.async { [self] in
                guard let buf = latestPixelBuffer else {
                    cont.resume(returning: nil)
                    return
                }
                let ci = CIImage(cvPixelBuffer: buf)
                cont.resume(returning: ciContext.createCGImage(ci, from: ci.extent))
            }
        }
    }

    func collectMP4Segments() async -> [URL] {
        await withCheckedContinuation { cont in
            queue.async { [self] in cont.resume(returning: segmentURLs) }
        }
    }

    func collectGIFFrames() async -> [GIFFrameArchive.Frame] {
        await withCheckedContinuation { cont in
            queue.async { [self] in cont.resume(returning: gifFrames) }
        }
    }

    func cleanup() {
        queue.async { [self] in
            accepting = false
            writer?.cancelWriting()
            writer = nil
            latestPixelBuffer = nil
            gifFrames.removeAll()
            try? FileManager.default.removeItem(at: sessionDir)
        }
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sample: CMSampleBuffer, of type: SCStreamOutputType) {
        guard accepting, CMSampleBufferIsValid(sample) else { return }

        if type == .screen {
            guard let attachments = (CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false)
                as? [[SCStreamFrameInfo: Any]])?.first,
                  let statusRaw = attachments[.status] as? Int,
                  statusRaw == SCFrameStatus.complete.rawValue,
                  let buffer = sample.imageBuffer else { return }
            latestPixelBuffer = buffer

            if format == .gif {
                handleGIFFrameLocked(buffer)
            } else {
                handleMP4VideoLocked(sample)
            }
            return
        }

        if format == .mp4, sessionStarted, writer?.status == .writing, let startPTS = segmentStartPTS {
            let pts = CMSampleBufferGetPresentationTimeStamp(sample)
            guard pts.isValid, pts >= startPTS else { return }
            if type == .audio, !systemAudioMuted, let input = sysAudioInput, input.isReadyForMoreMediaData {
                if let last = lastSysAudioPTS, pts <= last { return }
                if input.append(sample) { lastSysAudioPTS = pts }
            } else if #available(macOS 15.0, *), type == .microphone, !microphoneMuted,
                      let input = micAudioInput, input.isReadyForMoreMediaData {
                if let last = lastMicAudioPTS, pts <= last { return }
                if input.append(sample) { lastMicAudioPTS = pts }
            }
        }
    }

    func stream(_ stream: SCStream, didStopWithError error: any Error) {
        queue.async { [self] in
            accepting = false
            onError?(L10n.t("采集流已中断：\(error.localizedDescription)", "Capture stream interrupted: \(error.localizedDescription)"))
        }
    }

    private func setupWriterLocked() throws {
        let url = sessionDir.appending(path: "seg-\(segmentURLs.count + 1)-\(UUID().uuidString.prefix(6)).mp4")
        let aw = try AVAssetWriter(outputURL: url, fileType: .mp4)

        let bitrate = max(2_000_000, min(12_000_000, width * height * 4))
        let videoSettings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height,
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: bitrate,
                AVVideoExpectedSourceFrameRateKey: 30,
                AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel
            ]
        ]
        let vInput = AVAssetWriterInput(mediaType: .video, outputSettings: videoSettings)
        vInput.expectsMediaDataInRealTime = true
        guard aw.canAdd(vInput) else { throw MediaExportError.exportFailed(L10n.t("无法添加视频编码输入", "Unable to add video encoder input")) }
        aw.add(vInput)

        let audioSettings = MediaExporter.stereoAACAudioSettings(bitrate: 128_000)

        var sysInput: AVAssetWriterInput?
        if writeSystemAudioTrack {
            let input = AVAssetWriterInput(mediaType: .audio, outputSettings: audioSettings)
            input.expectsMediaDataInRealTime = true
            if aw.canAdd(input) {
                aw.add(input)
                sysInput = input
            }
        }

        var micInput: AVAssetWriterInput?
        if writeMicrophoneTrack {
            let input = AVAssetWriterInput(mediaType: .audio, outputSettings: audioSettings)
            input.expectsMediaDataInRealTime = true
            if aw.canAdd(input) {
                aw.add(input)
                micInput = input
            }
        }

        guard aw.startWriting() else {
            throw MediaExportError.exportFailed(aw.error?.localizedDescription ?? L10n.t("无法启动视频写入器", "Unable to start video writer"))
        }

        self.writer = aw
        self.videoInput = vInput
        self.sysAudioInput = sysInput
        self.micAudioInput = micInput
        self.currentSegmentURL = url
        self.sessionStarted = false
        self.segmentStartPTS = nil
        self.lastVideoPTS = nil
        self.lastSysAudioPTS = nil
        self.lastMicAudioPTS = nil
    }

    private func handleMP4VideoLocked(_ sample: CMSampleBuffer) {
        guard let writer, let videoInput, writer.status == .writing else { return }
        let pts = CMSampleBufferGetPresentationTimeStamp(sample)
        guard pts.isValid else { return }

        if !sessionStarted {
            writer.startSession(atSourceTime: pts)
            sessionStarted = true
            segmentStartPTS = pts
        }
        if let last = lastVideoPTS, pts <= last { return }
        // Bounded backpressure: drop late video frame rather than stalling audio or bloating RAM.
        guard videoInput.isReadyForMoreMediaData else { return }
        if videoInput.append(sample) {
            lastVideoPTS = pts
        }
    }

    private func handleGIFFrameLocked(_ buffer: CVPixelBuffer) {
        guard let start = gifSegmentStartTime, let gifArchive else { return }
        let elapsed = gifBaseElapsed + (CFAbsoluteTimeGetCurrent() - start)
        if elapsed >= gifMaxSeconds || gifFrames.count >= 200 {
            accepting = false
            onAutoStop?()
            return
        }
        do {
            try autoreleasepool {
                let source = CIImage(cvPixelBuffer: buffer)
                guard let image = ciContext.createCGImage(source, from: source.extent) else { return }
                gifFrames.append(try gifArchive.store(image, timestamp: elapsed))
            }
        } catch {
            accepting = false
            onError?(L10n.t("GIF 暂存失败：\(error.localizedDescription)", "Could not store GIF frame: \(error.localizedDescription)"))
            onAutoStop?()
        }
    }
}

// MARK: - Mouse Trail & Click Ripple Overlay (Captured Into Video via SCContentFilter exceptingWindows)

@MainActor
private final class MouseEffectsCanvasView: NSView {
    struct TrailPoint {
        let point: CGPoint
        let time: CFAbsoluteTime
    }

    struct RippleEffect {
        let point: CGPoint
        let startTime: CFAbsoluteTime
        let isRightClick: Bool
    }

    var trailPoints: [TrailPoint] = []
    var ripples: [RippleEffect] = []
    let trailLifetime: CFAbsoluteTime = 0.34
    let rippleLifetime: CFAbsoluteTime = 0.36

    override var isOpaque: Bool { false }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        ctx.clear(bounds)
        let now = CFAbsoluteTimeGetCurrent()

        // 1. Silky tapered glacial-blue cursor motion trail
        if trailPoints.count >= 2 {
            ctx.saveGState()
            ctx.setLineCap(.round)
            ctx.setLineJoin(.round)

            for i in 1..<trailPoints.count {
                let p0 = trailPoints[i - 1]
                let p1 = trailPoints[i]
                let dist = hypot(p1.point.x - p0.point.x, p1.point.y - p0.point.y)
                if dist > 220 { continue }

                let age = now - p1.time
                let life = max(0, min(1, 1.0 - age / trailLifetime))
                if life <= 0.01 { continue }
                let ease = CGFloat(life * life)

                // Outer soft glow ribbon
                ctx.setStrokeColor(CGColor(srgbRed: 0.37, green: 0.65, blue: 1.0, alpha: ease * 0.42))
                ctx.setLineWidth(2.4 + ease * 9.0)
                ctx.move(to: p0.point)
                ctx.addLine(to: p1.point)
                ctx.strokePath()

                // Crisp bright core ribbon
                ctx.setStrokeColor(CGColor(srgbRed: 0.76, green: 0.91, blue: 1.0, alpha: ease * 0.90))
                ctx.setLineWidth(1.1 + ease * 3.6)
                ctx.move(to: p0.point)
                ctx.addLine(to: p1.point)
                ctx.strokePath()
            }

            // Soft cursor tip halo while actively moving
            if let tip = trailPoints.last {
                let tipLife = max(0, min(1, 1.0 - (now - tip.time) / trailLifetime))
                if tipLife > 0.05 {
                    let a = CGFloat(tipLife)
                    let r: CGFloat = 5.5 + a * 3.5
                    let haloRect = CGRect(x: tip.point.x - r, y: tip.point.y - r, width: r * 2, height: r * 2)
                    ctx.setFillColor(CGColor(srgbRed: 0.50, green: 0.78, blue: 1.0, alpha: a * 0.45))
                    ctx.fillEllipse(in: haloRect)
                }
            }
            ctx.restoreGState()
        }

        // 2. Crisp expanding left-click (cyan-blue) & right-click (warm amber) ripples
        for ripple in ripples {
            let progress = max(0, min(1, (now - ripple.startTime) / rippleLifetime))
            guard progress < 1.0 else { continue }
            let eased = 1.0 - pow(1.0 - progress, 2.2)
            let alpha = CGFloat(1.0 - progress)
            let radius = CGFloat(8.0 + eased * 24.0)
            let rect = CGRect(x: ripple.point.x - radius, y: ripple.point.y - radius, width: radius * 2, height: radius * 2)

            ctx.saveGState()
            if ripple.isRightClick {
                ctx.setFillColor(CGColor(srgbRed: 1.0, green: 0.62, blue: 0.18, alpha: alpha * 0.22))
                ctx.fillEllipse(in: rect)
                ctx.setStrokeColor(CGColor(srgbRed: 1.0, green: 0.65, blue: 0.20, alpha: alpha * 0.92))
            } else {
                ctx.setFillColor(CGColor(srgbRed: 0.30, green: 0.72, blue: 1.0, alpha: alpha * 0.22))
                ctx.fillEllipse(in: rect)
                ctx.setStrokeColor(CGColor(srgbRed: 0.35, green: 0.76, blue: 1.0, alpha: alpha * 0.92))
            }
            ctx.setLineWidth(2.6)
            ctx.strokeEllipse(in: rect)
            ctx.restoreGState()
        }
    }
}

@MainActor
private final class MouseEffectsController {
    let overlayPanel: NSPanel
    private let canvasView: MouseEffectsCanvasView
    private let desktopRegion: CGRect
    private var clickGlobalMonitor: Any?
    private var clickLocalMonitor: Any?
    private var tickTimer: Timer?
    private var lastSampledPoint: CGPoint?
    private var needsFinalClear = false

    var showTrail: Bool = false {
        didSet {
            if !showTrail {
                canvasView.trailPoints.removeAll()
                lastSampledPoint = nil
                canvasView.needsDisplay = true
            }
        }
    }
    var showRipple: Bool = false

    var windowID: CGWindowID {
        CGWindowID(overlayPanel.windowNumber)
    }

    init(desktopRegion: CGRect) {
        self.desktopRegion = desktopRegion
        let panel = NSPanel(
            contentRect: desktopRegion,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered, defer: false
        )
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.level = .screenSaver
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        let view = MouseEffectsCanvasView(frame: CGRect(origin: .zero, size: desktopRegion.size))
        panel.contentView = view
        self.overlayPanel = panel
        self.canvasView = view
    }

    func prepareOnScreen() {
        overlayPanel.orderFrontRegardless()
    }

    func start(showTrail: Bool, showRipple: Bool) {
        stopMonitors()
        self.showTrail = showTrail
        self.showRipple = showRipple
        overlayPanel.orderFrontRegardless()

        let eventMask: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .mouseMoved, .leftMouseDragged, .rightMouseDragged]
        clickGlobalMonitor = NSEvent.addGlobalMonitorForEvents(matching: eventMask) { [weak self] event in
            let type = event.type
            let loc = NSEvent.mouseLocation
            Task { @MainActor in self?.handlePointerEvent(type: type, at: loc) }
        }
        clickLocalMonitor = NSEvent.addLocalMonitorForEvents(matching: eventMask) { [weak self] event in
            let type = event.type
            let loc = NSEvent.mouseLocation
            Task { @MainActor in self?.handlePointerEvent(type: type, at: loc) }
            return event
        }
    }

    func stop() {
        stopMonitors()
        canvasView.trailPoints.removeAll()
        canvasView.ripples.removeAll()
        overlayPanel.orderOut(nil)
    }

    private func stopMonitors() {
        stopTickTimer()
        if let clickGlobalMonitor { NSEvent.removeMonitor(clickGlobalMonitor) }
        if let clickLocalMonitor { NSEvent.removeMonitor(clickLocalMonitor) }
        clickGlobalMonitor = nil
        clickLocalMonitor = nil
    }

    private func ensureTickTimerRunning() {
        guard tickTimer == nil else { return }
        tickTimer = Timer.scheduledTimer(withTimeInterval: 1.0 / 60.0, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
    }

    private func stopTickTimer() {
        tickTimer?.invalidate()
        tickTimer = nil
    }

    private func handlePointerEvent(type: NSEvent.EventType, at screenPoint: CGPoint) {
        switch type {
        case .leftMouseDown:
            recordClick(at: screenPoint, isRight: false)
        case .rightMouseDown:
            recordClick(at: screenPoint, isRight: true)
        case .mouseMoved, .leftMouseDragged, .rightMouseDragged:
            recordTrailSample(at: screenPoint, now: CFAbsoluteTimeGetCurrent())
        default:
            break
        }
    }

    private func recordClick(at screenPoint: CGPoint, isRight: Bool) {
        guard showRipple else { return }
        guard desktopRegion.insetBy(dx: -36, dy: -36).contains(screenPoint) else { return }
        let local = CGPoint(x: screenPoint.x - desktopRegion.minX, y: screenPoint.y - desktopRegion.minY)
        canvasView.ripples.append(.init(point: local, startTime: CFAbsoluteTimeGetCurrent(), isRightClick: isRight))
        needsFinalClear = true
        canvasView.needsDisplay = true
        ensureTickTimerRunning()
    }

    private func recordTrailSample(at screenPt: CGPoint, now: CFAbsoluteTime) {
        guard showTrail else { return }
        guard desktopRegion.insetBy(dx: -24, dy: -24).contains(screenPt) else { return }
        let local = CGPoint(x: screenPt.x - desktopRegion.minX, y: screenPt.y - desktopRegion.minY)
        let movedEnough: Bool
        if let last = lastSampledPoint {
            movedEnough = hypot(local.x - last.x, local.y - last.y) >= 1.5
        } else {
            movedEnough = true
        }
        guard movedEnough else { return }
        lastSampledPoint = local
        canvasView.trailPoints.append(.init(point: local, time: now))
        if canvasView.trailPoints.count > 48 {
            canvasView.trailPoints.removeFirst(canvasView.trailPoints.count - 48)
        }
        needsFinalClear = true
        canvasView.needsDisplay = true
        ensureTickTimerRunning()
    }

    private func tick() {
        let now = CFAbsoluteTimeGetCurrent()

        if showTrail {
            recordTrailSample(at: NSEvent.mouseLocation, now: now)
        }

        let trailCutoff = now - canvasView.trailLifetime
        canvasView.trailPoints.removeAll { $0.time < trailCutoff }
        let rippleCutoff = now - canvasView.rippleLifetime
        canvasView.ripples.removeAll { $0.startTime < rippleCutoff }

        let hasActiveVisuals = !canvasView.trailPoints.isEmpty || !canvasView.ripples.isEmpty
        if hasActiveVisuals {
            needsFinalClear = true
            canvasView.needsDisplay = true
        } else if needsFinalClear {
            needsFinalClear = false
            canvasView.needsDisplay = true
            stopTickTimer()
        } else {
            stopTickTimer()
        }
    }
}

// MARK: - Dynamic Marker Hotkey (⌥⇧M active ONLY while recording)

@MainActor
private final class DynamicMarkerHotkey {
    private var handler: EventHandlerRef?
    private var hotKey: EventHotKeyRef?
    private var onTrigger: (() -> Void)?
    private let signature: OSType = 0x43414D4B // CAMK

    func start(onTrigger: @escaping () -> Void) {
        stop()
        self.onTrigger = onTrigger
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let status = InstallEventHandler(GetApplicationEventTarget(), { _, event, ctx in
            guard let event, let ctx else { return OSStatus(eventNotHandledErr) }
            var id = EventHotKeyID()
            let err = GetEventParameter(
                event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                nil, MemoryLayout<EventHotKeyID>.size, nil, &id
            )
            guard err == noErr, id.signature == 0x43414D4B else { return OSStatus(eventNotHandledErr) }
            let box = Unmanaged<DynamicMarkerHotkey>.fromOpaque(ctx).takeUnretainedValue()
            Task { @MainActor in box.onTrigger?() }
            return noErr
        }, 1, &spec, Unmanaged.passUnretained(self).toOpaque(), &handler)
        guard status == noErr else { return }
        let hkID = EventHotKeyID(signature: signature, id: 1)
        RegisterEventHotKey(
            UInt32(kVK_ANSI_M), UInt32(optionKey | shiftKey), hkID,
            GetApplicationEventTarget(), UInt32(kEventHotKeyExclusive), &hotKey
        )
    }

    func stop() {
        if let hotKey { UnregisterEventHotKey(hotKey) }
        if let handler { RemoveEventHandler(handler) }
        hotKey = nil
        handler = nil
        onTrigger = nil
    }
}

// MARK: - ScreenRecorder Coordinator

@MainActor
final class ScreenRecorder {
    let hudState = RecordingHUDState()

    private let displayID: CGDirectDisplayID
    private let targetWindowID: CGWindowID?
    private let options: RecordingOptions
    private let sourceAppName: String?
    private let outputWidth: Int
    private let outputHeight: Int
    private let streamConfig: SCStreamConfiguration
    private let sink: RecordingStreamSink
    private let border: NSPanel
    private let controls: NSPanel
    private let mouseEffects: MouseEffectsController
    private let keystrokeOverlay: KeystrokeOverlayController
    private let webcamPiP: WebcamPiPController
    private let desktopRegion: CGRect
    private let markerHotkey = DynamicMarkerHotkey()

    private var stream: SCStream?
    private var timer: Timer?
    private var statusClearTask: Task<Void, Never>?
    private var clickMonitor: Any?
    private var clickEvents: [RecordedClickEvent] = []
    private var accumulatedDuration: Double = 0
    private var segmentResumeDate: Date?
    private var markers: [StepMarker] = []
    private var isStopped = false
    private var micStreamOutputAttached = false

    var onFinished: ((RecordedMedia) -> Void)?
    var onCancelled: (() -> Void)?
    var onSnapshot: ((CGImage) -> Void)?
    var onAudioStateChanged: (() -> Void)?

    init(
        displayID: CGDirectDisplayID,
        region: CGRect,
        screenFrame: CGRect,
        visibleFrame: CGRect,
        pixelSize: CGSize,
        options: RecordingOptions,
        sourceAppName: String?,
        targetWindowID: CGWindowID? = nil
    ) throws {
        self.displayID = displayID
        self.targetWindowID = targetWindowID
        self.options = options
        self.sourceAppName = sourceAppName

        // Compute even H.264-safe output dimensions respecting quality/GIF limits.
        let maxLongEdge: CGFloat = options.format == .gif ? 960 : (options.quality == .hd1080p ? 1920 : 4096)
        let longest = max(pixelSize.width, pixelSize.height)
        let ratio = longest > maxLongEdge ? (maxLongEdge / longest) : 1.0
        let rawW = max(16, Int((pixelSize.width * ratio).rounded()))
        let rawH = max(16, Int((pixelSize.height * ratio).rounded()))
        self.outputWidth = (rawW / 2) * 2
        self.outputHeight = (rawH / 2) * 2

        let isMP4 = options.format == .mp4
        let cfg = SCStreamConfiguration()
        if targetWindowID == nil {
            cfg.sourceRect = region
        } else {
            cfg.ignoreShadowsSingleWindow = true
        }
        cfg.width = outputWidth
        cfg.height = outputHeight
        cfg.pixelFormat = kCVPixelFormatType_32BGRA
        cfg.minimumFrameInterval = CMTime(value: 1, timescale: isMP4 ? 30 : 10)
        cfg.queueDepth = 4
        cfg.showsCursor = true
        // For MP4, keep system audio capture armed (no extra TCC prompt / no mic indicator)
        // so the user can toggle System Audio ON/OFF instantaneously in the floating control bar.
        cfg.capturesAudio = isMP4
        cfg.excludesCurrentProcessAudio = true
        cfg.sampleRate = 48_000
        cfg.channelCount = 2
        if #available(macOS 15.0, *) {
            cfg.captureMicrophone = isMP4 && options.captureMicrophone
            if !options.microphoneDeviceID.isEmpty {
                cfg.microphoneCaptureDeviceID = options.microphoneDeviceID
            }
        }
        self.streamConfig = cfg

        let hud = hudState
        hud.format = options.format
        hud.isSystemAudioEnabled = isMP4 && options.captureSystemAudio
        hud.isMicrophoneEnabled = isMP4 && options.captureMicrophone
        hud.isMouseTrailEnabled = options.showMouseTrail
        hud.isKeystrokesEnabled = options.showKeystrokes
        hud.isWebcamEnabled = options.showWebcam

        self.sink = try RecordingStreamSink(
            format: options.format,
            width: outputWidth,
            height: outputHeight,
            writeSystemAudioTrack: isMP4,
            systemAudioMuted: !options.captureSystemAudio,
            writeMicrophoneTrack: isMP4 && options.captureMicrophone,
            microphoneMuted: !options.captureMicrophone,
            onAutoStop: {},
            onError: { msg in
                Task { @MainActor in hud.statusNote = msg }
            }
        )

        let desktopRegion = CGRect(
            x: screenFrame.minX + region.minX,
            y: screenFrame.maxY - region.maxY,
            width: region.width, height: region.height
        )
        self.desktopRegion = desktopRegion
        border = Self.panel(at: desktopRegion.insetBy(dx: -2, dy: -2))
        border.ignoresMouseEvents = true
        border.contentView = RecordingBorderView(frame: CGRect(origin: .zero, size: border.frame.size))
        mouseEffects = MouseEffectsController(desktopRegion: desktopRegion)
        keystrokeOverlay = KeystrokeOverlayController(desktopRegion: desktopRegion)
        webcamPiP = WebcamPiPController(desktopRegion: desktopRegion)

        let expandedSize = Self.expandedHUDSize(isMP4: isMP4)
        let controlsRect = Self.controlsFrame(size: expandedSize, around: desktopRegion, visible: visibleFrame)
        controls = Self.panel(at: controlsRect)
        controls.isMovable = true
        controls.isMovableByWindowBackground = true
        controls.hasShadow = true

        // Wire closures after init completes.
        sink.setAutoStop { [weak self] in
            Task { @MainActor in self?.stopAndDeliver() }
        }
        let hudView = RecordingHUDView(
            state: hudState,
            toggleSystemAudio: { [weak self] in self?.toggleSystemAudio() },
            toggleMicrophone: { [weak self] in self?.toggleMicrophone() },
            toggleMouseTrail: { [weak self] in self?.toggleMouseTrail() },
            toggleKeystrokes: { [weak self] in self?.toggleKeystrokes() },
            toggleWebcam: { [weak self] in self?.toggleWebcam() },
            togglePause: { [weak self] in self?.togglePause() },
            addMarker: { [weak self] in self?.addStepMarker() },
            takeSnapshot: { [weak self] in self?.captureQuickSnapshot() },
            toggleCollapse: { [weak self] in self?.toggleCollapsed() },
            stop: { [weak self] in self?.stopAndDeliver() },
            cancel: { [weak self] in self?.cancel() }
        )
        let host = NSHostingView(rootView: hudView)
        host.sizingOptions = []
        host.frame = CGRect(origin: .zero, size: expandedSize)
        controls.contentView = host
    }

    func toggleCollapsed() {
        let next = !hudState.isCollapsed
        hudState.isCollapsed = next
        let size = next
            ? Self.collapsedHUDSize
            : Self.expandedHUDSize(isMP4: options.format == .mp4)
        AirTheme.resizeFloatingPanel(controls, to: size)
    }

    private static let collapsedHUDSize = CGSize(width: 214, height: 46)
    private static func expandedHUDSize(isMP4: Bool) -> CGSize {
        CGSize(width: isMP4 ? 720 : 624, height: 56)
    }

    func start() async throws {
        var micReady = false
        if #available(macOS 15.0, *), options.format == .mp4 && options.captureMicrophone {
            let granted = await AVCaptureDevice.requestAccess(for: .audio)
            if granted {
                micReady = true
            } else {
                streamConfig.captureMicrophone = false
                hudState.isMicrophoneEnabled = false
                sink.setMicrophoneMuted(true)
                flashStatusNote(L10n.t("麦克风未授权，已跳过麦克风", "Microphone access denied, skipped"))
            }
        }

        if targetWindowID == nil {
            border.orderFrontRegardless()
        }
        controls.orderFrontRegardless()
        if targetWindowID == nil {
            mouseEffects.prepareOnScreen()
            keystrokeOverlay.prepareOnScreen()
            if options.showWebcam {
                let ok = await webcamPiP.prepareAndStart()
                hudState.isWebcamEnabled = ok
                if !ok {
                    flashStatusNote(L10n.t("摄像头未授权或不可用，已跳过画中画", "Camera unavailable or denied, skipped PiP"))
                }
            }
        }

        // For single-window recording, isolate the target window directly via desktopIndependentWindow
        // so overlapping apps and notifications never bleed into the recording.
        let filter: SCContentFilter
        if let targetWindowID {
            filter = try await ScreenCapture.freshWindowFilter(for: targetWindowID)
        } else {
            var passthrough: Set<CGWindowID> = [mouseEffects.windowID, keystrokeOverlay.windowID]
            if let camID = webcamPiP.windowID { passthrough.insert(camID) }
            filter = try await ScreenCapture.freshDisplayFilter(
                for: displayID,
                exceptingWindowIDs: passthrough
            )
        }
        if isStopped { throw CancellationError() }

        let stream = SCStream(filter: filter, configuration: streamConfig, delegate: sink)
        self.stream = stream
        try stream.addStreamOutput(sink, type: .screen, sampleHandlerQueue: sink.queue)
        if options.format == .mp4 {
            try stream.addStreamOutput(sink, type: .audio, sampleHandlerQueue: sink.queue)
        }
        if #available(macOS 15.0, *), micReady {
            try stream.addStreamOutput(sink, type: .microphone, sampleHandlerQueue: sink.queue)
            micStreamOutputAttached = true
        }

        try await sink.beginSegment(baseElapsed: 0)
        try await stream.startCapture()
        if isStopped {
            try? await stream.stopCapture()
            throw CancellationError()
        }

        segmentResumeDate = Date()
        hudState.phase = options.format == .gif
            ? L10n.t("录制 GIF 中（上限 20s）", "Recording GIF (20s max)")
            : L10n.t("录制中", "Recording")
        mouseEffects.start(showTrail: hudState.isMouseTrailEnabled, showRipple: options.showClickRipple)
        if targetWindowID == nil {
            keystrokeOverlay.start(enabled: hudState.isKeystrokesEnabled)
        }
        if options.format == .mp4 {
            markerHotkey.start { [weak self] in self?.addStepMarker() }
            startClickTracking()
        }
        startTimer()
    }

    func toggleMouseTrail() {
        guard !hudState.isFinalizing, !isStopped else { return }
        let next = !hudState.isMouseTrailEnabled
        hudState.isMouseTrailEnabled = next
        mouseEffects.showTrail = next
        flashStatusNote(next ? L10n.t("鼠标轨迹：已开启", "Mouse Trail: On") : L10n.t("鼠标轨迹：已关闭", "Mouse Trail: Off"))
        onAudioStateChanged?()
    }

    func toggleKeystrokes() {
        guard !hudState.isFinalizing, !isStopped else { return }
        let next = !hudState.isKeystrokesEnabled
        hudState.isKeystrokesEnabled = next
        keystrokeOverlay.isEnabled = next
        flashStatusNote(next ? L10n.t("快捷键提示：已开启", "Keystrokes: On") : L10n.t("快捷键提示：已关闭", "Keystrokes: Off"))
    }

    func toggleWebcam() {
        guard !hudState.isFinalizing, !isStopped, targetWindowID == nil else { return }
        if webcamPiP.isRunning {
            webcamPiP.stop()
            hudState.isWebcamEnabled = false
            flashStatusNote(L10n.t("摄像头画中画：已关闭", "Webcam PiP: Off"))
        } else {
            Task { @MainActor [weak self] in
                guard let self, !self.isStopped else { return }
                let ok = await self.webcamPiP.prepareAndStart()
                self.hudState.isWebcamEnabled = ok
                if ok, let stream = self.stream {
                    var passthrough: Set<CGWindowID> = [self.mouseEffects.windowID, self.keystrokeOverlay.windowID]
                    if let camID = self.webcamPiP.windowID { passthrough.insert(camID) }
                    if let updated = try? await ScreenCapture.freshDisplayFilter(for: self.displayID, exceptingWindowIDs: passthrough) {
                        try? await stream.updateContentFilter(updated)
                    }
                    self.flashStatusNote(L10n.t("摄像头画中画：已开启", "Webcam PiP: On"))
                } else {
                    self.flashStatusNote(L10n.t("无法打开摄像头，请检查权限", "Unable to open camera; check permissions"))
                }
            }
        }
    }

    private func startClickTracking() {
        guard clickMonitor == nil else { return }
        clickMonitor = NSEvent.addGlobalMonitorForEvents(matching: .leftMouseDown) { [weak self] _ in
            let loc = NSEvent.mouseLocation
            Task { @MainActor [weak self] in
                guard let self, !self.isStopped, !self.hudState.isPaused else { return }
                guard self.desktopRegion.contains(loc), self.desktopRegion.width > 1, self.desktopRegion.height > 1 else { return }
                let nx = (loc.x - self.desktopRegion.minX) / self.desktopRegion.width
                // Convert AppKit bottom-left Y to normalized top-left Y.
                let ny = (self.desktopRegion.maxY - loc.y) / self.desktopRegion.height
                let t = self.currentElapsedSeconds()
                self.clickEvents.append(RecordedClickEvent(timestamp: t, normalizedX: nx, normalizedY: ny))
            }
        }
    }

    func toggleSystemAudio() {
        guard options.format == .mp4, !hudState.isFinalizing, !isStopped else { return }
        let next = !hudState.isSystemAudioEnabled
        hudState.isSystemAudioEnabled = next
        sink.setSystemAudioMuted(!next)
        flashStatusNote(next ? L10n.t("系统声音：已开启", "System Audio: On") : L10n.t("系统声音：已静音", "System Audio: Muted"))
        onAudioStateChanged?()
    }

    func toggleMicrophone() {
        guard options.format == .mp4, !hudState.isFinalizing, !hudState.isAudioToggling, !isStopped else { return }
        guard #available(macOS 15.0, *) else {
            flashStatusNote(L10n.t("麦克风录制需 macOS 15+", "Microphone requires macOS 15+"))
            return
        }

        // If microphone capture is already attached to SCStream, mute/unmute is instantaneous.
        if micStreamOutputAttached {
            let next = !hudState.isMicrophoneEnabled
            hudState.isMicrophoneEnabled = next
            sink.setMicrophoneMuted(!next)
            flashStatusNote(next ? L10n.t("麦克风：已开启", "Microphone: On") : L10n.t("麦克风：已静音", "Microphone: Muted"))
            onAudioStateChanged?()
            return
        }

        // Dynamically activate microphone capture mid-recording without stopping the session.
        hudState.isAudioToggling = true
        Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.hudState.isAudioToggling = false }
            let granted = await AVCaptureDevice.requestAccess(for: .audio)
            guard granted else {
                self.flashStatusNote(L10n.t("麦克风未授权，请在系统设置开启", "Microphone denied; enable in System Settings"))
                return
            }
            guard !self.isStopped, let activeStream = self.stream else { return }
            do {
                let wasPaused = self.hudState.isPaused
                if !wasPaused {
                    await self.sink.finishCurrentSegment()
                }
                self.streamConfig.captureMicrophone = true
                if !self.options.microphoneDeviceID.isEmpty {
                    self.streamConfig.microphoneCaptureDeviceID = self.options.microphoneDeviceID
                }
                try activeStream.addStreamOutput(self.sink, type: .microphone, sampleHandlerQueue: self.sink.queue)
                try await activeStream.updateConfiguration(self.streamConfig)
                self.micStreamOutputAttached = true
                self.sink.enableMicrophoneTrack()
                if !wasPaused {
                    try await self.sink.beginSegment(baseElapsed: self.currentElapsedSeconds())
                }
                self.hudState.isMicrophoneEnabled = true
                self.flashStatusNote(L10n.t("麦克风：已开启", "Microphone: On"))
                self.onAudioStateChanged?()
            } catch {
                self.flashStatusNote(L10n.t("开启麦克风失败：\(error.localizedDescription)", "Failed to enable mic: \(error.localizedDescription)"))
            }
        }
    }

    func togglePause() {
        guard !hudState.isFinalizing, !isStopped else { return }
        if hudState.isPaused {
            Task { @MainActor in
                do {
                    try await sink.beginSegment(baseElapsed: accumulatedDuration)
                    segmentResumeDate = Date()
                    hudState.isPaused = false
                    hudState.phase = options.format == .gif
                        ? L10n.t("录制 GIF 中", "Recording GIF")
                        : L10n.t("录制中", "Recording")
                } catch {
                    flashStatusNote(L10n.t("恢复录制失败：\(error.localizedDescription)", "Resume failed: \(error.localizedDescription)"))
                }
            }
        } else {
            if let start = segmentResumeDate {
                accumulatedDuration += Date().timeIntervalSince(start)
                segmentResumeDate = nil
            }
            hudState.isPaused = true
            hudState.phase = L10n.t("已暂停", "Paused")
            Task { @MainActor in
                await sink.finishCurrentSegment()
            }
        }
    }

    func addStepMarker() {
        guard options.format == .mp4, !hudState.isFinalizing, !isStopped else { return }
        let t = currentElapsedSeconds()
        let marker = StepMarker(timelineSeconds: t, title: L10n.t("步骤 \(markers.count + 1)", "Step \(markers.count + 1)"))
        markers.append(marker)
        hudState.markerCount = markers.count
        flashStatusNote(L10n.t("已标记步骤 \(markers.count)（\(MediaExporter.formatShortTime(t))）", "Marked Step \(markers.count) (\(MediaExporter.formatShortTime(t)))"))
    }

    func captureQuickSnapshot() {
        Task { @MainActor in
            if let img = await sink.grabLatestSnapshot() {
                onSnapshot?(img)
                flashStatusNote(L10n.t("已截取当前录制帧", "Captured current frame"))
            }
        }
    }

    private func flashStatusNote(_ note: String) {
        statusClearTask?.cancel()
        hudState.statusNote = note
        statusClearTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(2.4))
            guard let self, !Task.isCancelled, self.hudState.statusNote == note else { return }
            self.hudState.statusNote = nil
        }
    }

    func stopAndDeliver() {
        guard !isStopped, !hudState.isFinalizing else { return }
        isStopped = true
        hudState.isFinalizing = true
        hudState.statusNote = nil
        hudState.phase = L10n.t("正在封装成品…", "Finalizing…")
        if let start = segmentResumeDate {
            accumulatedDuration += Date().timeIntervalSince(start)
            segmentResumeDate = nil
        }
        teardownActiveMonitors()

        Task { @MainActor [self] in
            let thumb = await sink.grabLatestSnapshot()
            await sink.finishCurrentSegment()
            if let stream {
                try? await stream.stopCapture()
                self.stream = nil
            }
            border.orderOut(nil)
            controls.orderOut(nil)

            if options.format == .gif {
                let frames = await sink.collectGIFFrames()
                sink.cleanup()
                guard !frames.isEmpty else {
                    onCancelled?()
                    return
                }
                let media = RecordedMedia(
                    payload: .gif(frames: frames, width: outputWidth, height: outputHeight),
                    sourceAppName: sourceAppName,
                    thumbnail: thumb ?? frames.first?.loadImage(maxPixelSize: 360)
                )
                onFinished?(media)
            } else {
                let segments = await sink.collectMP4Segments()
                guard !segments.isEmpty else {
                    sink.cleanup()
                    onCancelled?()
                    return
                }
                let outURL = FileManager.default.temporaryDirectory
                    .appending(path: "capture-air-recording-\(Int(Date().timeIntervalSince1970)).mp4")
                do {
                    let finalURL = try await MediaExporter.stitchSegments(segments, to: outURL)
                    sink.cleanup()
                    let media = RecordedMedia(
                        payload: .mp4(
                            url: finalURL,
                            duration: accumulatedDuration,
                            width: outputWidth,
                            height: outputHeight,
                            markers: markers,
                            clickEvents: clickEvents
                        ),
                        sourceAppName: sourceAppName,
                        thumbnail: thumb
                    )
                    onFinished?(media)
                } catch {
                    sink.cleanup()
                    onCancelled?()
                }
            }
        }
    }

    func cancel() {
        guard !isStopped else { return }
        isStopped = true
        teardownActiveMonitors()
        border.orderOut(nil)
        controls.orderOut(nil)
        let activeStream = stream
        stream = nil
        Task {
            try? await activeStream?.stopCapture()
            sink.cleanup()
        }
        onCancelled?()
    }

    private func currentElapsedSeconds() -> Double {
        if let start = segmentResumeDate {
            return accumulatedDuration + Date().timeIntervalSince(start)
        }
        return accumulatedDuration
    }

    private func startTimer() {
        let t = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self, !self.isStopped else { return }
                let secs = self.currentElapsedSeconds()
                if Int(secs) != Int(self.hudState.elapsedSeconds) || self.hudState.elapsedSeconds == 0 {
                    self.hudState.elapsedSeconds = secs
                }
            }
        }
        t.tolerance = 0.1
        timer = t
    }

    private func teardownActiveMonitors() {
        statusClearTask?.cancel()
        statusClearTask = nil
        timer?.invalidate()
        timer = nil
        if let cm = clickMonitor { NSEvent.removeMonitor(cm); clickMonitor = nil }
        mouseEffects.stop()
        keystrokeOverlay.stop()
        webcamPiP.stop()
        markerHotkey.stop()
    }

    private static func panel(at rect: CGRect) -> NSPanel {
        let p = NSPanel(contentRect: rect, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.backgroundColor = .clear
        p.isOpaque = false
        p.hasShadow = false
        p.isReleasedWhenClosed = false
        p.hidesOnDeactivate = false
        p.level = .statusBar
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        return p
    }

    private static func controlsFrame(size: CGSize, around region: CGRect, visible: CGRect) -> CGRect {
        let gap: CGFloat = 10
        let x = min(max(visible.minX + gap, region.midX - size.width / 2), visible.maxX - size.width - gap)
        let above = region.maxY + gap
        let below = region.minY - size.height - gap
        if above + size.height <= visible.maxY { return CGRect(origin: CGPoint(x: x, y: above), size: size) }
        if below >= visible.minY { return CGRect(origin: CGPoint(x: x, y: below), size: size) }
        return CGRect(origin: CGPoint(x: x, y: visible.maxY - size.height - gap), size: size)
    }
}

private final class RecordingBorderView: NSView {
    override func draw(_ dirtyRect: NSRect) {
        NSColor.systemRed.withAlphaComponent(0.9).setStroke()
        let line = NSBezierPath(rect: bounds.insetBy(dx: 1, dy: 1))
        line.lineWidth = 2
        line.stroke()
    }
}

private struct RecordingHUDView: View {
    let state: RecordingHUDState
    let toggleSystemAudio: () -> Void
    let toggleMicrophone: () -> Void
    let toggleMouseTrail: () -> Void
    let toggleKeystrokes: () -> Void
    let toggleWebcam: () -> Void
    let togglePause: () -> Void
    let addMarker: () -> Void
    let takeSnapshot: () -> Void
    let toggleCollapse: () -> Void
    let stop: () -> Void
    let cancel: () -> Void

    @Environment(\.colorScheme) private var scheme

    var body: some View {
        if state.isCollapsed {
            collapsedBody
        } else {
            expandedBody
        }
    }

    private var collapsedBody: some View {
        AirFloatingChrome(cornerRadius: 23, padding: 7) {
            ZStack {
                AirWindowDragArea(onDoubleClick: toggleCollapse)
                HStack(spacing: 7) {
                    AirPanelDragGrip(height: 30, onDoubleClick: toggleCollapse)
                    AirLiveDot(color: state.isPaused ? AirTheme.adaptiveAmber : .red, pulsing: !state.isPaused && !state.isFinalizing)
                        .allowsHitTesting(false)
                    Text(MediaExporter.formatShortTime(state.elapsedSeconds))
                        .font(.system(size: 14, weight: .semibold, design: .rounded).monospacedDigit())
                        .foregroundStyle(AirTheme.floatingInk(scheme))
                        .frame(width: 46, alignment: .leading)
                        .allowsHitTesting(false)

                    AirIconButton(
                        icon: "chevron.down.circle",
                        title: L10n.t("展开录屏控制条", "Expand Recording Controls"),
                        size: CGSize(width: 28, height: 28),
                        iconSize: 14,
                        action: toggleCollapse
                    )

                    Button(action: stop) {
                        Text(L10n.t("完成", "Done"))
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 10)
                            .frame(height: 28)
                            .background(Color(red: 0.84, green: 0.16, blue: 0.16), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    }
                    .buttonStyle(AirPressButtonStyle())
                    .disabled(state.isFinalizing)
                    .help(L10n.t("结束录屏", "Stop Recording"))
                }
            }
            .frame(width: 200, height: 32)
        }
        .fixedSize()
    }

    private var expandedBody: some View {
        AirFloatingChrome(cornerRadius: 15, padding: 10) {
            ZStack {
                AirWindowDragArea(onDoubleClick: toggleCollapse)
                HStack(spacing: 7) {
                    AirPanelDragGrip(height: 32, onDoubleClick: toggleCollapse)

                    AirLiveDot(color: state.isPaused ? AirTheme.adaptiveAmber : .red, pulsing: !state.isPaused && !state.isFinalizing)
                        .allowsHitTesting(false)
                    Text(MediaExporter.formatShortTime(state.elapsedSeconds))
                        .font(.system(size: 14.5, weight: .semibold, design: .rounded).monospacedDigit())
                        .foregroundStyle(AirTheme.floatingInk(scheme))
                        .frame(width: 48, alignment: .leading)
                        .allowsHitTesting(false)
                    Text(state.statusNote ?? state.phase)
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(AirTheme.floatingInk(scheme).opacity(0.68))
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .allowsHitTesting(false)

                    if state.format == .mp4 {
                        AirIconButton(
                            icon: state.isSystemAudioEnabled ? "speaker.wave.2.fill" : "speaker.slash.fill",
                            title: state.isSystemAudioEnabled
                                ? L10n.t("系统声音：录制中（点击静音）", "System Audio: On (Click to Mute)")
                                : L10n.t("系统声音：已关闭（点击开启）", "System Audio: Off (Click to Enable)"),
                            isSelected: state.isSystemAudioEnabled,
                            size: CGSize(width: 30, height: 30),
                            action: toggleSystemAudio
                        )

                        AirIconButton(
                            icon: state.isMicrophoneEnabled ? "mic.fill" : "mic.slash.fill",
                            title: state.isMicrophoneEnabled
                                ? L10n.t("麦克风：录制中（点击静音）", "Microphone: On (Click to Mute)")
                                : L10n.t("麦克风：已关闭（点击开启）", "Microphone: Off (Click to Enable)"),
                            isSelected: state.isMicrophoneEnabled,
                            isDisabled: state.isAudioToggling,
                            size: CGSize(width: 30, height: 30),
                            action: toggleMicrophone
                        )
                    }

                    AirIconButton(
                        icon: "cursorarrow.motionlines",
                        title: state.isMouseTrailEnabled
                            ? L10n.t("鼠标轨迹：已开启（点击关闭）", "Mouse Trail: On (Click to Disable)")
                            : L10n.t("鼠标轨迹：已关闭（点击开启）", "Mouse Trail: Off (Click to Enable)"),
                        isSelected: state.isMouseTrailEnabled,
                        size: CGSize(width: 30, height: 30),
                        action: toggleMouseTrail
                    )

                    AirIconButton(
                        icon: "command",
                        title: state.isKeystrokesEnabled
                            ? L10n.t("快捷键按键提示：已开启（点击关闭）", "Keystrokes HUD: On (Click to Disable)")
                            : L10n.t("快捷键按键提示：已关闭（点击开启）", "Keystrokes HUD: Off (Click to Enable)"),
                        isSelected: state.isKeystrokesEnabled,
                        size: CGSize(width: 30, height: 30),
                        action: toggleKeystrokes
                    )

                    AirIconButton(
                        icon: state.isWebcamEnabled ? "video.fill" : "video.slash.fill",
                        title: state.isWebcamEnabled
                            ? L10n.t("摄像头画中画：已开启（点击关闭）", "Webcam PiP: On (Click to Disable)")
                            : L10n.t("摄像头画中画：已关闭（点击开启）", "Webcam PiP: Off (Click to Enable)"),
                        isSelected: state.isWebcamEnabled,
                        size: CGSize(width: 30, height: 30),
                        action: toggleWebcam
                    )

                    AirIconButton(
                        icon: state.isPaused ? "play.fill" : "pause.fill",
                        title: state.isPaused ? L10n.t("恢复录制", "Resume Recording") : L10n.t("暂停录制", "Pause Recording"),
                        size: CGSize(width: 30, height: 30),
                        action: togglePause
                    )

                    if state.format == .mp4 {
                        Button(action: addMarker) {
                            HStack(spacing: 4) {
                                Image(systemName: "flag.fill").font(.system(size: 11.5))
                                Text("\(state.markerCount)")
                                    .font(.system(size: 12.5, weight: .semibold).monospacedDigit())
                                    .frame(minWidth: 12, alignment: .trailing)
                            }
                            .foregroundStyle(AirTheme.floatingInk(scheme))
                            .padding(.horizontal, 8)
                            .frame(height: 30)
                            .background(Color.primary.opacity(scheme == .dark ? 0.14 : 0.08), in: RoundedRectangle(cornerRadius: 7.5, style: .continuous))
                        }
                        .buttonStyle(AirPressButtonStyle())
                        .help(L10n.t("添加步骤标记 (⌥⇧M)", "Add Step Marker (⌥⇧M)"))
                    }

                    AirIconButton(icon: "camera", title: L10n.t("抓取当前帧截图", "Capture Frame Snapshot"), size: CGSize(width: 30, height: 30), action: takeSnapshot)

                    AirIconButton(
                        icon: "minus",
                        title: L10n.t("收起为迷你胶囊（可拖动）", "Collapse to Mini Pill (Draggable)"),
                        size: CGSize(width: 28, height: 30),
                        iconSize: 13,
                        action: toggleCollapse
                    )

                    Button(action: cancel) {
                        Text(L10n.t("取消", "Cancel"))
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(AirTheme.floatingInk(scheme))
                            .padding(.horizontal, 10)
                            .frame(height: 30)
                            .background(Color.primary.opacity(scheme == .dark ? 0.14 : 0.08), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    }
                    .buttonStyle(AirPressButtonStyle())

                    Button(action: stop) {
                        Text(L10n.t("完成", "Done"))
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 12)
                            .frame(height: 30)
                            .background(Color(red: 0.84, green: 0.16, blue: 0.16), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    }
                    .buttonStyle(AirPressButtonStyle())
                }
            }
            .disabled(state.isFinalizing)
            .frame(width: state.format == .mp4 ? 700 : 604, height: 36)
        }
        .fixedSize()
    }
}

// MARK: - Pre-Recording Setup Sheet

struct RecordingSetupView: View {
    @State var options: RecordingOptions
    let targetSummary: String
    let onStart: (RecordingOptions) -> Void
    let onCancel: () -> Void

    @State private var microphones: [AudioInputDevice] = AudioInputDevice.availableMicrophones()
    @State private var micAuthStatus: AVAuthorizationStatus = AVCaptureDevice.authorizationStatus(for: .audio)
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .fill((options.format == .gif ? AirTheme.glacialBlue : Color.red).opacity(0.14))
                        .frame(width: 40, height: 40)
                    Image(systemName: options.format == .gif ? "photo.stack" : "record.circle.fill")
                        .foregroundStyle(options.format == .gif ? AirTheme.glacialBlue : .red)
                        .font(.system(size: 20, weight: .semibold))
                }
                VStack(alignment: .leading, spacing: 3) {
                    Text(options.format == .gif
                         ? L10n.t("准备录制 GIF 动图", "GIF Recording Setup")
                         : L10n.t("屏幕录制控制台", "Screen Recording Setup"))
                        .font(AirType.windowTitle)
                    Text(targetSummary)
                        .font(AirType.captionMedium.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 2)
                        .background(AirTheme.trayFill(scheme), in: Capsule())
                }
                Spacer()
            }

            if options.format == .mp4 {
                AirInspectorSection(title: L10n.t("声音与麦克风（可选，录制中也可随时开关）", "Audio & Microphone (toggleable anytime)"), icon: "waveform") {
                    Toggle(isOn: $options.captureSystemAudio) {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(L10n.t("录制系统声音", "System Audio"))
                            Text(L10n.t("捕获电脑播放的音视频与会议声音（自动排除\(L10n.appName)提示音）", "Capture system media & meetings (excludes \(L10n.appName) sounds)"))
                                .font(AirType.caption)
                                .foregroundStyle(.secondary)
                        }
                    }

                    if #available(macOS 15.0, *) {
                        Divider()
                        Toggle(isOn: $options.captureMicrophone) {
                            VStack(alignment: .leading, spacing: 1) {
                                Text(L10n.t("录制麦克风旁白", "Microphone Narration"))
                                Text(L10n.t("与系统声音自动混音输出单轨立体声，微信/飞书/QuickTime 均可正常播放", "Auto-mixed into a single stereo track for universal playback"))
                                    .font(AirType.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }

                        if options.captureMicrophone {
                            HStack {
                                Text(L10n.t("输入设备", "Input Device"))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                Spacer()
                                Picker(L10n.t("麦克风设备", "Microphone"), selection: $options.microphoneDeviceID) {
                                    Text(L10n.t("跟随系统默认", "System Default")).tag("")
                                    ForEach(microphones) { mic in
                                        Text(mic.name).tag(mic.id)
                                    }
                                }
                                .labelsHidden()
                                .frame(width: 210)
                            }

                            if micAuthStatus == .denied || micAuthStatus == .restricted {
                                HStack(spacing: 8) {
                                    Label(L10n.t("麦克风权限未开启", "Microphone permission denied"), systemImage: "exclamationmark.triangle.fill")
                                        .font(.caption)
                                        .foregroundStyle(.orange)
                                    Spacer()
                                    Button(L10n.t("前往系统设置", "Open System Settings")) {
                                        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone") {
                                            NSWorkspace.shared.open(url)
                                        }
                                    }
                                    .controlSize(.small)
                                }
                            }
                        }
                    } else {
                        Text(L10n.t("麦克风录制需要 macOS 15 或更高版本，当前系统支持录制系统声音。", "Microphone recording requires macOS 15+. System audio is supported."))
                            .font(AirType.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            } else {
                AirInspectorSection(title: L10n.t("GIF 录制说明", "GIF Recording Notes"), icon: "photo.stack") {
                    Text(L10n.t("GIF 默认无声、10 fps、长边上限 960 px、最长 20 秒，录制完成后可裁切区间并一键复制。", "GIF records muted at 10 fps, up to 960 px max edge and 20s duration. Trim and copy right after."))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            AirInspectorSection(title: L10n.t("画质与辅助", "Quality & Overlays"), icon: "slider.horizontal.3") {
                if options.format == .mp4 {
                    HStack {
                        Text(L10n.t("输出画质", "Output Quality"))
                        Spacer()
                        Picker(L10n.t("输出画质", "Output Quality"), selection: $options.quality) {
                            ForEach(RecordingQuality.allCases) { Text($0.title).tag($0) }
                        }
                        .labelsHidden()
                        .frame(width: 200)
                    }
                }
                Toggle(L10n.t("显示鼠标移动轨迹（渐隐拖尾，直接录进画面）", "Show mouse trail (fading ribbon baked into video)"), isOn: $options.showMouseTrail)
                Toggle(L10n.t("显示鼠标点击波纹高亮（左键蓝色 / 右键橙色）", "Show click ripples (blue left-click / amber right-click)"), isOn: $options.showClickRipple)
                Toggle(L10n.t("显示快捷键按键提示（仅组合键与功能键，不记录打字）", "Show shortcut keystrokes (modifiers & function keys only)"), isOn: $options.showKeystrokes)
                Toggle(L10n.t("开启摄像头圆形画中画（可拖拽角落与切圆/方）", "Show webcam PiP bubble (draggable, circle/rect)"), isOn: $options.showWebcam)
                Toggle(L10n.t("录制期间自动隐藏桌面图标（停录自动恢复）", "Hide desktop icons while recording (auto-restored)"), isOn: $options.hideDesktopIcons)
                HStack {
                    Text(L10n.t("开始前倒计时", "Countdown"))
                    Spacer()
                    Picker(L10n.t("开始前倒计时", "Countdown"), selection: $options.countdownSeconds) {
                        Text(L10n.t("立即开始", "Instant")).tag(0)
                        Text(L10n.t("3 秒", "3s")).tag(3)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(width: 160)
                }
            }

            HStack {
                if options.format == .mp4 {
                    Text(L10n.t("录屏中可点悬浮条喇叭 / 麦克风按钮实时开关", "Toggle audio & mic live from the floating HUD"))
                        .font(AirType.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button(L10n.t("取消", "Cancel"), action: onCancel)
                Button(L10n.t("开始录制", "Start Recording")) { onStart(options) }
                    .buttonStyle(.borderedProminent)
                    .tint(options.format == .gif ? AirTheme.glacialBlue : .red)
            }
        }
        .padding(18)
        .frame(width: 470)
        .onAppear {
            microphones = AudioInputDevice.availableMicrophones()
            micAuthStatus = AVCaptureDevice.authorizationStatus(for: .audio)
        }
    }
}
