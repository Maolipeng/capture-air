import AppKit
import AVFoundation
import CaptureAirCore
import CoreMedia
import ScreenCaptureKit
import SwiftUI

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
    private var captureStartedAt: Date?
    private var markers: [StepMarker] = []
    private var isStopped = false
    private var micStreamOutputAttached = false
    private var isTogglingPause = false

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
        guard !isStopped else { throw CancellationError() }
        var micReady = false
        if #available(macOS 15.0, *), options.format == .mp4 && options.captureMicrophone {
            let granted = await AVCaptureDevice.requestAccess(for: .audio)
            guard !isStopped else { throw CancellationError() }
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
                guard !isStopped else {
                    webcamPiP.stop()
                    throw CancellationError()
                }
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

        let startedAt = Date()
        captureStartedAt = startedAt
        segmentResumeDate = startedAt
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
        guard options.format == .mp4, !hudState.isFinalizing, !hudState.isAudioToggling, !isTogglingPause, !isStopped else { return }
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
                guard !self.isStopped else { return }
                self.streamConfig.captureMicrophone = true
                if !self.options.microphoneDeviceID.isEmpty {
                    self.streamConfig.microphoneCaptureDeviceID = self.options.microphoneDeviceID
                }
                try activeStream.addStreamOutput(self.sink, type: .microphone, sampleHandlerQueue: self.sink.queue)
                try await activeStream.updateConfiguration(self.streamConfig)
                guard !self.isStopped else { return }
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
        guard !hudState.isFinalizing, !hudState.isAudioToggling, !isTogglingPause, !isStopped else { return }
        isTogglingPause = true
        if hudState.isPaused {
            Task { @MainActor in
                defer { isTogglingPause = false }
                guard !isStopped else { return }
                do {
                    try await sink.beginSegment(baseElapsed: accumulatedDuration)
                    guard !isStopped else { return }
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
                isTogglingPause = false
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
        let endedAt = Date()
        isStopped = true
        hudState.isFinalizing = true
        hudState.statusNote = nil
        hudState.phase = L10n.t("正在封装成品…", "Finalizing…")
        if let start = segmentResumeDate {
            accumulatedDuration += endedAt.timeIntervalSince(start)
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
                    thumbnail: thumb ?? frames.first?.loadImage(maxPixelSize: 360),
                    capturedAt: captureStartedAt,
                    captureEndedAt: endedAt
                )
                onFinished?(media)
            } else {
                let result = await sink.collectMP4Segments()
                await deliverMP4(segments: result.urls, failure: result.failure, thumbnail: thumb, endedAt: endedAt)
            }
        }
    }

    private func deliverMP4(segments: [URL], failure: String?, thumbnail: CGImage?, endedAt: Date) async {
        guard !segments.isEmpty else {
            sink.cleanup()
            let reason = failure ?? L10n.t("没有写入可播放的片段。", "No playable segments were written.")
            CaptureFeedback.showAlert(L10n.t("无法交付录屏", "Couldn't deliver recording"), reason)
            onCancelled?()
            return
        }

        while true {
            let output = FileManager.default.temporaryDirectory.appending(path: "capture-air-recording-\(UUID()).mp4")
            do {
                let finalURL = try await MediaExporter.stitchSegments(segments, to: output)
                let duration: Double
                if let failure {
                    let actual = try? await AVURLAsset(url: finalURL).load(.duration).seconds
                    duration = actual.flatMap { $0.isFinite && $0 > 0 ? $0 : nil } ?? accumulatedDuration
                    CaptureFeedback.showAlert(
                        L10n.t("已恢复部分录屏", "Partial recording recovered"),
                        L10n.t("\(failure) 已导出可播放的内容。", "\(failure) Playable footage was exported.")
                    )
                } else {
                    duration = accumulatedDuration
                }
                sink.cleanup()
                onFinished?(RecordedMedia(
                    payload: .mp4(
                        url: finalURL, duration: duration, width: outputWidth, height: outputHeight,
                        markers: failure == nil ? markers : [], clickEvents: failure == nil ? clickEvents : []
                    ),
                    sourceAppName: sourceAppName,
                    thumbnail: failure == nil ? thumbnail : nil,
                    isPartialRecovery: failure != nil,
                    capturedAt: captureStartedAt,
                    captureEndedAt: endedAt
                ))
                return
            } catch {
                try? FileManager.default.removeItem(at: output)
                let alert = NSAlert()
                alert.alertStyle = .warning
                alert.messageText = L10n.t("无法合并录屏片段", "Couldn't combine recording segments")
                alert.informativeText = L10n.t(
                    "\(error.localizedDescription) 已保留可用片段。你可以重试，或在 Finder 中将片段复制到其他位置。",
                    "\(error.localizedDescription) Playable segments are retained. Retry, or copy the segments to another location from Finder."
                )
                alert.addButton(withTitle: L10n.t("重试", "Retry"))
                alert.addButton(withTitle: L10n.t("在 Finder 中显示", "Show in Finder"))
                alert.addButton(withTitle: L10n.t("关闭", "Close"))
                let choice = AirTheme.runAlert(alert)
                if choice == .alertFirstButtonReturn { continue }
                if choice == .alertSecondButtonReturn {
                    NSWorkspace.shared.activateFileViewerSelecting(segments)
                }
                onCancelled?()
                return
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

    func screenParametersDidChange() {
        guard controls.isVisible, let screen = NSScreen.captureScreen(preferred: displayID) else { return }
        controls.setFrame(CapturePanelPlacement.clamped(controls.frame, to: screen.visibleFrame), display: true)
    }
}
