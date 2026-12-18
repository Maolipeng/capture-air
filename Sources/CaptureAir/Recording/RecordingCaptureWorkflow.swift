import AppKit
import CaptureAirCore
import Observation

@MainActor
@Observable
final class RecordingCaptureWorkflow {
    private(set) var isActive = false
    private(set) var isMP4 = false
    private(set) var isPaused = false
    private(set) var isSystemAudioOn = false
    private(set) var isMicrophoneOn = false
    private(set) var isMouseTrailOn = false

    @ObservationIgnored var canStart: () -> Bool = { true }
    @ObservationIgnored var onSnapshot: ((CGImage, String?) -> Void)?
    @ObservationIgnored var onFinished: ((RecordedMedia) -> Void)?
    @ObservationIgnored var onError: ((String, String) -> Void)?

    @ObservationIgnored private var recorder: ScreenRecorder?
    @ObservationIgnored private let recordingSetup: RecordingSetupWindow
    @ObservationIgnored private let desktopIcons: DesktopIconManager
    @ObservationIgnored private let feedback: CaptureFeedback

    init(preferences: AppPreferences, desktopIcons: DesktopIconManager, feedback: CaptureFeedback) {
        recordingSetup = RecordingSetupWindow(preferences: preferences)
        self.desktopIcons = desktopIcons
        self.feedback = feedback
    }

    func presentRegionSetup(
        snapshot: ScreenCapture.Snapshot,
        region: CGRect,
        format: RecordingFormat,
        previousApp: NSRunningApplication?
    ) {
        let aligned = CaptureRegion(region, snapshot: snapshot)

        let summary = L10n.t("选区 \(Int(aligned.pixelSize.width)) × \(Int(aligned.pixelSize.height)) px", "Area \(Int(aligned.pixelSize.width)) × \(Int(aligned.pixelSize.height)) px")
        recordingSetup.present(format: format, scope: .region, summary: summary) { [weak self] options in
            self?.launchRecording(
                snapshot: snapshot, region: aligned.rect, pixelSize: aligned.pixelSize,
                options: options, previousApp: previousApp
            )
        }
    }

    func presentWindowSetup(
        snapshot: ScreenCapture.Snapshot,
        target: WindowTarget,
        format: RecordingFormat,
        previousApp: NSRunningApplication?
    ) {
        let scale = max(1, snapshot.scaleFactor)
        let rawSize = target.window.frame.size
        let pixelSize = CGSize(
            width: max(64, (rawSize.width * scale).rounded()),
            height: max(64, (rawSize.height * scale).rounded())
        )

        let summary = L10n.t("窗口「\(target.name)」· \(Int(pixelSize.width)) × \(Int(pixelSize.height)) px（隔离弹窗）", "Window \"\(target.name)\" · \(Int(pixelSize.width)) × \(Int(pixelSize.height)) px (Isolated)")
        recordingSetup.present(format: format, scope: .window, summary: summary) { [weak self] options in
            self?.launchRecording(
                snapshot: snapshot, region: target.rect, pixelSize: pixelSize, options: options,
                previousApp: previousApp, targetWindowID: target.window.windowID, overrideAppName: target.appName
            )
        }
    }

    func togglePause() {
        recorder?.togglePause()
        isPaused = recorder?.hudState.isPaused ?? false
    }

    func toggleSystemAudio() {
        recorder?.toggleSystemAudio()
        syncOptions()
    }

    func toggleMicrophone() {
        recorder?.toggleMicrophone()
        syncOptions()
    }

    func toggleMouseTrail() {
        recorder?.toggleMouseTrail()
        syncOptions()
    }

    func addStepMarker() { recorder?.addStepMarker() }
    func screenParametersDidChange() { recorder?.screenParametersDidChange() }
    func stopAndDeliver() { recorder?.stopAndDeliver() }
    func cancel() { recorder?.cancel() }

    private func syncOptions() {
        isSystemAudioOn = recorder?.hudState.isSystemAudioEnabled ?? false
        isMicrophoneOn = recorder?.hudState.isMicrophoneEnabled ?? false
        isMouseTrailOn = recorder?.hudState.isMouseTrailEnabled ?? false
    }

    private func clearRecorder() {
        desktopIcons.endRecordingHide()
        recorder = nil
        isActive = false
        isMP4 = false
        isPaused = false
        syncOptions()
    }

    private func launchRecording(
        snapshot: ScreenCapture.Snapshot,
        region: CGRect,
        pixelSize: CGSize,
        options: RecordingOptions,
        previousApp: NSRunningApplication?,
        targetWindowID: CGWindowID? = nil,
        overrideAppName: String? = nil
    ) {
        guard recorder == nil, canStart() else { return }
        let visible = NSScreen.screens.first(where: { $0.frame == snapshot.screenFrame })?.visibleFrame ?? snapshot.screenFrame
        let sourceApp = overrideAppName ?? previousApp?.localizedName
        feedback.startCountdown(seconds: options.countdownSeconds, kind: .recording, on: visible) { [weak self] in
            guard let self, recorder == nil, canStart() else { return }
            if options.hideDesktopIcons {
                desktopIcons.beginRecordingHide()
            }

            let active: ScreenRecorder
            do {
                active = try ScreenRecorder(
                    displayID: snapshot.displayID,
                    region: region,
                    screenFrame: snapshot.screenFrame,
                    visibleFrame: visible,
                    pixelSize: pixelSize,
                    options: options,
                    sourceAppName: sourceApp,
                    targetWindowID: targetWindowID
                )
            } catch {
                clearRecorder()
                onError?(L10n.t("无法初始化录制", "Couldn't Initialize Recording"), error.localizedDescription)
                return
            }

            active.onSnapshot = { [weak self] image in self?.onSnapshot?(image, sourceApp) }
            active.onAudioStateChanged = { [weak self] in self?.syncOptions() }
            active.onCancelled = { [weak self, weak active] in
                guard let self, let active, recorder === active else { return }
                clearRecorder()
            }
            active.onFinished = { [weak self, weak active] media in
                guard let self, let active, recorder === active else { return }
                clearRecorder()
                onFinished?(media)
            }
            recorder = active
            isActive = true
            isMP4 = options.format == .mp4
            syncOptions()
            previousApp?.activate()

            Task { @MainActor [weak self] in
                do {
                    try await active.start()
                    if self?.recorder === active { self?.syncOptions() }
                } catch {
                    guard let self, recorder === active else { return }
                    active.cancel()
                    onError?(L10n.t("无法开始录制", "Couldn't Start Recording"), error.localizedDescription)
                }
            }
        }
    }
}
