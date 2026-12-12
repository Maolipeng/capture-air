import AppKit
import CaptureAirCore
import EvidenceCore
import UniformTypeIdentifiers

@MainActor
final class CaptureOutputDelivery {
    private let preferences: AppPreferences
    private let archive: CaptureAssetArchive
    private let pasteboard: CapturePasteboard
    private let pins: PinManager
    private let ocrPanel: OCRPanelController
    private let editor: CaptureEditorDelivery
    private let aiPanel: AIPanelController
    private let superActions: SuperActionsWindowController
    private let feedback: CaptureFeedback
    private let quickOverlay: QuickOverlayController
    private let recordingStudio = RecordingStudioWindowManager()
    private let screenshotOutput = ScreenshotOutput()
    var onArchiveEvidenceImage: ((_ image: CGImage, _ title: String, _ source: EvidenceSourceKind, _ sourceApp: String?, _ capturedAt: Date?) -> Void)?
    var onArchiveEvidenceRecording: ((_ url: URL, _ isPartialRecovery: Bool, _ sourceApp: String?, _ capturedAt: Date?, _ captureEndedAt: Date?) -> Void)?

    init(
        preferences: AppPreferences, archive: CaptureAssetArchive, pasteboard: CapturePasteboard,
        pins: PinManager, ocrPanel: OCRPanelController, editor: CaptureEditorDelivery,
        aiPanel: AIPanelController, superActions: SuperActionsWindowController, feedback: CaptureFeedback
    ) {
        self.preferences = preferences
        self.archive = archive
        self.pasteboard = pasteboard
        self.pins = pins
        self.ocrPanel = ocrPanel
        self.editor = editor
        self.aiPanel = aiPanel
        self.superActions = superActions
        self.feedback = feedback
        self.quickOverlay = QuickOverlayController(preferences: preferences, feedback: feedback)
        self.editor.onPresentQuickOverlay = { [weak self] image, document, savedURL, asset, kitItem, subtitle in
            self?.presentEditorQuickOverlay(
                image: image, document: document, savedURL: savedURL,
                asset: asset, kitItem: kitItem, subtitle: subtitle
            )
        }
    }

    func handle(
        _ output: CaptureOutput, document: ImageDocument, scale: ExportScale,
        in session: CaptureSession, entry: CaptureSession.DisplayEntry,
        isCurrent: @escaping (CaptureSession) -> Bool, finish: @escaping (Bool) -> Void
    ) {
        do {
            switch output {
            case .copy:
                let rendered = try document.renderComposite(scale: scale)
                let png = try ImageDocument.pngData(rendered)
                try pasteboard.copyPNGToClipboard(png)
                finish(true)
                completeScreenshot(
                    rendered, png: png, document: document, alsoSave: preferences.copyAlsoSaves,
                    subtitle: L10n.t("已复制", "Copied")
                )

            case .quickSave:
                let rendered = try document.renderComposite(scale: preferences.saveScale)
                let png = try ImageDocument.pngData(rendered)
                let format = preferences.saveFormat
                let encoded = format == .png ? png : try ImageDocument.encode(rendered, format: format)
                if let url = try? ScreenshotOutput.save(
                    encoded, in: preferences.quickSaveDirectoryURL,
                    baseName: ImageDocument.formatFilename(template: preferences.filenameTemplate, appName: document.sourceAppName),
                    extension: format.fileExtension
                ) {
                    finish(true)
                    completeScreenshot(
                        rendered, png: png, document: document, savedURL: url,
                        subtitle: L10n.t("已保存", "Saved")
                    )
                } else {
                    entry.canvas.show(L10n.t("无法写入预设目录，请改用另存为。", "Couldn't write to the default folder. Use Save As instead."))
                }

            case .saveAs:
                let rendered = try document.renderComposite(scale: preferences.saveScale)
                showSavePanel(
                    for: try ImageDocument.pngData(rendered),
                    image: rendered,
                    document: document,
                    appName: document.sourceAppName,
                    in: session,
                    entry: entry, isCurrent: isCurrent, finish: finish
                )

            case .pin:
                let rendered = try document.renderComposite(scale: .original2x)
                let point = NSEvent.mouseLocation
                _ = archive.recordCaptureAsset(
                    rendered,
                    kind: .screenshot,
                    appName: document.sourceAppName,
                    editableDocument: document
                )
                finish(true)
                pins.addPin(image: rendered, scale: document.sourceScale, near: point)

            case .openEditor:
                let draftAssetID: UUID?
                if archive.activeKit != nil, let rendered = try? document.renderComposite(scale: .original2x) {
                    draftAssetID = archive.recordCaptureAsset(
                        rendered,
                        kind: .screenshot,
                        appName: document.sourceAppName,
                        editableDocument: document
                    ).asset?.id
                } else {
                    draftAssetID = nil
                }
                finish(false)
                editor.openEditor(document: document, sourceAssetID: draftAssetID)

            case .recognizeText:
                let clean = try document.renderForAnalysis()
                finish(false)
                ocrPanel.presentForImage(clean)

            case .sendToAI:
                let clean = try document.renderForAnalysis()
                finish(false)
                aiPanel.present(image: clean)

            case .runSuperAction:
                finish(false)
                superActions.present(with: document)

            case .copyTempPath:
                let rendered = try document.renderComposite(scale: scale)
                let png = try ImageDocument.pngData(rendered)
                let file = FileManager.default.temporaryDirectory
                    .appending(path: "capture-air-\(Int(Date().timeIntervalSince1970)).png")
                try png.write(to: file, options: .atomic)
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(file.path, forType: .string)
                finish(true)
                feedback.showToast(L10n.t("已复制临时文件路径", "Copied temporary file path"))

            case .copyMarkdown:
                let rendered = try document.renderComposite(scale: preferences.saveScale)
                if let url = editor.quickSaveImage(rendered, format: .png, appName: document.sourceAppName) {
                    let md = "![\(url.deletingPathExtension().lastPathComponent)](\(url.path))"
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(md, forType: .string)
                    finish(true)
                    feedback.showToast(L10n.t("已保存并复制 Markdown 引用", "Saved & copied Markdown link"))
                }
            }
        } catch {
            entry.canvas.show(error.localizedDescription)
        }
    }

    private func completeScreenshot(
        _ image: CGImage, png: Data, document: ImageDocument?, savedURL: URL? = nil,
        alsoSave: Bool = false, subtitle: String? = nil
    ) {
        if subtitle != nil, preferences.captureShutterSound { Self.playShutter() }
        let store = archive.libraryStore
        let kit = archive.activeKit
        let shouldArchive = preferences.historyEnabled || kit != nil
        let showOverlay = preferences.quickOverlayEnabled && subtitle != nil
        let directory = alsoSave ? preferences.quickSaveDirectoryURL : nil
        let appName = document?.sourceAppName
        let title = ImageDocument.formatFilename(template: preferences.filenameTemplate, appName: appName)

        guard shouldArchive || showOverlay || directory != nil else {
            if let subtitle { feedback.showToast("\(subtitle)（\(image.width) × \(image.height) px）") }
            return
        }

        screenshotOutput.deliver(
            image, png: png, document: document, title: title, store: store, kitID: kit?.id,
            shouldArchive: shouldArchive, savedURL: savedURL, saveDirectory: directory,
            saveFormat: preferences.saveFormat, needsDragFile: showOverlay
        ) { [weak self] result in
            guard let self else { return }
            if result.archive != nil {
                self.archive.didArchive(in: kit)
            }
            if showOverlay, let subtitle, let dragFile = result.dragFile, let document {
                self.presentQuickOverlayIfEnabled(
                    image: image, document: document, dragFile: dragFile,
                    asset: result.archive?.asset, kit: kit, kitItem: result.archive?.kitItem, subtitle: subtitle
                )
            } else if let subtitle, result.warning == nil {
                self.feedback.showToast("\(subtitle)（\(image.width) × \(image.height) px）")
            }
            if let warning = result.warning { self.feedback.showToast(warning) }
        }
    }

    private static let shutterSound: NSSound? = NSSound(
        contentsOfFile: "/System/Library/Components/CoreAudio.component/Contents/SharedSupport/SystemSounds/system/Screen Capture.aif",
        byReference: true
    )

    private static func playShutter() {
        shutterSound?.stop()
        shutterSound?.play()
    }

    private func presentEditorQuickOverlay(
        image: CGImage,
        document: ImageDocument,
        savedURL: URL?,
        asset: LibraryAsset?,
        kitItem: ProjectKitItem?,
        subtitle: String
    ) {
        let dragFile: QuickOverlayDragFile? = {
            guard preferences.quickOverlayEnabled else { return nil }
            if let savedURL { return QuickOverlayDragFile(url: savedURL) }
            if let asset, let store = archive.libraryStore {
                let url = store.assetURL(for: asset)
                if FileManager.default.fileExists(atPath: url.path) {
                    return QuickOverlayDragFile(url: url)
                }
            }
            guard let png = try? ImageDocument.pngData(image) else { return nil }
            let base = ImageDocument.formatFilename(template: preferences.filenameTemplate, appName: document.sourceAppName)
            guard let url = try? ScreenshotOutput.save(png, in: FileManager.default.temporaryDirectory, baseName: base, extension: "png")
            else { return nil }
            return QuickOverlayDragFile(url: url, ownsFile: true)
        }()
        if let savedURL {
            feedback.showToast(L10n.t("已保存 · \(savedURL.lastPathComponent)", "Saved · \(savedURL.lastPathComponent)"),
                               revealURL: savedURL)
        }
        guard let dragFile else {
            if savedURL != nil { return }
            feedback.showToast(L10n.t("\(subtitle)（\(image.width) × \(image.height) px）", "\(subtitle) (\(image.width) × \(image.height) px)"))
            return
        }
        presentQuickOverlayIfEnabled(
            image: image, document: document, dragFile: dragFile,
            asset: asset, kit: archive.activeKit, kitItem: kitItem,
            subtitle: subtitle
        )
    }

    private func presentQuickOverlayIfEnabled(
        image: CGImage,
        document: ImageDocument,
        dragFile: QuickOverlayDragFile,
        asset: LibraryAsset?,
        kit: ProjectKit?,
        kitItem: ProjectKitItem? = nil,
        subtitle: String
    ) {
        guard preferences.quickOverlayEnabled else {
            feedback.showToast(L10n.t("\(subtitle)（\(image.width) × \(image.height) px）", "\(subtitle) (\(image.width) × \(image.height) px)"))
            return
        }
        let kitContext: QuickOverlayKitContext? = {
            guard let kit, let kitItem, let store = archive.libraryStore else { return nil }
            let position = max(1, kitItem.sortOrder)
            return QuickOverlayKitContext(
                kitName: kit.name,
                position: position,
                onSaveLabel: { [weak self] newLabel in
                    try? store.updateProjectKitItem(id: kitItem.id, label: newLabel, note: kitItem.note)
                    self?.archive.onArchiveChanged()
                    var updatedItem = kitItem
                    updatedItem.label = newLabel
                    return ProjectKitExporter.formatFilename(kit: kit, item: updatedItem, position: position)
                }
            )
        }()

        quickOverlay.present(
            image: image,
            dragFile: dragFile,
            subtitle: L10n.t("\(subtitle) · 拖动可发送", "\(subtitle) · Drag to share"),
            kitContext: kitContext,
            onEdit: { [weak self] in self?.editor.openEditor(document: document, sourceAssetID: asset?.id) },
            onPin: { [weak self] in self?.pins.addPin(image: image, scale: document.sourceScale, near: NSEvent.mouseLocation) },
            onStash: { [weak self] in
                guard let self, let store = self.archive.libraryStore else { return }
                let targetAsset = asset ?? (try? store.recordImageAsset(
                    image: image, kind: .screenshot,
                    title: ImageDocument.formatFilename(template: self.preferences.filenameTemplate, appName: document.sourceAppName),
                    sourceApp: document.sourceAppName
                ))
                if let targetAsset {
                    _ = try? store.stashAsset(targetAsset)
                    self.archive.onArchiveChanged()
                    self.feedback.showToast(L10n.t("已收纳到晾衣架", "Added to Stash"))
                }
            },
            onCopy: { [weak self] in
                guard let self else { return }
                if let png = try? ImageDocument.pngData(image), (try? self.pasteboard.copyPNGToClipboard(png)) != nil {
                    self.feedback.showToast(L10n.t("已复制", "Copied"))
                }
            },
            onSave: { [weak self] in
                guard let self else { return }
                let format = self.preferences.saveFormat
                guard let data = try? ImageDocument.encode(image, format: format),
                      let url = try? ScreenshotOutput.save(
                        data, in: self.preferences.quickSaveDirectoryURL,
                        baseName: ImageDocument.formatFilename(template: self.preferences.filenameTemplate, appName: document.sourceAppName),
                        extension: format.fileExtension
                      ) else {
                    self.feedback.showToast(L10n.t("保存失败", "Save failed"))
                    return
                }
                self.feedback.showToast(L10n.t("已保存到 \(url.lastPathComponent)", "Saved to \(url.lastPathComponent)"))
            },
            onOCR: { [weak self] in
                self?.ocrPanel.presentForImage(image) { text in
                    if let asset, let store = self?.archive.libraryStore {
                        try? store.updateAssetOCR(id: asset.id, text: text)
                        self?.archive.onArchiveChanged()
                    }
                }
            },
            onEvidence: { [weak self] in
                guard let self else { return }
                let source = document.evidenceCompositeSourceKind
                var archiveImage = image
                if source == .uneditedCapture {
                    guard let original = try? document.renderUneditedCapture() else {
                        self.feedback.showToast(L10n.t("无法提取未编辑原图", "Unable to render unedited original"))
                        return
                    }
                    archiveImage = original
                }
                let title = ImageDocument.formatFilename(template: self.preferences.filenameTemplate, appName: document.sourceAppName)
                self.onArchiveEvidenceImage?(archiveImage, title, source, document.sourceAppName, document.capturedAt)
            }
        )
    }

    private func showSavePanel(for png: Data, image: CGImage, document: ImageDocument? = nil, appName: String?, in session: CaptureSession, entry: CaptureSession.DisplayEntry,
        isCurrent: @escaping (CaptureSession) -> Bool, finish: @escaping (Bool) -> Void
    ) {
        guard session.savePanel == nil else { return }
        let panel = NSSavePanel()
        panel.title = L10n.t("保存截图", "Save Screenshot")
        let defaultFormat = preferences.saveFormat
        panel.nameFieldStringValue = ImageDocument.formatFilename(template: preferences.filenameTemplate, appName: appName)
            + "." + defaultFormat.fileExtension
        panel.allowedContentTypes = [defaultFormat.contentType]
            + ExportFormat.allCases.filter { $0 != defaultFormat }.map(\.contentType)
        panel.isExtensionHidden = false
        panel.canCreateDirectories = true
        session.savePanel = panel
        session.orderOutAll()
        AirTheme.presentDialog(panel) { [weak self, weak session] result in
            guard let self, let session, isCurrent(session) else { return }
            defer { session.savePanel = nil }

            if result == .OK, let url = panel.url {
                do {
                    let chosen = ExportFormat(fileExtension: url.pathExtension) ?? defaultFormat
                    let data = chosen == .png ? png : try ImageDocument.encode(image, format: chosen)
                    try data.write(to: url, options: .atomic)
                    session.savePanel = nil
                    finish(true)
                    self.completeScreenshot(image, png: png, document: document, savedURL: url)
                    self.feedback.showToast(L10n.t("已保存到 \(url.lastPathComponent)", "Saved to \(url.lastPathComponent)"))
                    return
                } catch {
                    entry.canvas.show(L10n.t("保存失败。\(error.localizedDescription)", "Save failed. \(error.localizedDescription)"))
                }
            }
            session.present()
        }
    }

    func flushScreenshotArchive() {
        screenshotOutput.flush()
    }

    func presentRecording(_ media: RecordedMedia) {
        var trackedVideoAssetID = archive.autoCollectRecordedMediaIntoActiveKit(media)
        recordingStudio.open(
            media: media,
            onSaveToLibrary: { [weak archive] url, width, height, duration, thumbnail, sourceApp in
                if let assetID = archive?.saveStudioRecording(
                    sourceURL: url, width: width, height: height, duration: duration, thumbnail: thumbnail,
                    sourceApp: sourceApp, replacingKitAssetID: trackedVideoAssetID
                ) {
                    trackedVideoAssetID = assetID
                }
            },
            onArchiveEvidence: { [weak self] url, isPartialRecovery, sourceApp, capturedAt, captureEndedAt in
                self?.onArchiveEvidenceRecording?(url, isPartialRecovery, sourceApp, capturedAt, captureEndedAt)
            }
        )
    }
}
