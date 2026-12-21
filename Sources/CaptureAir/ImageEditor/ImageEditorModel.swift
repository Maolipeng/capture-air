import AppKit
import CaptureAirCore
import EvidenceCore
import SwiftUI
import UniformTypeIdentifiers

// Serialize large bitmap allocations across editors, including superseded drags.
private actor PixelPreviewRenderer {
    static let shared = PixelPreviewRenderer()

    func render(_ snapshot: ImageDocument) -> CGImage? {
        try? snapshot.renderPixelEffectPreview()
    }
}

@MainActor
@Observable
final class ImageEditorModel {
    enum ExportAction {
        case copy
        case save(URL)
        case markdownReference
    }

    var document: ImageDocument
    var tool: AnnotationTool = .arrow
    var color: AnnotationColor = .red
    var stroke: StrokePreset = .medium
    var fontSize: FontSizePreset = .medium
    var stampKind: StampKind = .check
    var exportFormat: ExportFormat
    var exportScale: ExportScale
    var jpegQuality: Double = 0.88
    private(set) var activeExportPresetID: String?
    private var presetFilenameTemplate: String?
    var zoomMode: PreviewZoomMode = .fitWindow
    var zoom: Double = 1.0
    var showInspector = true
    var showOriginalPreview = false
    var selectedLayerIDs: [UUID] = []
    var copiedStyle: (color: AnnotationColor, width: CGFloat)?
    var pendingSuggestions: [RedactionSuggestion] = []
    var statusMessage: String?
    let exportJob = ExportJob()
    private(set) var lastSavedURL: URL?
    var isAnalyzing = false
    @ObservationIgnored var cropDraft: CGRect?
    private(set) var cropPreview: CGImage?
    var isCropping: Bool { cropPreview != nil }
    private(set) var isRemovingBand = false
    @ObservationIgnored private var pendingCropEdge: VerticalEdge?
    private(set) var cropRevealRequestID = 0

    @ObservationIgnored var hasInitializedFit = false
    @ObservationIgnored var lastViewportSize: CGSize = .zero
    @ObservationIgnored var pendingScrollToTop = false
    @ObservationIgnored var zoomAnchorRequestID: Int = 0
    @ObservationIgnored private var diffTask: Task<Void, Never>?
    @ObservationIgnored private var diffGeneration: Int = 0

    // Diff & Feedback sheet triggers
    var showFeedbackSheet = false
    var showDiffSheet = false
    var diffTolerance: Double = 3
    var diffAlignment: DiffAlignmentMode = .cropOverlap
    var diffResult: DiffResult?
    var diffBaseline: DiffBaseline?
    var diffErrorMessage: String?
    private(set) var diffCopyMessage: String?

    private let onCopyImage: (CGImage) throws -> Void
    let onPinImage: (CGImage, CGFloat) -> Void
    private let onQuickSave: (CGImage, ExportFormat, CGFloat, String) -> URL?
    private let exportFilenameTemplate: () -> String
    private let quickSaveDirectory: () -> URL?
    private let defaultExportScale: ExportScale
    private let defaultExportFormat: ExportFormat
    private let exportNameDate = Date()
    let onRecognize: (CGImage) -> Void
    let onSendToAI: (CGImage) -> Void
    let onOpenSuperActions: (ImageDocument) -> Void
    let onSetBaseline: (DiffBaseline) -> Void
    let getBaseline: () -> DiffBaseline?
    let resolveToolColor: (AnnotationTool) -> AnnotationColor
    let onToolColorChanged: (AnnotationTool, AnnotationColor) -> Void
    let onArchiveEvidence: (CGImage, EvidenceSourceKind, String?, Date?) -> Void
    private let onDidExportImage: (CGImage, ExportAction, ImageDocument) -> Void

    init(
        document: ImageDocument,
        defaultScale: ExportScale,
        defaultFormat: ExportFormat,
        onCopyImage: @escaping (CGImage) throws -> Void,
        onPinImage: @escaping (CGImage, CGFloat) -> Void,
        onQuickSave: @escaping (CGImage, ExportFormat, CGFloat, String) -> URL?,
        onRecognize: @escaping (CGImage) -> Void,
        onSendToAI: @escaping (CGImage) -> Void,
        onOpenSuperActions: @escaping (ImageDocument) -> Void,
        onSetBaseline: @escaping (DiffBaseline) -> Void,
        getBaseline: @escaping () -> DiffBaseline?,
        resolveToolColor: @escaping (AnnotationTool) -> AnnotationColor = { $0.defaultColor },
        onToolColorChanged: @escaping (AnnotationTool, AnnotationColor) -> Void = { _, _ in },
        onArchiveEvidence: @escaping (CGImage, EvidenceSourceKind, String?, Date?) -> Void = { _, _, _, _ in },
        exportFilenameTemplate: @escaping () -> String = { L10n.t("拾屏 {date} {time} {app}", "CaptureAir {date} {time} {app}") },
        quickSaveDirectory: @escaping () -> URL? = { nil },
        onDidExportImage: @escaping (CGImage, ExportAction, ImageDocument) -> Void
    ) {
        self.document = document
        self.exportScale = defaultScale
        self.exportFormat = defaultFormat
        self.defaultExportScale = defaultScale
        self.defaultExportFormat = defaultFormat
        self.onCopyImage = onCopyImage
        self.onPinImage = onPinImage
        self.onQuickSave = onQuickSave
        self.exportFilenameTemplate = exportFilenameTemplate
        self.quickSaveDirectory = quickSaveDirectory
        self.onRecognize = onRecognize
        self.onSendToAI = onSendToAI
        self.onOpenSuperActions = onOpenSuperActions
        self.onSetBaseline = onSetBaseline
        self.getBaseline = getBaseline
        self.resolveToolColor = resolveToolColor
        self.onToolColorChanged = onToolColorChanged
        self.onArchiveEvidence = onArchiveEvidence
        self.onDidExportImage = onDidExportImage
        self.color = resolveToolColor(.arrow)
    }

    func archiveOriginalAsEvidence() {
        guard let raw = try? document.renderUneditedCapture() else {
            statusMessage = L10n.t("无法提取未编辑原图", "Unable to render unedited original")
            return
        }
        onArchiveEvidence(raw, .uneditedCapture, document.sourceAppName, document.capturedAt)
    }

    func archiveCurrentImageAsEvidence() {
        guard let image = try? document.renderComposite(scale: .original2x) else {
            statusMessage = L10n.t("无法渲染当前图片", "Unable to render current image")
            return
        }
        onArchiveEvidence(image, document.evidenceCompositeSourceKind, document.sourceAppName, document.capturedAt)
    }

    func selectTool(_ nextTool: AnnotationTool) {
        if nextTool != .move, selectedLayerIDs.count > 1 { selectedLayerIDs = [] }
        tool = nextTool
        if nextTool.supportsColor {
            color = resolveToolColor(nextTool)
        }
    }

    func selectColor(_ nextColor: AnnotationColor) {
        color = nextColor
        if tool.supportsColor {
            onToolColorChanged(tool, nextColor)
        }
        if selectedLayerID != nil {
            editSelection { $0.color = nextColor }
            statusMessage = L10n.t("已更新所选标注颜色为「\(nextColor.title)」", "Updated selected annotation color to \(nextColor.title)")
        }
    }

    func selectStroke(_ nextStroke: StrokePreset) {
        stroke = nextStroke
        let width = nextStroke.points * document.sourceScale
        editSelection { $0.strokeWidth = width }
    }

    var hasEditsToCompare: Bool {
        !document.state.layers.isEmpty
            || document.state.beautify.enabled
            || document.state.watermark.enabled
            || document.state.retro.enabled
            || document.state.quarterTurns != 0
    }

    @ObservationIgnored private var cachedPreviewVersion: Int = -1
    @ObservationIgnored private var cachedPreviewImage: CGImage?
    @ObservationIgnored private var cachedOriginalCrop: CGRect = .null
    @ObservationIgnored private var cachedOriginalSource: CGImage?
    @ObservationIgnored private var cachedOriginalImage: CGImage?

    @ObservationIgnored private var pendingPreview: Task<CGImage?, Never>?

    func preparePixelPreview() -> Task<CGImage?, Never> {
        cancelPixelPreview()
        let snapshot = document
        cachedPreviewImage = nil
        let task = Task { [weak self] () -> CGImage? in
            let image = await PixelPreviewRenderer.shared.render(snapshot)
            guard let self, !Task.isCancelled else { return nil }
            self.pendingPreview = nil
            guard self.document.id == snapshot.id, self.document.version == snapshot.version,
                  self.document.sourceImage === snapshot.sourceImage else { return nil }
            self.cachedPreviewVersion = snapshot.version
            self.cachedPreviewImage = image
            return image
        }
        pendingPreview = task
        return task
    }

    func cancelPixelPreview() {
        pendingPreview?.cancel()
        pendingPreview = nil
    }

    func previewForEstimate() async throws -> CGImage {
        if let pendingPreview { _ = await pendingPreview.value }
        try Task.checkCancellation()
        guard let image = renderPreviewImage() else { throw CaptureError.unableToRender }
        return image
    }

    func renderPreviewImage() -> CGImage? {
        if cachedPreviewVersion == document.version, let cachedPreviewImage {
            return cachedPreviewImage
        }
        let rendered = try? document.renderComposite(scale: .original2x, includeDecorations: true)
        cachedPreviewVersion = document.version
        cachedPreviewImage = rendered
        return rendered
    }

    func renderOriginalPreviewImage() -> CGImage? {
        let crop = document.state.cropRect.integral
        if cachedOriginalSource === document.sourceImage, cachedOriginalCrop == crop, let cachedOriginalImage {
            return cachedOriginalImage
        }
        let cropped = document.sourceImage.cropping(to: crop) ?? document.sourceImage
        cachedOriginalCrop = crop
        cachedOriginalSource = document.sourceImage
        cachedOriginalImage = cropped
        return cropped
    }

    func beginCrop(removeBand: Bool = false) {
        let hasDecorations = document.state.beautify.enabled || document.state.watermark.enabled || document.state.retro.enabled
        cropPreview = hasDecorations ? (try? document.renderForAnalysis()) : renderPreviewImage()
        guard cropPreview != nil else {
            statusMessage = L10n.t("无法预览裁剪。", "Couldn't preview the crop.")
            return
        }
        showOriginalPreview = false
        isRemovingBand = removeBand
        cropDraft = removeBand ? .zero : CGRect(x: 0, y: 0, width: 1, height: 1)
        statusMessage = nil
    }

    func endCrop(apply: Bool) {
        guard let cropDraft else { return }
        if apply {
            if isRemovingBand {
                do {
                    try document.removeDisplayedBand(cropDraft.minY...cropDraft.maxY)
                    pendingSuggestions.removeAll()
                } catch {
                    statusMessage = error.localizedDescription
                    return
                }
            } else {
                document.trimDisplayedImage(to: cropDraft)
            }
            selectedLayerID = nil
        }
        statusMessage = nil
        self.cropDraft = nil
        cropPreview = nil
        isRemovingBand = false
        pendingCropEdge = nil
    }

    func revealCropEdge(_ edge: VerticalEdge) {
        guard isCropping else { return }
        pendingCropEdge = edge
        cropRevealRequestID += 1
    }

    func takePendingCropEdge() -> VerticalEdge? {
        defer { pendingCropEdge = nil }
        return pendingCropEdge
    }

    func applyViewportLayout(viewportSize: CGSize, imagePixelSize: CGSize) {
        guard viewportSize.width >= 120, viewportSize.height >= 120 else { return }
        lastViewportSize = viewportSize

        if !hasInitializedFit {
            hasInitializedFit = true
            let recommended = PreviewZoomCalculator.recommendedInitialMode(
                imagePixelSize: imagePixelSize,
                sourceScale: document.sourceScale,
                viewportSize: viewportSize
            )
            zoomMode = recommended
            zoom = PreviewZoomCalculator.resolvedZoom(
                mode: recommended,
                imagePixelSize: imagePixelSize,
                sourceScale: document.sourceScale,
                viewportSize: viewportSize
            )
            if recommended == .fitWidth {
                pendingScrollToTop = true
            }
            return
        }

        if zoomMode == .fitWindow || zoomMode == .fitWidth {
            let next = PreviewZoomCalculator.resolvedZoom(
                mode: zoomMode,
                imagePixelSize: imagePixelSize,
                sourceScale: document.sourceScale,
                viewportSize: viewportSize
            )
            if abs(next - zoom) > 0.002 {
                zoom = next
            }
        }
    }

    func setZoomMode(_ mode: PreviewZoomMode, imagePixelSize: CGSize? = nil) {
        zoomMode = mode
        let imgSize: CGSize
        if let imagePixelSize {
            imgSize = imagePixelSize
        } else if let preview = renderPreviewImage() {
            imgSize = CGSize(width: preview.width, height: preview.height)
        } else {
            imgSize = CGSize(width: document.state.cropRect.width, height: document.state.cropRect.height)
        }
        let vp = lastViewportSize.width >= 120 ? lastViewportSize : CGSize(width: 840, height: 640)
        zoom = PreviewZoomCalculator.resolvedZoom(
            mode: mode,
            imagePixelSize: imgSize,
            sourceScale: document.sourceScale,
            viewportSize: vp
        )
        if mode == .fitWidth {
            pendingScrollToTop = true
        }
    }

    func setCustomZoom(_ value: Double) {
        let clamped = PreviewZoomCalculator.clamp(value)
        zoomMode = .custom(clamped)
        zoom = clamped
    }

    func stepZoom(zoomingIn: Bool) {
        setCustomZoom(PreviewZoomCalculator.steppedZoom(from: zoom, zoomingIn: zoomingIn))
    }

    func copyOutput() {
        guard !exportJob.isRunning else { return }
        let snapshot = document
        guard let image = try? snapshot.renderComposite(scale: exportScale) else {
            statusMessage = L10n.t("无法渲染输出图片。", "Unable to render output image.")
            return
        }
        do {
            try onCopyImage(image)
            statusMessage = L10n.t("已复制到剪贴板（\(image.width) × \(image.height) px）。", "Copied to clipboard (\(image.width) × \(image.height) px).")
            onDidExportImage(image, .copy, snapshot)
        } catch {
            statusMessage = L10n.t("复制失败：\(error.localizedDescription)", "Copy failed: \(error.localizedDescription)")
        }
    }

    func copyDiffImage(_ image: CGImage) {
        do {
            try onCopyImage(image)
            diffCopyMessage = L10n.t("已复制差异图", "Diff image copied")
        } catch {
            diffCopyMessage = L10n.t("复制失败：\(error.localizedDescription)", "Copy failed: \(error.localizedDescription)")
        }
    }

    func quickSave() {
        guard !exportJob.isRunning else { return }
        if let folder = quickSaveDirectory() {
            runImageExport(snapshot: document, scale: exportScale, format: exportFormat, quality: jpegQuality,
                           destination: .folder(folder, basename: suggestedExportBaseName))
            return
        }
        let snapshot = document
        guard let image = try? snapshot.renderComposite(scale: exportScale) else {
            statusMessage = L10n.t("无法渲染输出图片。", "Unable to render output image.")
            return
        }
        if let url = onQuickSave(image, exportFormat, jpegQuality, suggestedExportBaseName) {
            lastSavedURL = url
            statusMessage = L10n.t("已保存到 \(url.lastPathComponent)", "Saved to \(url.lastPathComponent)")
            onDidExportImage(image, .save(url), snapshot)
        } else {
            statusMessage = L10n.t("无法写入预设目录，请改用另存为。", "Couldn't write to the default folder. Use Save As instead.")
        }
    }

    var currentFilenameTemplate: String { presetFilenameTemplate ?? exportFilenameTemplate() }

    var suggestedExportBaseName: String {
        ImageDocument.formatFilename(template: currentFilenameTemplate, date: exportNameDate, appName: document.sourceAppName)
    }

    func applyExportPreset(_ preset: EditorExportPreset?) {
        activeExportPresetID = preset?.id
        presetFilenameTemplate = preset?.filenameTemplate
        exportFormat = preset?.format ?? defaultExportFormat
        exportScale = preset?.scale ?? defaultExportScale
        jpegQuality = preset?.quality ?? 0.88
    }

    var isLongImage: Bool {
        let rect = document.state.cropRect
        let swapped = (document.state.quarterTurns & 1) != 0
        let w = Int(swapped ? rect.height : rect.width)
        let h = Int(swapped ? rect.width : rect.height)
        return LongImageSlicer.isLongImage(width: w, height: h)
    }

    func exportSlicedPages(preset: LongImageSlicePreset) {
        guard !exportJob.isRunning else { return }
        let snapshot = document
        let format = exportFormat
        let quality = jpegQuality
        let scale = exportScale
        let baseName = suggestedExportBaseName

        let panel = NSOpenPanel()
        panel.title = L10n.t("选择分段长图保存目录", "Choose Folder for Sliced Pages")
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = L10n.t("导出到此目录", "Export Here")
        AirTheme.presentDialog(panel) { [weak self] result in
            guard let self, result == .OK, let folder = panel.url, !self.exportJob.isRunning else { return }
            self.statusMessage = nil
            self.exportJob.start(
                L10n.t("智能分段导出", "Smart Multi-Page Export"),
                target: .init(name: "\(baseName)_01.\(format.fileExtension)", type: format.contentType)
            ) { [weak self] _, report in
                guard let self else { throw CancellationError() }
                let source = self.document.version == snapshot.version
                    ? self.renderPreviewImage() : try snapshot.renderComposite()
                guard let source else { throw CaptureError.unableToRender }
                let (savedURLs, count) = try await ExportJob.work {
                    report(.processing(fraction: 0.1))
                    try Task.checkCancellation()
                    let full = try snapshot.scaledForExport(source, scale: scale)
                    let pages = LongImageSlicer.sliceImages(from: full, preset: preset)
                    guard !pages.isEmpty else { throw CaptureError.unableToRender }
                    var urls: [URL] = []
                    for (idx, page) in pages.enumerated() {
                        try Task.checkCancellation()
                        let bytes = try ImageDocument.encode(page, format: format, jpegQuality: quality)
                        let pageName = String(format: "%@_%02d", baseName, idx + 1)
                        let url = try ScreenshotOutput.save(bytes, in: folder, baseName: pageName, extension: format.fileExtension)
                        urls.append(url)
                        report(.processing(fraction: 0.1 + 0.85 * Double(idx + 1) / Double(pages.count)))
                    }
                    report(.finalizing)
                    return (urls, pages.count)
                }
                if let first = savedURLs.first {
                    self.lastSavedURL = first
                }
                self.statusMessage = L10n.t("已智能避字切分并导出 \(count) 张图片", "Exported \(count) smart-sliced pages")
            }
        }
    }

    func exportSlicedPDF(preset: LongImageSlicePreset = .documentA4) {
        guard !exportJob.isRunning else { return }
        let snapshot = document
        let scale = exportScale
        let baseName = suggestedExportBaseName

        let panel = NSSavePanel()
        panel.title = L10n.t("导出分页 PDF", "Export Multi-Page PDF")
        panel.allowedContentTypes = [.pdf]
        panel.isExtensionHidden = false
        panel.nameFieldStringValue = baseName + ".pdf"
        panel.canCreateDirectories = true
        AirTheme.presentDialog(panel) { [weak self] result in
            guard let self, result == .OK, let url = panel.url, !self.exportJob.isRunning else { return }
            self.statusMessage = nil
            self.exportJob.start(
                L10n.t("导出分页 PDF", "Export Multi-Page PDF"),
                target: .init(name: url.lastPathComponent, type: .pdf)
            ) { [weak self] replacement, report in
                guard let self else { throw CancellationError() }
                let targetURL = replacement ?? url
                let source = self.document.version == snapshot.version
                    ? self.renderPreviewImage() : try snapshot.renderComposite()
                guard let source else { throw CaptureError.unableToRender }
                let pageCount = try await ExportJob.work {
                    report(.processing(fraction: 0.2))
                    try Task.checkCancellation()
                    let full = try snapshot.scaledForExport(source, scale: scale)
                    let pages = LongImageSlicer.sliceImages(from: full, preset: preset)
                    guard let pdfData = LongImageSlicer.encodeMultiPagePDF(pages: pages, scale: snapshot.sourceScale) else {
                        throw CaptureError.unableToRender
                    }
                    report(.finalizing)
                    try MediaExportFile.write(pdfData, to: targetURL)
                    return pages.count
                }
                self.lastSavedURL = targetURL
                self.statusMessage = L10n.t("已导出 \(pageCount) 页避字分页 PDF", "Exported \(pageCount)-page PDF")
            }
        }
    }

    func saveAs() {
        guard !exportJob.isRunning else { return }
        let snapshot = document
        let panel = NSSavePanel()
        panel.title = L10n.t("导出图片", "Export Image")
        let defaultFormat = exportFormat
        let quality = jpegQuality
        let scale = exportScale
        panel.allowedContentTypes = [defaultFormat.contentType]
            + ExportFormat.allCases.filter { $0 != defaultFormat }.map(\.contentType)
        panel.isExtensionHidden = false
        panel.nameFieldStringValue = suggestedExportBaseName + "." + defaultFormat.fileExtension
        panel.canCreateDirectories = true
        AirTheme.presentDialog(panel) { [weak self] result in
            guard let self, result == .OK, let url = panel.url, !self.exportJob.isRunning else { return }
            let format = ExportFormat(fileExtension: url.pathExtension) ?? defaultFormat
            self.runImageExport(snapshot: snapshot, scale: scale, format: format, quality: quality, destination: .file(url))
        }
    }

    private enum ImageExportDestination: Sendable {
        case file(URL)
        case folder(URL, basename: String)
    }

    private func runImageExport(snapshot: ImageDocument, scale: ExportScale, format: ExportFormat,
                                quality: Double, destination: ImageExportDestination) {
        statusMessage = nil
        let name = switch destination {
        case .file(let url): url.lastPathComponent
        case .folder(_, let basename): basename + "." + format.fileExtension
        }
        exportJob.start(L10n.t("导出图片", "Export Image"),
                        target: .init(name: name, type: format.contentType)) { [weak self] replacement, report in
            guard let self else { throw CancellationError() }
            let destination = replacement.map(ImageExportDestination.file) ?? destination
            let source = self.document.version == snapshot.version
                ? self.renderPreviewImage() : try snapshot.renderComposite()
            guard let source else { throw CaptureError.unableToRender }
            let (image, url) = try await ExportJob.work {
                report(.processing(fraction: nil))
                try Task.checkCancellation()
                let image = try snapshot.scaledForExport(source, scale: scale)
                try Task.checkCancellation()
                let bytes = try ImageDocument.encode(image, format: format, jpegQuality: quality)
                report(.finalizing)
                switch destination {
                case .file(let url):
                    try MediaExportFile.write(bytes, to: url)
                    return (image, url)
                case .folder(let folder, let basename):
                    let url = try ScreenshotOutput.save(bytes, in: folder, baseName: basename, extension: format.fileExtension)
                    return (image, url)
                }
            }
            self.lastSavedURL = url
            self.statusMessage = L10n.t("已导出：\(url.lastPathComponent)", "Exported: \(url.lastPathComponent)")
            self.onDidExportImage(image, .save(url), snapshot)
        }
    }

    func copyTempPath() {
        guard let image = try? document.renderComposite(scale: exportScale),
              let data = try? ImageDocument.pngData(image) else { return }
        let file = FileManager.default.temporaryDirectory
            .appending(path: "capture-air-\(Int(Date().timeIntervalSince1970)).png")
        do {
            try data.write(to: file, options: .atomic)
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(file.path, forType: .string)
            statusMessage = L10n.t("已复制路径：\(file.path)", "Copied path: \(file.path)")
        } catch {
            statusMessage = L10n.t("写入临时文件失败。", "Failed to write temporary file.")
        }
    }

    func copyMarkdownReference() {
        guard !exportJob.isRunning else { return }
        let snapshot = document
        guard let image = try? snapshot.renderComposite(scale: exportScale),
              let url = onQuickSave(image, .png, jpegQuality, suggestedExportBaseName) else { return }
        lastSavedURL = url
        let md = "![\(url.deletingPathExtension().lastPathComponent)](\(url.path))"
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(md, forType: .string)
        statusMessage = L10n.t("已保存并复制 Markdown 引用。", "Saved and copied Markdown link.")
        onDidExportImage(image, .markdownReference, snapshot)
    }

    func pinCurrent() {
        guard let image = try? document.renderComposite(scale: .original2x) else { return }
        onPinImage(image, document.sourceScale)
        statusMessage = L10n.t("已置顶为浮窗贴图。", "Pinned as floating image.")
    }

    func triggerOCR() {
        guard let clean = try? document.renderForAnalysis() else { return }
        onRecognize(clean)
    }

    func runSmartRedaction() {
        guard !isAnalyzing, let clean = try? document.renderForAnalysis() else { return }
        isAnalyzing = true
        statusMessage = L10n.t("正在检测敏感信息…", "Scanning for sensitive info…")
        let cropOrigin = document.state.cropRect.origin
        Task.detached(priority: .userInitiated) {
            let analysis = try? VisionService.analyze(clean)
            await MainActor.run { [weak self] in
                guard let self else { return }
                self.isAnalyzing = false
                let items = (analysis?.suggestions ?? []).map {
                    RedactionSuggestion(
                        id: $0.id, kind: $0.kind, preview: $0.preview,
                        rect: $0.rect.offsetBy(dx: cropOrigin.x, dy: cropOrigin.y),
                        selected: true
                    )
                }
                self.pendingSuggestions = items
                self.statusMessage = items.isEmpty
                    ? L10n.t("未检测到疑似邮箱、手机号或密钥。", "No emails, phone numbers, or secrets detected.")
                    : L10n.t("检测到 \(items.count) 处敏感信息，请确认后应用。", "Found \(items.count) sensitive item(s). Review and apply.")
            }
        }
    }

    func applyPendingRedactions() {
        let chosen = pendingSuggestions.filter(\.selected)
        pendingSuggestions.removeAll()
        guard !chosen.isEmpty else { return }
        document.mutate { state in
            for item in chosen {
                state.layers.append(AnnotationLayer(shape: .solidRedact(item.rect), color: .black, strokeWidth: 4))
            }
        }
        statusMessage = L10n.t("已遮盖 \(chosen.count) 处敏感信息。", "Redacted \(chosen.count) sensitive item(s).")
    }

    static var supportedBaselineTypes: [UTType] {
        var types: [UTType] = [.png, .jpeg, .tiff, .heic, .webP, .image]
        if let psd = UTType("com.adobe.photoshop-image") {
            types.insert(psd, at: 0)
        }
        return types
    }

    func saveAsDiffBaseline() {
        guard let clean = try? document.renderForAnalysis() else { return }
        let name = document.sourceAppName.map { L10n.t("\($0) 截图", "\($0) Capture") } ?? L10n.t("当前截图", "Current Capture")
        let baseline = DiffBaseline(scaleFactor: document.sourceScale, sourceName: name, image: clean)
        onSetBaseline(baseline)
        diffBaseline = baseline
        diffErrorMessage = nil
        statusMessage = L10n.t("已设为截图对比基准（\(clean.width) × \(clean.height) px）。", "Set as diff baseline (\(clean.width) × \(clean.height) px).")
    }

    func importBaselineFromFile(openDiffAfter: Bool = true) {
        let panel = NSOpenPanel()
        panel.title = L10n.t("导入对比基准图（支持 PNG / JPG / WebP / PSD）", "Import Diff Baseline (PNG / JPG / WebP / PSD)")
        panel.allowedContentTypes = Self.supportedBaselineTypes
        panel.allowsMultipleSelection = false
        AirTheme.presentDialog(panel) { [weak self] result in
            guard let self, result == .OK, let url = panel.url else { return }
            self.loadBaseline(from: url, openDiffAfter: openDiffAfter)
        }
    }

    func loadBaseline(from url: URL, openDiffAfter: Bool = true) {
        do {
            let cg = try ImageDocument.loadNormalizedImage(from: url)
            let baseline = DiffBaseline(scaleFactor: 1.0, sourceName: url.lastPathComponent, image: cg)
            onSetBaseline(baseline)
            diffBaseline = baseline
            diffErrorMessage = nil
            // If dimensions look like 1x design vs 2x screenshot (or vice versa), auto-suggest scale alignment.
            if let current = try? document.renderForAnalysis(),
               (current.width != cg.width || current.height != cg.height) {
                let ratioW = Double(current.width) / Double(max(1, cg.width))
                let ratioH = Double(current.height) / Double(max(1, cg.height))
                if abs(ratioW - ratioH) < 0.08 {
                    diffAlignment = .scaleToBaseline
                }
            }
            recomputeDiff()
            statusMessage = L10n.t("已导入基准图：\(url.lastPathComponent)（\(cg.width) × \(cg.height) px）", "Imported baseline: \(url.lastPathComponent) (\(cg.width) × \(cg.height) px)")
            if openDiffAfter {
                showDiffSheet = true
            }
        } catch {
            let msg = url.pathExtension.lowercased() == "psd"
                ? L10n.t("无法解析该 PSD（请在 Photoshop 保存时开启「最大化兼容性」，或导出为 PNG 后重试）。", "Unable to read this PSD. Enable Maximize Compatibility in Photoshop or export as PNG.")
                : L10n.t("无法读取基准图：\(error.localizedDescription)", "Unable to read baseline: \(error.localizedDescription)")
            diffErrorMessage = msg
            statusMessage = msg
            if openDiffAfter {
                showDiffSheet = true
            }
        }
    }

    func compareWithBaseline() {
        diffErrorMessage = nil
        if let baseline = getBaseline() {
            diffBaseline = baseline
            recomputeDiff()
        } else {
            diffBaseline = nil
            diffResult = nil
        }
        showDiffSheet = true
    }

    func recomputeDiff() {
        diffCopyMessage = nil
        diffTask?.cancel()
        guard let baseline = diffBaseline,
              let current = try? document.renderForAnalysis() else {
            diffResult = nil
            return
        }
        diffGeneration &+= 1
        let gen = diffGeneration
        let baseImg = baseline.image
        let tol = UInt8(diffTolerance)
        let align = diffAlignment
        diffTask = Task.detached(priority: .userInitiated) { [weak self] in
            let computed = try? ImageDiff.compare(
                baseline: baseImg,
                current: current,
                tolerance: tol,
                alignment: align
            )
            await MainActor.run { [weak self] in
                guard let self, self.diffGeneration == gen else { return }
                self.diffResult = computed
            }
        }
    }

    var selectedRedactionStyle: AnnotationLayer.RedactionStyle? {
        guard selectedLayerIDs.count == 1, let selID = selectedLayerID,
              let layer = document.state.layers.first(where: { $0.id == selID }) else { return nil }
        return layer.redactionStyle
    }

    func switchSelectedRedactionStyle(_ style: AnnotationLayer.RedactionStyle) {
        guard selectedLayerIDs.count == 1, let selID = selectedLayerID,
              let layer = document.state.layers.first(where: { $0.id == selID }) else { return }
        let updated = layer.withRedactionStyle(style, sourceScale: document.sourceScale)
        document.updateLayer(updated)
        statusMessage = L10n.t("已切换所选脱敏为「\(style.title)」", "Switched redaction style to \(style.title)")
    }
}
