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
    private let pendingStore = PendingScreenshotStore(root: LibraryStore.defaultRootDirectory()
        .appending(path: "pending-screenshot-saves", directoryHint: .isDirectory))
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
        self.editor.onPresentQuickOverlay = { [weak self] image, document, savedURL, asset, kitItem, _ in
            self?.presentEditorQuickOverlay(
                image: image, document: document, savedURL: savedURL, asset: asset, kitItem: kitItem
            )
        }
    }

    func restorePendingSaves() {
        Task { [weak self, pendingStore] in
            let recovered = await pendingStore.restore()
            guard let self else { return }
            feedback.restorePendingReceipts(recovered.map { recoveredReceipt($0.entry, preview: $0.preview) })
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
                // Export uses the frozen document. Hide every display before encoding.
                session.orderOutAll()
                let rendered = try document.renderComposite(scale: scale)
                let png = try ImageDocument.pngData(rendered)
                try pasteboard.copyPNGToClipboard(png)
                finish(true)
                completeScreenshot(
                    rendered, png: png, document: document, copied: true, alsoSave: preferences.copyAlsoSaves
                )

            case .quickSave:
                let rendered = try document.renderComposite(scale: preferences.saveScale)
                let png = try ImageDocument.pngData(rendered)
                finish(true)
                completeScreenshot(rendered, png: png, document: document, alsoSave: true)

            case .saveAs:
                let rendered = try document.renderComposite(scale: preferences.saveScale)
                showSavePanel(
                    for: try ImageDocument.pngData(rendered),
                    image: rendered,
                    document: document,
                    appName: document.sourceAppName,
                    in: session,
                    isCurrent: isCurrent, finish: finish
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
            guard isCurrent(session) else { return }
            if output == .copy { session.present(focusing: entry) }
            entry.canvas.show(error.localizedDescription)
        }
    }

    private func completeScreenshot(
        _ image: CGImage, png: Data, document: ImageDocument?, copied: Bool = false, savedURL: URL? = nil,
        alsoSave: Bool = false, allowQuickOverlay: Bool = true
    ) {
        if allowQuickOverlay, preferences.captureShutterSound { Self.playShutter() }
        let kit = archive.activeKit
        let shouldArchive = preferences.historyEnabled || kit != nil
        let showOverlay = preferences.quickOverlayEnabled && allowQuickOverlay
        let directory = alsoSave ? preferences.quickSaveDirectoryURL : nil
        let title = ImageDocument.formatFilename(template: preferences.filenameTemplate, appName: document?.sourceAppName)
        let format = preferences.saveFormat

        screenshotOutput.deliver(
            image, png: png, document: document, title: title, store: archive.libraryStore, kitID: kit?.id,
            shouldArchive: shouldArchive, savedURL: savedURL, saveDirectory: directory,
            saveFormat: format, needsDragFile: showOverlay
        ) { [weak self] result in
            guard let self else { return }
            if result.archive != nil {
                self.archive.didArchive(in: kit)
            }
            Task {
                let receipt = await self.showReceipt(image, png: png, copied: copied, archived: result.archive != nil,
                                                     savedURL: result.savedURL, saveError: result.saveError, archiveError: result.archiveError,
                                                     warning: result.archive?.warning, format: format, filename: title)
                if showOverlay, let dragFile = result.dragFile, let document {
                    self.presentQuickOverlayIfEnabled(
                        image: image, document: document, dragFile: dragFile,
                        asset: result.archive?.asset, kit: kit, kitItem: result.archive?.kitItem,
                        subtitle: receipt.dimensions, savedURL: result.savedURL,
                        pendingReceipt: receipt.canRetry ? receipt : nil
                    )
                }
            }
        }
    }

    @discardableResult
    private func showReceipt(
        _ image: CGImage, png: Data? = nil, copied: Bool = false, archived: Bool = false,
        savedURL: URL? = nil, saveError: String? = nil, archiveError: String? = nil, warning: String? = nil,
        format: ExportFormat = .png, filename: String = "", preferredDestination: URL? = nil
    ) async -> CaptureDeliveryReceipt {
        let receipt: CaptureDeliveryReceipt
        if let saveError {
            let entry = PendingScreenshotStore.Entry(filename: filename, format: format, width: image.width,
                                                     height: image.height, copied: copied, archived: archived,
                                                     archiveError: archiveError, warning: warning, saveError: saveError,
                                                     preferredDestination: preferredDestination)
            do {
                try await pendingStore.retain(entry, image: image, png: png)
                receipt = recoveredReceipt(entry, preview: image)
            } catch {
                let recoveryWarning = L10n.t("无法写入恢复文件。请在退出拾屏前重试或另存。",
                                              "Recovery storage is unavailable. Retry or save elsewhere before quitting.")
                receipt = CaptureDeliveryReceipt(
                    dimensions: "\(image.width) × \(image.height) px", copied: copied, archived: archived,
                    saveError: saveError, archiveError: archiveError,
                    warning: [warning, recoveryWarning].compactMap { $0 }.joined(separator: "\n"),
                    format: format, filename: filename, preview: image, retry: { [weak self] chosenURL in
                    guard let self else { throw CancellationError() }
                    return try await Self.saveScreenshot(image, png: png, format: format, filename: filename,
                                                         folder: preferences.quickSaveDirectoryURL,
                                                         chosenURL: chosenURL ?? preferredDestination)
                })
            }
        } else {
            receipt = CaptureDeliveryReceipt(dimensions: "\(image.width) × \(image.height) px", copied: copied, archived: archived,
                                             savedURL: savedURL, archiveError: archiveError, warning: warning)
        }
        feedback.showCaptureReceipt(receipt)
        return receipt
    }

    private func recoveredReceipt(_ entry: PendingScreenshotStore.Entry, preview: CGImage?) -> CaptureDeliveryReceipt {
        CaptureDeliveryReceipt(
            id: entry.id, dimensions: "\(entry.width) × \(entry.height) px", copied: entry.copied, archived: entry.archived,
            saveError: entry.saveError, archiveError: entry.archiveError, warning: entry.warning, format: entry.format,
            filename: entry.filename, preview: preview, discard: { [pendingStore] in try await pendingStore.discard(entry.id) },
            retry: { [weak self] chosenURL in
                guard let self else { throw CancellationError() }
                return try await pendingStore.save(entry.id, in: preferences.quickSaveDirectoryURL, alternate: chosenURL)
            }
        )
    }

    func screenParametersDidChange() { quickOverlay.screenParametersDidChange() }

    private static func saveScreenshot(
        _ image: CGImage, png: Data? = nil, format: ExportFormat, filename: String, folder: URL, chosenURL: URL? = nil
    ) async throws -> URL {
        try await ExportJob.work {
            let bytes = try (format == .png ? png : nil) ?? ImageDocument.encode(image, format: format)
            if let chosenURL {
                try MediaExportFile.write(bytes, to: chosenURL)
                return chosenURL
            }
            return try ScreenshotOutput.save(bytes, in: folder, baseName: filename, extension: format.fileExtension)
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
        kitItem: ProjectKitItem?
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
        feedback.showCaptureReceipt(CaptureDeliveryReceipt(dimensions: "\(image.width) × \(image.height) px",
                                                           copied: savedURL == nil, archived: asset != nil, savedURL: savedURL))
        guard let dragFile else { return }
        presentQuickOverlayIfEnabled(
            image: image, document: document, dragFile: dragFile,
            asset: asset, kit: archive.activeKit, kitItem: kitItem,
            subtitle: "\(image.width) × \(image.height) px", savedURL: savedURL
        )
    }

    private func presentQuickOverlayIfEnabled(
        image: CGImage,
        document: ImageDocument,
        dragFile: QuickOverlayDragFile,
        asset: LibraryAsset?,
        kit: ProjectKit?,
        kitItem: ProjectKitItem? = nil,
        subtitle: String,
        savedURL: URL?,
        pendingReceipt: CaptureDeliveryReceipt? = nil
    ) {
        guard preferences.quickOverlayEnabled else { return }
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

        var recordedAsset = asset
        quickOverlay.present(
            image: image,
            dragFile: dragFile,
            subtitle: subtitle,
            kitContext: kitContext,
            pendingReceipt: pendingReceipt,
            onEdit: { [weak self] in self?.editor.openEditor(document: document, sourceAssetID: asset?.id) },
            onPin: { [weak self] in self?.pins.addPin(image: image, scale: document.sourceScale, near: NSEvent.mouseLocation) },
            onStash: { [weak self] in
                guard let self else { return false }
                guard let store = self.archive.libraryStore else {
                    self.feedback.showToast(L10n.t("资料库不可用，请稍后重试", "Library unavailable. Try again later."))
                    return false
                }
                do {
                    let target = try recordedAsset ?? store.recordImageAsset(
                        image: image, kind: .screenshot,
                        title: ImageDocument.formatFilename(template: self.preferences.filenameTemplate, appName: document.sourceAppName),
                        sourceApp: document.sourceAppName
                    )
                    recordedAsset = target
                    _ = try store.stashAsset(target)
                    self.archive.onArchiveChanged()
                    self.feedback.showToast(L10n.t("已收纳到晾衣架", "Added to Stash"))
                    return true
                } catch {
                    self.feedback.showToast(L10n.t("收纳失败，已保留缩略图", "Couldn't stash. Thumbnail kept."))
                    return false
                }
            },
            onCopy: { [weak self] in
                guard let self else { return false }
                do {
                    try self.pasteboard.copyImageToClipboard(image)
                    self.feedback.showCaptureReceipt(CaptureDeliveryReceipt(dimensions: subtitle, copied: true,
                        archived: recordedAsset != nil, savedURL: pendingReceipt?.savedURL ?? savedURL))
                    return true
                } catch {
                    self.feedback.showToast(L10n.t("复制失败，已保留缩略图", "Couldn't copy. Thumbnail kept."))
                    return false
                }
            },
            onSave: { [weak self] in
                guard let self else { return }
                let format = self.preferences.saveFormat
                let title = ImageDocument.formatFilename(template: self.preferences.filenameTemplate, appName: document.sourceAppName)
                let folder = self.preferences.quickSaveDirectoryURL
                Task { [weak self] in
                    do {
                        let url = try await Self.saveScreenshot(image, format: format, filename: title, folder: folder)
                        await self?.showReceipt(image, archived: asset != nil, savedURL: url)
                    } catch {
                        await self?.showReceipt(image, archived: asset != nil, saveError: MediaExportFile.failureMessage(error),
                                                format: format, filename: title)
                    }
                }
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

    private func showSavePanel(for png: Data, image: CGImage, document: ImageDocument? = nil, appName: String?, in session: CaptureSession,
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
                let chosen = ExportFormat(fileExtension: url.pathExtension) ?? defaultFormat
                do {
                    let data = chosen == .png ? png : try ImageDocument.encode(image, format: chosen)
                    try MediaExportFile.write(data, to: url)
                    session.savePanel = nil
                    finish(true)
                    self.completeScreenshot(image, png: png, document: document, savedURL: url, allowQuickOverlay: false)
                    return
                } catch {
                    let reason = MediaExportFile.failureMessage(error)
                    session.savePanel = nil
                    finish(true)
                    Task {
                        await self.showReceipt(image, png: png, saveError: reason, format: chosen,
                                               filename: url.deletingPathExtension().lastPathComponent,
                                               preferredDestination: url)
                    }
                    return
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
            },
            onDidDeliver: { [weak self] action in
                guard let self, self.preferences.closeEditorAfterCopyOrSave else { return false }
                switch action {
                case .copiedVideo(let url, let thumbnail, let duration):
                    self.feedback.showToast(L10n.t("已复制视频，可用 ⌘V 粘贴", "Video copied. Paste with ⌘V."))
                    self.presentRecordingQuickOverlay(media: media, fileURL: url, thumbnail: thumbnail, kind: .video,
                                                      subtitle: "MP4 · \(MediaExporter.formatShortTime(duration))")
                case .exportedVideo(let url, let thumbnail, let duration):
                    self.feedback.showToast(L10n.t("已导出：\(url.lastPathComponent)", "Exported: \(url.lastPathComponent)"), revealURL: url)
                    self.presentRecordingQuickOverlay(media: media, fileURL: url, thumbnail: thumbnail, kind: .video,
                                                      subtitle: "MP4 · \(MediaExporter.formatShortTime(duration))")
                case .copiedGIF(let url, let thumbnail, let sizeLabel):
                    self.feedback.showToast(L10n.t("已复制 GIF（\(sizeLabel)），可用 ⌘V 粘贴", "Copied GIF (\(sizeLabel)). Paste with ⌘V."))
                    self.presentRecordingQuickOverlay(media: media, fileURL: url, thumbnail: thumbnail, kind: .gif,
                                                      subtitle: "GIF · \(sizeLabel)")
                case .exportedGIF(let url, let thumbnail, let sizeLabel):
                    self.feedback.showToast(L10n.t("已导出 \(url.lastPathComponent)（\(sizeLabel)）", "Exported \(url.lastPathComponent) (\(sizeLabel))"), revealURL: url)
                    self.presentRecordingQuickOverlay(media: media, fileURL: url, thumbnail: thumbnail, kind: .gif,
                                                      subtitle: "GIF · \(sizeLabel)")
                }
                return true
            }
        )
    }

    private func presentRecordingQuickOverlay(
        media: RecordedMedia,
        fileURL: URL,
        thumbnail: CGImage?,
        kind: QuickOverlayMediaKind,
        subtitle: String
    ) {
        guard preferences.quickOverlayEnabled, let image = thumbnail ?? media.thumbnail else { return }
        let evidenceHandler: (() -> Void)? = {
            guard !AppEdition.isLite, case .mp4(let sourceURL, _, _, _, _, _) = media.payload else { return nil }
            return { [weak self] in
                self?.onArchiveEvidenceRecording?(sourceURL, media.isPartialRecovery, media.sourceAppName, media.capturedAt, media.captureEndedAt)
            }
        }()
        quickOverlay.present(
            mediaKind: kind,
            image: image,
            dragFile: QuickOverlayDragFile(url: fileURL, ownsFile: false),
            subtitle: subtitle,
            onEdit: { [weak self] in self?.presentRecording(media) },
            onCopy: { [weak self] in
                guard let self else { return false }
                let pb = NSPasteboard.general
                pb.clearContents()
                switch kind {
                case .video:
                    guard pb.writeObjects([fileURL as NSURL]) else {
                        self.feedback.showToast(L10n.t("复制失败，已保留缩略图", "Couldn't copy. Thumbnail kept."))
                        return false
                    }
                    pb.setData(Data([1]), forType: ClipboardMonitor.internalMarkerType)
                    self.feedback.showToast(L10n.t("已复制视频，可用 ⌘V 粘贴", "Video copied. Paste with ⌘V."))
                    return true
                case .gif:
                    guard let data = try? Data(contentsOf: fileURL, options: .mappedIfSafe) else {
                        self.feedback.showToast(L10n.t("复制失败，已保留缩略图", "Couldn't copy. Thumbnail kept."))
                        return false
                    }
                    let item = NSPasteboardItem()
                    item.setString(fileURL.absoluteString, forType: .fileURL)
                    item.setData(Data([1]), forType: ClipboardMonitor.internalMarkerType)
                    guard item.setData(data, forType: NSPasteboard.PasteboardType(UTType.gif.identifier)),
                          pb.writeObjects([item]) else {
                        self.feedback.showToast(L10n.t("复制失败，已保留缩略图", "Couldn't copy. Thumbnail kept."))
                        return false
                    }
                    self.feedback.showToast(L10n.t("已复制 GIF，可用 ⌘V 粘贴", "Copied GIF. Paste with ⌘V."))
                    return true
                case .image:
                    return false
                }
            },
            onSave: { [weak self] in
                guard let self else { return }
                let folder = self.preferences.quickSaveDirectoryURL
                let template = kind == .gif
                    ? L10n.t("拾屏动图-{date}-{time}", "CaptureAir-GIF-{date}-{time}")
                    : L10n.t("拾屏录屏-{date}-{time}", "CaptureAir-Recording-{date}-{time}")
                let ext = kind == .gif ? "gif" : "mp4"
                let baseName = ImageDocument.formatFilename(template: template, appName: media.sourceAppName)
                Task { [weak self] in
                    do {
                        let destination = try await ExportJob.work {
                            try ScreenshotOutput.saveFile(from: fileURL, in: folder, baseName: baseName, extension: ext)
                        }
                        self?.feedback.showToast(L10n.t("已保存到 \(destination.lastPathComponent)", "Saved to \(destination.lastPathComponent)"), revealURL: destination)
                    } catch {
                        self?.feedback.showToast(L10n.t("保存失败：\(MediaExportFile.failureMessage(error))", "Save failed: \(MediaExportFile.failureMessage(error))"))
                    }
                }
            },
            onEvidence: evidenceHandler
        )
    }
}
