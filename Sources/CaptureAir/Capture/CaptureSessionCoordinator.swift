import AppKit
import CaptureAirCore

@MainActor
final class CaptureSessionCoordinator {
    struct Actions {
        let currentSession: () -> CaptureSession?
        let finish: (Bool) -> Void
        let setMirrorActive: (Bool) -> Void
        let startWhiteboardOnScreen: (CGRect) -> Void
        let startDelayedRegion3s: () -> Void
        let openLibrary: () -> Void
        let showSettings: () -> Void
        let archiveOriginal: (ImageDocument, Date?) -> Void
    }

    private let preferences: AppPreferences
    private let pasteboard: CapturePasteboard
    private let archive: CaptureAssetArchive
    private let editor: CaptureEditorDelivery
    private let delivery: CaptureOutputDelivery
    private let recording: RecordingCaptureWorkflow
    private let scrolling: ScrollingCaptureWorkflow
    private let ocrPanel: OCRPanelController
    private let liveMirror: LiveMirrorSession
    private let feedback: CaptureFeedback
    private let actions: Actions
    private var silentOCRRequest: UUID?

    init(
        preferences: AppPreferences,
        pasteboard: CapturePasteboard,
        archive: CaptureAssetArchive,
        editor: CaptureEditorDelivery,
        delivery: CaptureOutputDelivery,
        recording: RecordingCaptureWorkflow,
        scrolling: ScrollingCaptureWorkflow,
        ocrPanel: OCRPanelController,
        liveMirror: LiveMirrorSession,
        feedback: CaptureFeedback,
        actions: Actions
    ) {
        self.preferences = preferences
        self.pasteboard = pasteboard
        self.archive = archive
        self.editor = editor
        self.delivery = delivery
        self.recording = recording
        self.scrolling = scrolling
        self.ocrPanel = ocrPanel
        self.liveMirror = liveMirror
        self.feedback = feedback
        self.actions = actions
    }

    func connect(_ session: CaptureSession) {
        session.onCrossDisplaySelection = { [weak self, weak session] globalRect, isOCR, isSilentOCR in
            guard let self, let session, self.actions.currentSession() === session else { return false }
            self.completeCrossScreenCapture(globalRect: globalRect, isOCR: isOCR, isSilentOCR: isSilentOCR, in: session)
            return true
        }
        for entry in session.entries {
            let canvas = entry.canvas
            let snapshot = entry.snapshot
            canvas.handlers = makeHandlers(for: session, entry: entry, snapshot: snapshot)
            canvas.toolbarState.color = preferences.preferredColor(for: canvas.toolbarState.tool)
            canvas.windowShadow = preferences.windowCaptureShadow
            canvas.windowClickOutputs = preferences.windowClickToOutput
            canvas.showCrosshairGuides = preferences.captureCrosshairGuides
        }
    }

    func completeScroll() {
        guard let current = actions.currentSession() else { return }
        let appName = current.previousApp?.localizedName
        let appVersion = current.previousApp?.bundleURL
            .flatMap { Bundle(url: $0)?.infoDictionary?["CFBundleShortVersionString"] as? String }
        scrolling.complete { [weak self, weak current] image, scale, didSuppressOverlays in
            guard let self, let current, self.actions.currentSession() === current else { return }
            self.actions.finish(false)
            let doc = ImageDocument(
                sourceImage: image, sourceScale: scale,
                sourceAppName: appName, sourceAppVersion: appVersion,
                capturedAt: .now,
                provenance: .stitchedScroll,
                hasPixelMutation: didSuppressOverlays
            )
            let recorded = self.archive.recordCaptureAsset(image, kind: .scrolling, appName: appName)
            self.editor.openEditor(
                document: doc,
                title: L10n.t("拾屏 · 滚动长截图（\(image.width) × \(image.height) px）", "Capture Air · Scrolling Capture (\(image.width) × \(image.height) px)"),
                sourceAssetID: recorded.asset?.id
            )
        }
    }

    private func makeHandlers(
        for session: CaptureSession,
        entry: CaptureSession.DisplayEntry,
        snapshot: ScreenCapture.Snapshot
    ) -> CaptureCanvasHandlers {
        let canvas = entry.canvas
        return CaptureCanvasHandlers(
            onCancel: { [weak self, weak session] in
                guard let self, let session, self.actions.currentSession() === session else { return }
                self.actions.finish(true)
            },
            onOutput: { [weak self, weak session, weak entry] output, document, scale, region in
                guard let self, let session, let entry, self.actions.currentSession() === session else { return }
                if let region {
                    let key = snapshot.displayUUID ?? "\(snapshot.displayID)"
                    self.preferences.recordSelection(region, for: key)
                }
                self.delivery.handle(
                    output, document: document, scale: scale, in: session, entry: entry,
                    isCurrent: { [weak self] in self?.actions.currentSession() === $0 },
                    finish: { [weak self] restorePreviousApp in
                        guard let self else { return }
                        if output.archivesOriginalForEvidence {
                            self.actions.archiveOriginal(document, document.capturedAt)
                        }
                        self.actions.finish(restorePreviousApp)
                    }
                )
            },
            onWindow: { [weak self, weak session, weak canvas] target in
                Task { @MainActor in
                    guard let self, let session, let canvas, self.actions.currentSession() === session else { return }
                    do {
                        let image = try await ScreenCapture.captureWindow(target, includeCursor: snapshot.includesCursor)
                        guard self.actions.currentSession() === session else { return }
                        canvas.showWindow(image, at: target, capturedAt: .now)
                    } catch {
                        guard self.actions.currentSession() === session else { return }
                        canvas.windowFailed(L10n.t("该窗口暂时无法截取，请选择其他窗口。", "Couldn't capture this window. Please choose another."))
                    }
                }
            },
            onScrollRegion: { [weak self, weak session, weak entry] region in
                guard let self, let session, let entry, self.actions.currentSession() === session else { return }
                self.scrolling.start(
                    in: session, entry: entry, region: region,
                    onFinish: { [weak self] in self?.completeScroll() },
                    onCancel: { [weak self] in self?.actions.finish(true) }
                )
            },
            onRecordRegion: { [weak self, weak session] region, format in
                guard let self, let session, self.actions.currentSession() === session else { return }
                let previousApp = session.previousApp
                let key = ScreenCapture.displayUUID(for: snapshot.displayID) ?? "\(snapshot.displayID)"
                self.preferences.recordSelection(region, for: key)
                self.actions.finish(false)
                self.recording.presentRegionSetup(snapshot: snapshot, region: region, format: format, previousApp: previousApp)
            },
            onRecordWindow: { [weak self, weak session] target, format in
                guard let self, let session, self.actions.currentSession() === session else { return }
                let previousApp = session.previousApp
                self.actions.finish(false)
                self.recording.presentWindowSetup(snapshot: snapshot, target: target, format: format, previousApp: previousApp)
            },
            onMirrorRegion: { [weak self, weak session] region in
                guard let self, let session, self.actions.currentSession() === session else { return }
                let scaleX = CGFloat(snapshot.image.width) / snapshot.screenFrame.width
                let scaleY = CGFloat(snapshot.image.height) / snapshot.screenFrame.height
                let pixelSize = CGSize(width: (region.width * scaleX).rounded(), height: (region.height * scaleY).rounded())
                self.actions.finish(false)
                self.actions.setMirrorActive(true)
                Task { @MainActor [weak self] in
                    do {
                        try await self?.liveMirror.startRegion(displayID: snapshot.displayID, region: region, pixelSize: pixelSize)
                    } catch {
                        self?.actions.setMirrorActive(false)
                        CaptureFeedback.showAlert(L10n.t("无法开启实时镜像", "Couldn't Start Live Mirror"), error.localizedDescription)
                    }
                }
            },
            onMirrorWindow: { [weak self, weak session] target in
                guard let self, let session, self.actions.currentSession() === session else { return }
                self.actions.finish(false)
                self.actions.setMirrorActive(true)
                Task { @MainActor [weak self] in
                    do {
                        try await self?.liveMirror.startWindow(target)
                    } catch {
                        self?.actions.setMirrorActive(false)
                        CaptureFeedback.showAlert(L10n.t("无法开启窗口镜像", "Couldn't Start Window Mirror"), error.localizedDescription)
                    }
                }
            },
            onColorPicked: { [weak self] color, format in
                guard let self else { return }
                self.preferences.colorFormat = format
                let value = format == .hex ? color.hexString : color.rgbString
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(value, forType: .string)
                self.actions.finish(true)
                self.feedback.showToast(L10n.t("已复制颜色 \(value)", "Copied color \(value)"))
            },
            onMeasureCopied: { [weak self] text in
                guard let self else { return }
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(text, forType: .string)
                self.actions.finish(true)
                self.feedback.showToast(L10n.t("已复制测量结果：\(text)", "Copied measurement: \(text)"))
            },
            onStartWhiteboard: { [weak self, weak session] in
                guard let self, let session, self.actions.currentSession() === session else { return }
                let screenFrame = snapshot.screenFrame
                self.actions.finish(true)
                self.actions.startWhiteboardOnScreen(screenFrame)
            },
            onStartDelayRegion3s: { [weak self, weak session] in
                guard let self, let session, self.actions.currentSession() === session else { return }
                self.actions.finish(true)
                self.actions.startDelayedRegion3s()
            },
            onSilentOCRRegion: { [weak self, weak session] document in
                guard let self, let session, self.actions.currentSession() === session else { return }
                self.actions.finish(true)
                guard let clean = try? document.renderForAnalysis() else { return }
                self.runSilentOCR(on: clean, isCrossDisplay: false)
            },
            onOpenLibrary: { [weak self, weak session] in
                guard let self, let session, self.actions.currentSession() === session else { return }
                self.actions.finish(false)
                self.actions.openLibrary()
            },
            onOpenSettings: { [weak self, weak session] in
                guard let self, let session, self.actions.currentSession() === session else { return }
                self.actions.finish(false)
                self.actions.showSettings()
            },
            onModeDockOriginRatioChanged: { [weak self] ratio in
                guard let self, self.preferences.captureModeDockRememberDrag else { return }
                self.preferences.captureModeDockCustomOriginRatio = ratio
            },
            resolveToolColor: { [weak self] tool in
                self?.preferences.preferredColor(for: tool) ?? tool.defaultColor
            },
            onToolColorChanged: { [weak self] tool, color in
                self?.preferences.setPreferredColor(color, for: tool)
            }
        )
    }

    private func completeCrossScreenCapture(globalRect: CGRect, isOCR: Bool, isSilentOCR: Bool, in session: CaptureSession) {
        let slices = session.entries.map {
            MultiDisplayCompositor.DisplaySlice(
                screenFrame: $0.snapshot.screenFrame,
                scaleFactor: $0.snapshot.scaleFactor,
                image: $0.snapshot.image
            )
        }
        guard let composed = try? MultiDisplayCompositor.compose(displays: slices, globalSelection: globalRect) else {
            session.canvas.show(L10n.t("跨屏区域未能拼接，请重新拖选。", "Couldn't stitch cross-display area. Please drag again."))
            return
        }

        let appName = session.previousApp?.localizedName
        let appVersion = session.previousApp?.bundleURL
            .flatMap { Bundle(url: $0)?.infoDictionary?["CFBundleShortVersionString"] as? String }

        if isSilentOCR {
            actions.finish(true)
            runSilentOCR(on: composed.image, isCrossDisplay: true)
            return
        }

        if isOCR {
            actions.finish(false)
            ocrPanel.presentForImage(composed.image)
            return
        }

        let doc = ImageDocument(
            sourceImage: composed.image,
            sourceScale: composed.scaleFactor,
            sourceAppName: appName,
            sourceAppVersion: appVersion,
            capturedAt: .now,
            provenance: .crossDisplayStitch
        )
        let copiedToClipboard: Bool
        do {
            try pasteboard.copyImageToClipboard(composed.image)
            copiedToClipboard = true
        } catch {
            copiedToClipboard = false
        }
        let recorded = archive.recordCaptureAsset(composed.image, kind: .screenshot, appName: appName)
        actions.finish(false)
        editor.openEditor(
            document: doc,
            title: L10n.t("拾屏 · 跨屏拼接（\(composed.displayCount) 屏 · \(composed.image.width) × \(composed.image.height) px）", "Capture Air · Cross-Display (\(composed.displayCount) displays · \(composed.image.width) × \(composed.image.height) px)"),
            sourceAssetID: recorded.asset?.id
        )
        feedback.showToast(
            copiedToClipboard
                ? L10n.t("已跨 \(composed.displayCount) 屏拼接并复制 · 已在编辑器打开", "Stitched \(composed.displayCount) displays, copied & opened in Editor")
                : L10n.t("跨屏截图已在编辑器打开 · 无法写入剪贴板", "Cross-display capture opened in Editor · Clipboard write failed")
        )
    }

    private func runSilentOCR(on image: CGImage, isCrossDisplay: Bool) {
        let request = UUID()
        silentOCRRequest = request
        let clipboardVersion = pasteboard.changeCount
        feedback.showToast(
            isCrossDisplay
                ? L10n.t("正在跨屏静默识别文字…", "Recognizing text across displays…")
                : L10n.t("正在识别文字…", "Recognizing text…")
        )
        Task { @MainActor [weak self] in
            let result = await Task.detached(priority: .userInitiated) {
                Result { try VisionService.analyze(image).formattedText(mode: .standard) }
            }.value
            guard let self, self.silentOCRRequest == request else { return }
            self.silentOCRRequest = nil
            do {
                let trimmed = try result.get().trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else {
                    self.feedback.showToast(
                        isCrossDisplay
                            ? L10n.t("跨屏选区内未识别到文字", "No text found in cross-display selection")
                            : L10n.t("选区内未识别到文字", "No text found in selection")
                    )
                    return
                }
                guard self.pasteboard.changeCount == clipboardVersion else {
                    self.feedback.showToast(L10n.t("识别完成，已保留剪贴板中的新内容", "Text recognized. Newer clipboard content was kept."))
                    return
                }
                try self.pasteboard.copyTextToClipboard(trimmed)
                self.feedback.showToast(
                    isCrossDisplay
                        ? L10n.t("已跨屏静默识别并复制 \(trimmed.count) 字", "Copied \(trimmed.count) characters across displays")
                        : L10n.t("已静默识别并复制 \(trimmed.count) 字", "Copied \(trimmed.count) characters via Silent OCR")
                )
            } catch {
                self.feedback.showToast(L10n.t("静默 OCR 失败：\(error.localizedDescription)", "Silent OCR failed: \(error.localizedDescription)"))
            }
        }
    }
}
