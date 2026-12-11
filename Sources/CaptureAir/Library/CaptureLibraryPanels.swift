import AppKit
import CaptureAirCore
import EvidenceCore

@MainActor
final class CaptureLibraryPanels {
    private let window: LibraryWindowController
    private let floating: ClipboardFloatingController
    private let monitor: ClipboardMonitor
    private let preferences: AppPreferences
    private let feedback: CaptureFeedback

    init(
        store: LibraryStore, monitor: ClipboardMonitor, preferences: AppPreferences,
        pasteboard: CapturePasteboard, editor: CaptureEditorDelivery, pins: PinManager,
        ocrPanel: OCRPanelController, feedback: CaptureFeedback,
        onActiveProjectKitChanged: @escaping (UUID?) -> Void, onProjectKitsMutated: @escaping () -> Void
    ) {
        self.monitor = monitor
        self.preferences = preferences
        self.feedback = feedback

        let viewModel = LibraryViewModel(store: store, preferences: preferences, clipboardMonitor: monitor)
        let window = LibraryWindowController(viewModel: viewModel)
        let floating = ClipboardFloatingController(store: store, preferences: preferences, monitor: monitor)
        self.window = window
        self.floating = floating

        let copyImage: (CGImage) -> Void = { try? pasteboard.copyImageToClipboard($0) }
        let copyText: (String) -> Void = { [weak feedback] text in
            do {
                try pasteboard.copyTextToClipboard(text)
            } catch {
                feedback?.showToast(error.localizedDescription)
            }
        }
        let openImage: (CGImage, CGFloat, String?) -> Void = { [weak editor] image, scale, appName in
            editor?.openEditor(document: ImageDocument(sourceImage: image, sourceScale: scale, sourceAppName: appName))
        }
        let pin: (CGImage, CGFloat) -> Void = { [weak pins] image, scale in
            pins?.addPin(image: image, scale: scale, near: NSEvent.mouseLocation)
        }

        viewModel.onCopyImage = copyImage
        viewModel.onCopyText = copyText
        viewModel.onOpenEditor = openImage
        viewModel.onPinImage = pin
        viewModel.onOpenEditableDocument = { [weak editor] doc, assetID in
            editor?.openEditor(document: doc, title: L10n.t("拾屏 · 复改标注", "Capture Air · Re-edit Annotations"), sourceAssetID: assetID)
        }
        viewModel.onRecognizeImage = { [weak ocrPanel, weak window] image, assetID in
            ocrPanel?.presentForImage(image) { text in
                if let assetID {
                    try? store.updateAssetOCR(id: assetID, text: text)
                    window?.reloadIfVisible()
                }
            }
        }
        viewModel.onSaveCollage = { [weak window, weak feedback] image in
            _ = try? store.recordImageAsset(
                image: image, kind: .collage, title: L10n.t("多图对比拼图", "Comparison Collage"), sourceApp: L10n.appName
            )
            window?.reloadIfVisible()
            feedback?.showToast(L10n.t("已生成并复制多图拼图", "Collage created and copied"))
        }
        viewModel.onOpenFloatingClipboard = { [weak floating] in floating?.toggle() }
        viewModel.onActiveProjectKitChanged = onActiveProjectKitChanged
        viewModel.onProjectKitsMutated = onProjectKitsMutated

        floating.model.onCopyImage = copyImage
        floating.model.onCopyText = pasteboard.copyTextToClipboard
        floating.model.onOpenEditor = openImage
        floating.model.onPinImage = pin
        floating.model.onRecognizeImage = { [weak ocrPanel] in ocrPanel?.presentForImage($0) }
        floating.model.onStashNote = { [weak window] title, text in
            _ = try? store.stashNote(title: title, text: text)
            window?.reloadIfVisible()
        }
        floating.model.onDataChanged = { [weak window] in window?.reloadIfVisible() }

        monitor.onUpdated = { [weak window, weak floating] in
            window?.reloadIfVisible()
            floating?.reloadIfVisible()
        }
        syncMonitoring()
    }

    func open(tab: LibraryTab?) { window.present(tab: tab) }
    func reloadLibraryIfVisible() { window.reloadIfVisible() }
    func toggleFloatingClipboard() { floating.toggle() }

    func archiveEvidenceFile(
        url: URL, displayName: String?, source: EvidenceSourceKind, sourceApp: String?,
        capturedAt: Date? = nil, captureEndedAt: Date? = nil
    ) {
        let input = EvidenceInput(
            url: url, displayName: displayName, source: source, sourceApp: sourceApp,
            capturedAt: capturedAt, captureEndedAt: captureEndedAt
        )
        if window.viewModel.evidence.archiveInputs([input]) {
            open(tab: .evidence)
        } else {
            feedback.showToast(L10n.t("存证正在处理其他任务，请稍后再试。", "Evidence is busy with another task. Try again shortly."))
        }
    }

    func archiveEvidenceImage(
        _ image: CGImage, title: String, source: EvidenceSourceKind, sourceApp: String?, capturedAt: Date? = nil
    ) {
        if window.viewModel.evidence.archiveImage(
            image, title: title, source: source, sourceApp: sourceApp, capturedAt: capturedAt
        ) {
            open(tab: .evidence)
        } else {
            feedback.showToast(L10n.t("存证正在处理其他任务，请稍后再试。", "Evidence is busy with another task. Try again shortly."))
        }
    }

    func cancelEvidenceTasksOnTerminate() {
        window.viewModel.evidence.cancelBackgroundTasksOnTerminate()
    }

    func archiveOriginalScreenshot(_ document: ImageDocument, at capturedAt: Date?, feedback: CaptureFeedback) {
        let evidence = window.viewModel.evidence
        guard evidence.automaticTimestampEnabled, document.canExportUneditedOriginal,
              let original = try? document.renderUneditedCapture() else { return }
        let title = ImageDocument.formatFilename(template: preferences.filenameTemplate, appName: document.sourceAppName)
        evidence.archiveAutomatically(.screenshot(original), title: title, sourceApp: document.sourceAppName, capturedAt: capturedAt) {
            [weak feedback] message in feedback?.showToast(message)
        }
    }

    func archiveOriginalRecording(_ media: RecordedMedia, feedback: CaptureFeedback) {
        let evidence = window.viewModel.evidence
        guard evidence.automaticTimestampEnabled, !media.isPartialRecovery else { return }
        let capture: EvidenceLibraryModel.OriginalCapture
        switch media.payload {
        case .mp4(let url, _, _, _, _, _):
            capture = .recording(url)
        case .gif(let frames, let width, let height):
            capture = .gif(frames, maxLongEdge: max(width, height))
        }
        let title = ImageDocument.formatFilename(
            template: L10n.t("拾屏录屏-{date}-{time}", "CaptureAir-Rec-{date}-{time}"), appName: media.sourceAppName
        )
        evidence.archiveAutomatically(
            capture, title: title, sourceApp: media.sourceAppName,
            capturedAt: media.capturedAt, endedAt: media.captureEndedAt
        ) { [weak feedback] message in
            feedback?.showToast(message)
        }
    }

    func syncMonitoring() {
        monitor.skipSensitiveTypes = preferences.skipSensitiveClipboard
        monitor.setEnabled(preferences.clipboardHistoryEnabled)
    }
}
