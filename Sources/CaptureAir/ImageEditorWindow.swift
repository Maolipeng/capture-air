import AppKit
import CaptureAirCore
import SwiftUI
import UniformTypeIdentifiers

@MainActor
@Observable
final class ImageEditorModel {
    var document: ImageDocument
    var tool: AnnotationTool = .arrow
    var color: AnnotationColor = .red
    var stroke: StrokePreset = .medium
    var fontSize: FontSizePreset = .medium
    var stampKind: StampKind = .check
    var exportFormat: ExportFormat = .png
    var exportScale: ExportScale
    var jpegQuality: Double = 0.88
    var zoomMode: PreviewZoomMode = .fitWindow
    var zoom: Double = 1.0
    var showInspector = true
    var showOriginalPreview = false
    var selectedLayerID: UUID?
    var pendingSuggestions: [RedactionSuggestion] = []
    var statusMessage: String?
    var isAnalyzing = false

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

    let onCopyImage: (CGImage) -> Void
    let onPinImage: (CGImage, CGFloat) -> Void
    let onQuickSave: (CGImage, ExportFormat, String?) -> URL?
    let onRecognize: (CGImage) -> Void
    let onSendToAI: (CGImage) -> Void
    let onOpenSuperActions: (ImageDocument) -> Void
    let onSetBaseline: (DiffBaseline) -> Void
    let getBaseline: () -> DiffBaseline?
    let resolveToolColor: (AnnotationTool) -> AnnotationColor
    let onToolColorChanged: (AnnotationTool, AnnotationColor) -> Void
    let onDidExportImage: (CGImage) -> Void

    init(
        document: ImageDocument,
        defaultScale: ExportScale,
        onCopyImage: @escaping (CGImage) -> Void,
        onPinImage: @escaping (CGImage, CGFloat) -> Void,
        onQuickSave: @escaping (CGImage, ExportFormat, String?) -> URL?,
        onRecognize: @escaping (CGImage) -> Void,
        onSendToAI: @escaping (CGImage) -> Void,
        onOpenSuperActions: @escaping (ImageDocument) -> Void,
        onSetBaseline: @escaping (DiffBaseline) -> Void,
        getBaseline: @escaping () -> DiffBaseline?,
        resolveToolColor: @escaping (AnnotationTool) -> AnnotationColor = { $0.defaultColor },
        onToolColorChanged: @escaping (AnnotationTool, AnnotationColor) -> Void = { _, _ in },
        onDidExportImage: @escaping (CGImage) -> Void = { _ in }
    ) {
        self.document = document
        self.exportScale = defaultScale
        self.onCopyImage = onCopyImage
        self.onPinImage = onPinImage
        self.onQuickSave = onQuickSave
        self.onRecognize = onRecognize
        self.onSendToAI = onSendToAI
        self.onOpenSuperActions = onOpenSuperActions
        self.onSetBaseline = onSetBaseline
        self.getBaseline = getBaseline
        self.resolveToolColor = resolveToolColor
        self.onToolColorChanged = onToolColorChanged
        self.onDidExportImage = onDidExportImage
        self.color = resolveToolColor(.arrow)
    }

    func selectTool(_ nextTool: AnnotationTool) {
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
        // If an annotation is currently selected in Move mode, immediately re-color it live.
        if let selID = selectedLayerID,
           var layer = document.state.layers.first(where: { $0.id == selID }) {
            layer.color = nextColor
            document.updateLayer(layer)
            statusMessage = "已更新所选标注颜色为「\(nextColor.title)」"
        }
    }

    func selectStroke(_ nextStroke: StrokePreset) {
        stroke = nextStroke
        if let selID = selectedLayerID,
           var layer = document.state.layers.first(where: { $0.id == selID }) {
            layer.strokeWidth = nextStroke.points * document.sourceScale
            document.updateLayer(layer)
        }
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
    @ObservationIgnored private var cachedOriginalImage: CGImage?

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
        if cachedOriginalCrop == crop, let cachedOriginalImage {
            return cachedOriginalImage
        }
        let cropped = document.sourceImage.cropping(to: crop) ?? document.sourceImage
        cachedOriginalCrop = crop
        cachedOriginalImage = cropped
        return cropped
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
        guard let image = try? document.renderComposite(scale: exportScale) else {
            statusMessage = "无法渲染输出图片。"
            return
        }
        onCopyImage(image)
        statusMessage = "已复制到剪贴板（\(image.width) × \(image.height) px）。"
    }

    func quickSave() {
        guard let image = try? document.renderComposite(scale: exportScale) else {
            statusMessage = "无法渲染输出图片。"
            return
        }
        if let url = onQuickSave(image, exportFormat, document.sourceAppName) {
            statusMessage = "已保存到 \(url.lastPathComponent)"
        }
    }

    func saveAs() {
        guard let image = try? document.renderComposite(scale: exportScale),
              let data = try? ImageDocument.encode(image, format: exportFormat, jpegQuality: jpegQuality) else {
            statusMessage = "无法编码导出文件。"
            return
        }
        let panel = NSSavePanel()
        panel.title = "导出图片"
        panel.allowedContentTypes = [exportFormat.contentType]
        panel.nameFieldStringValue = ImageDocument.formatFilename(
            template: "拾屏 {date} {time} {app}",
            appName: document.sourceAppName
        ) + "." + exportFormat.fileExtension
        panel.canCreateDirectories = true
        AirTheme.presentDialog(panel) { [weak self] result in
            guard let self, result == .OK, let url = panel.url else { return }
            do {
                try data.write(to: url, options: .atomic)
                self.onDidExportImage(image)
                self.statusMessage = "已导出：\(url.lastPathComponent)"
            } catch {
                self.statusMessage = "导出失败：\(error.localizedDescription)"
            }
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
            statusMessage = "已复制路径：\(file.path)"
        } catch {
            statusMessage = "写入临时文件失败。"
        }
    }

    func copyMarkdownReference() {
        guard let image = try? document.renderComposite(scale: exportScale),
              let url = onQuickSave(image, .png, document.sourceAppName) else { return }
        let md = "![\(url.deletingPathExtension().lastPathComponent)](\(url.path))"
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(md, forType: .string)
        statusMessage = "已保存并复制 Markdown 引用。"
    }

    func pinCurrent() {
        guard let image = try? document.renderComposite(scale: .original2x) else { return }
        onPinImage(image, document.sourceScale)
        statusMessage = "已置顶为浮窗贴图。"
    }

    func triggerOCR() {
        guard let clean = try? document.renderForAnalysis() else { return }
        onRecognize(clean)
    }

    func runSmartRedaction() {
        guard !isAnalyzing, let clean = try? document.renderForAnalysis() else { return }
        isAnalyzing = true
        statusMessage = "正在检测敏感信息…"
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
                self.statusMessage = items.isEmpty ? "未检测到疑似邮箱、手机号或密钥。" : "检测到 \(items.count) 处敏感信息，请确认后应用。"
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
        statusMessage = "已遮盖 \(chosen.count) 处敏感信息。"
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
        let name = document.sourceAppName.map { "\($0) 截图" } ?? "当前截图"
        let baseline = DiffBaseline(scaleFactor: document.sourceScale, sourceName: name, image: clean)
        onSetBaseline(baseline)
        diffBaseline = baseline
        diffErrorMessage = nil
        statusMessage = "已设为截图对比基准（\(clean.width) × \(clean.height) px）。"
    }

    func importBaselineFromFile(openDiffAfter: Bool = true) {
        let panel = NSOpenPanel()
        panel.title = "导入对比基准图（支持 PNG / JPG / WebP / PSD）"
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
            statusMessage = "已导入基准图：\(url.lastPathComponent)（\(cg.width) × \(cg.height) px）"
            if openDiffAfter {
                showDiffSheet = true
            }
        } catch {
            let msg = url.pathExtension.lowercased() == "psd"
                ? "无法解析该 PSD（请在 Photoshop 保存时开启「最大化兼容性」，或导出为 PNG 后重试）。"
                : "无法读取基准图：\(error.localizedDescription)"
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
        guard let selID = selectedLayerID,
              let layer = document.state.layers.first(where: { $0.id == selID }) else { return nil }
        return layer.redactionStyle
    }

    func switchSelectedRedactionStyle(_ style: AnnotationLayer.RedactionStyle) {
        guard let selID = selectedLayerID,
              let layer = document.state.layers.first(where: { $0.id == selID }) else { return }
        let updated = layer.withRedactionStyle(style, sourceScale: document.sourceScale)
        document.updateLayer(updated)
        statusMessage = "已切换所选脱敏为「\(style.title)」"
    }

    func deleteSelectedLayer() {
        guard let id = selectedLayerID else { return }
        document.removeLayer(id: id)
        selectedLayerID = nil
    }
}

@MainActor
final class ImageEditorWindowManager: NSObject, NSWindowDelegate {
    private var windows: [UUID: NSWindow] = [:]

    func open(model: ImageEditorModel, title: String = "拾屏 · 图片编辑器") {
        let id = model.document.id
        let view = ImageEditorView(model: model)
        let win = NSWindow(contentViewController: NSHostingController(rootView: view))
        win.title = title
        win.styleMask = [.titled, .closable, .resizable, .miniaturizable]
        win.isReleasedWhenClosed = false
        win.setContentSize(NSSize(width: 1160, height: 760))
        AirTheme.styleWindow(win, unifiedToolbar: true, level: AirTheme.WindowPriority.workspace)
        win.center()
        win.delegate = self
        windows[id] = win
        AirTheme.presentWindow(win, level: AirTheme.WindowPriority.workspace)
    }

    func windowWillClose(_ notification: Notification) {
        guard let win = notification.object as? NSWindow,
              let key = windows.first(where: { $0.value === win })?.key else { return }
        windows.removeValue(forKey: key)
    }
}

private struct ImageEditorView: View {
    @Bindable var model: ImageEditorModel
    @State private var showColorPopover = false
    @Namespace private var zoomPillNS
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        VStack(spacing: 0) {
            topToolbar
            Divider()
            HSplitView {
                ZStack(alignment: .bottom) {
                    ScrollableEditorCanvas(
                        model: model,
                        documentVersion: model.document.version,
                        zoom: model.zoom,
                        zoomMode: model.zoomMode,
                        showOriginalPreview: model.showOriginalPreview,
                        selectedLayerID: model.selectedLayerID,
                        pendingSuggestionCount: model.pendingSuggestions.count
                    )
                    .frame(maxWidth: .infinity, maxHeight: .infinity)

                    if model.showOriginalPreview {
                        Text("原图预览 · 再次点击对比按钮或松开恢复编辑画面")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(Color.black.opacity(0.68), in: Capsule())
                            .padding(.bottom, model.pendingSuggestions.isEmpty ? 16 : 64)
                    }

                    if !model.pendingSuggestions.isEmpty {
                        smartRedactionBar
                            .padding(.bottom, 16)
                    }
                }
                .frame(minWidth: 520)

                if model.showInspector {
                    inspectorSidebar
                        .frame(width: 296)
                        .background(.regularMaterial)
                        .transition(.move(edge: .trailing).combined(with: .opacity))
                }
            }
            Divider()
            statusBar
        }
        .sheet(isPresented: $model.showFeedbackSheet) {
            FeedbackBundleSheet(model: model)
        }
        .sheet(isPresented: $model.showDiffSheet) {
            ScreenshotDiffSheet(model: model)
        }
    }

    private var topToolbar: some View {
        VStack(spacing: 0) {
            // Band 1: Document operations & primary outputs
            HStack(spacing: 8) {
                HStack(spacing: 3) {
                    AirIconButton(icon: "arrow.uturn.backward", title: "撤销 (⌘Z)", isDisabled: !model.document.canUndo, size: CGSize(width: 28, height: 28)) {
                        model.document.undo()
                    }
                    .keyboardShortcut("z", modifiers: .command)

                    AirIconButton(icon: "arrow.uturn.forward", title: "重做 (⇧⌘Z)", isDisabled: !model.document.canRedo, size: CGSize(width: 28, height: 28)) {
                        model.document.redo()
                    }
                    .keyboardShortcut("z", modifiers: [.command, .shift])

                    AirIconButton(icon: "rotate.right", title: "顺时针旋转 90°", size: CGSize(width: 28, height: 28)) {
                        model.document.rotateClockwise()
                    }
                }
                .padding(2.5)
                .background(AirTheme.trayFill(scheme), in: RoundedRectangle(cornerRadius: 8.5, style: .continuous))

                HStack(spacing: 4) {
                    studioActionPill(icon: "eye.slash", title: "智能脱敏", disabled: model.isAnalyzing) {
                        model.runSmartRedaction()
                    }
                    studioActionPill(icon: "text.viewfinder", title: "识字 / 翻译") {
                        model.triggerOCR()
                    }

                    Menu {
                        Button {
                            if let clean = try? model.document.renderForAnalysis() { model.onSendToAI(clean) }
                        } label: { Label("发给 AI 分析…", systemImage: "sparkles") }
                        Button {
                            model.onOpenSuperActions(model.document)
                        } label: { Label("运行超级动作…", systemImage: "wand.and.stars") }
                        Divider()
                        Button { model.saveAsDiffBaseline() } label: { Label("设为对比基准", systemImage: "bookmark") }
                        Button { model.importBaselineFromFile(openDiffAfter: true) } label: {
                            Label("从文件导入基准图对比（PNG / PSD）…", systemImage: "doc.badge.plus")
                        }
                        Button { model.compareWithBaseline() } label: { Label("与基准图对比…", systemImage: "square.split.2x1") }
                        Divider()
                        Button { model.showFeedbackSheet = true } label: { Label("生成问题反馈包…", systemImage: "shippingbox") }
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "sparkles")
                                .font(.system(size: 11.5, weight: .semibold))
                            Text("更多")
                                .font(AirType.control)
                        }
                        .foregroundStyle(.primary)
                        .padding(.horizontal, 10)
                        .frame(height: 28)
                        .background(AirTheme.trayFill(scheme), in: RoundedRectangle(cornerRadius: 7.5, style: .continuous))
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                }

                Spacer(minLength: 8)

                AirIconButton(icon: "pin", title: "置顶贴图", size: CGSize(width: 28, height: 28)) {
                    model.pinCurrent()
                }

                AirIconButton(
                    icon: "sidebar.right",
                    title: model.showInspector ? "收起右侧美化与导出栏 (⌥⌘I)" : "展开右侧美化与导出栏 (⌥⌘I)",
                    isSelected: model.showInspector,
                    size: CGSize(width: 28, height: 28)
                ) {
                    withAnimation(AirTheme.smoothSpring) {
                        model.showInspector.toggle()
                    }
                }
                .keyboardShortcut("i", modifiers: [.command, .option])

                Divider().frame(height: 18).padding(.horizontal, 2)

                Button {
                    model.quickSave()
                } label: {
                    Label("保存", systemImage: "square.and.arrow.down")
                        .font(AirType.control)
                        .padding(.horizontal, 10)
                        .frame(height: 28)
                        .background(AirTheme.trayFill(scheme), in: RoundedRectangle(cornerRadius: 7.5, style: .continuous))
                }
                .buttonStyle(AirPressButtonStyle())
                .keyboardShortcut("s", modifiers: .command)

                AirPrimaryCTA(title: "复制图片", icon: "doc.on.doc", height: 28, compact: true) {
                    model.copyOutput()
                }
                .keyboardShortcut("c", modifiers: .command)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(.bar)

            Divider().opacity(0.6)

            // Band 2: All 16 annotation tools grouped semantically + inline color & style rail
            HStack(spacing: 8) {
                HStack(spacing: 2) {
                    toolGroup([.move])
                    railDivider
                    toolGroup([.arrow, .line, .rectangle, .ellipse, .brush, .highlighter])
                    railDivider
                    toolGroup([.text, .callout, .stepNumber, .stamp])
                    railDivider
                    toolGroup([.loupe, .spotlight, .blur, .mosaic, .solidRedact])
                }
                .padding(3)
                .background(AirTheme.trayFill(scheme), in: RoundedRectangle(cornerRadius: 9, style: .continuous))

                // 1-click inline quick color dots (updates current tool color & any selected layer live).
                AirColorSwatchGrid(
                    selected: model.color,
                    dotSize: 13.5,
                    spacing: 3.5
                ) { chosen in
                    model.selectColor(chosen)
                }
                .padding(.horizontal, 7)
                .frame(height: 30)
                .background(AirTheme.trayFill(scheme), in: RoundedRectangle(cornerRadius: 8, style: .continuous))

                if model.tool == .stamp {
                    HStack(spacing: 2) {
                        ForEach(StampKind.allCases) { kind in
                            let active = model.stampKind == kind
                            Button {
                                model.stampKind = kind
                            } label: {
                                Text(kind.glyph)
                                    .font(.system(size: 12.5, weight: .bold))
                                    .foregroundStyle(active ? AirTheme.selectedPillInk(scheme) : .secondary)
                                    .frame(width: 24, height: 24)
                                    .background(
                                        active ? AirTheme.selectedPillFill(scheme) : Color.clear,
                                        in: RoundedRectangle(cornerRadius: 5.5, style: .continuous)
                                    )
                            }
                            .buttonStyle(.plain)
                            .help(kind.title)
                        }
                    }
                    .padding(3)
                    .background(AirTheme.trayFill(scheme), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                }

                Button {
                    showColorPopover.toggle()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "lineweight")
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(.secondary)
                        Text("\(model.stroke.title)·\(model.fontSize.title)")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 8)
                    .frame(height: 30)
                    .background(AirTheme.trayFill(scheme), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                }
                .buttonStyle(AirPressButtonStyle())
                .help("调整标注线宽与文字字号")
                .popover(isPresented: $showColorPopover, arrowEdge: .bottom) {
                    VStack(alignment: .leading, spacing: 12) {
                        Text("标注颜色（按工具独立记忆）").font(AirType.captionMedium).foregroundStyle(.secondary)
                        AirColorSwatchGrid(selected: model.color) { model.selectColor($0) }
                        HStack(spacing: 12) {
                            VStack(alignment: .leading, spacing: 4) {
                                Text("线宽").font(AirType.captionMedium).foregroundStyle(.secondary)
                                Picker("线宽", selection: Binding(
                                    get: { model.stroke },
                                    set: { model.selectStroke($0) }
                                )) {
                                    ForEach(StrokePreset.allCases) { Text($0.title).tag($0) }
                                }
                                .pickerStyle(.segmented).labelsHidden().frame(width: 108)
                            }
                            VStack(alignment: .leading, spacing: 4) {
                                Text("字号").font(AirType.captionMedium).foregroundStyle(.secondary)
                                Picker("字号", selection: $model.fontSize) {
                                    ForEach(FontSizePreset.allCases) { Text($0.title).tag($0) }
                                }
                                .pickerStyle(.segmented).labelsHidden().frame(width: 108)
                            }
                        }
                    }
                    .padding(14)
                }

                if let redactionStyle = model.selectedRedactionStyle {
                    HStack(spacing: 2) {
                        ForEach(AnnotationLayer.RedactionStyle.allCases) { style in
                            let active = redactionStyle == style
                            Button {
                                model.switchSelectedRedactionStyle(style)
                            } label: {
                                Text(style.title)
                                    .font(.system(size: 12, weight: active ? .semibold : .medium))
                                    .foregroundStyle(active ? AirTheme.selectedPillInk(scheme) : .secondary)
                                    .padding(.horizontal, 8)
                                    .frame(height: 24)
                                    .background(
                                        active ? AirTheme.selectedPillFill(scheme) : Color.clear,
                                        in: RoundedRectangle(cornerRadius: 5.5, style: .continuous)
                                    )
                            }
                            .buttonStyle(.plain)
                            .help("一键切换脱敏方式：\(style.title)")
                        }
                    }
                    .padding(3)
                    .background(AirTheme.trayFill(scheme), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                }

                if model.selectedLayerID != nil {
                    Button {
                        model.deleteSelectedLayer()
                    } label: {
                        Image(systemName: "trash")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(.red)
                            .frame(width: 28, height: 28)
                            .background(Color.red.opacity(0.10), in: RoundedRectangle(cornerRadius: 7.5, style: .continuous))
                    }
                    .buttonStyle(AirPressButtonStyle())
                    .help("删除当前选中的标注 (Delete)")
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.horizontal, 14)
            .padding(.vertical, 6)
            .background(scheme == .dark ? Color.white.opacity(0.025) : Color.black.opacity(0.018))
        }
    }

    private func toolGroup(_ tools: [AnnotationTool]) -> some View {
        ForEach(tools) { tool in
            AirIconButton(
                icon: tool.symbol,
                title: tool.title,
                isSelected: model.tool == tool,
                size: CGSize(width: 27, height: 26)
            ) {
                model.selectTool(tool)
            }
        }
    }

    private var railDivider: some View {
        Rectangle()
            .fill(Color.primary.opacity(0.11))
            .frame(width: 1, height: 15)
            .padding(.horizontal, 3)
    }

    private func studioActionPill(icon: String, title: String, disabled: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: icon)
                    .font(.system(size: 11.5, weight: .semibold))
                Text(title)
                    .font(AirType.control)
            }
            .foregroundStyle(disabled ? .tertiary : .primary)
            .padding(.horizontal, 9)
            .frame(height: 28)
            .background(AirTheme.trayFill(scheme), in: RoundedRectangle(cornerRadius: 7.5, style: .continuous))
        }
        .buttonStyle(AirPressButtonStyle())
        .disabled(disabled)
    }

    private var smartRedactionBar: some View {
        AirFloatingChrome(cornerRadius: 24, padding: 10) {
            HStack(spacing: 10) {
                Image(systemName: "eye.slash.fill").foregroundStyle(.orange)
                Text("检测到 \(model.pendingSuggestions.count) 处敏感信息（已选 \(model.pendingSuggestions.filter(\.selected).count) 处）")
                    .font(.callout.weight(.medium))
                AirPrimaryCTA(title: "一键遮盖", height: 26, compact: true) { model.applyPendingRedactions() }
                Button("取消") { model.pendingSuggestions.removeAll() }
                    .controlSize(.small)
            }
            .padding(.horizontal, 6)
        }
    }

    private var inspectorSidebar: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                AirInspectorSection(title: "美化画布", icon: "sparkles.rectangle.stack") {
                    Toggle("启用美化背景与圆角", isOn: Binding(
                        get: { model.document.state.beautify.enabled },
                        set: { v in model.document.mutate { $0.beautify.enabled = v } }
                    ))
                    .toggleStyle(.switch)
                    .controlSize(.small)

                    if model.document.state.beautify.enabled {
                        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 7), count: 4), spacing: 7) {
                            ForEach(BackgroundPreset.allCases) { preset in
                                let active = model.document.state.beautify.background == preset
                                Button {
                                    model.document.mutate { $0.beautify.background = preset }
                                } label: {
                                    VStack(spacing: 3) {
                                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                                            .fill(AirTheme.gradient(for: preset))
                                            .frame(height: 28)
                                            .overlay(
                                                RoundedRectangle(cornerRadius: 7, style: .continuous)
                                                    .strokeBorder(active ? AirTheme.glacialBlue : Color.primary.opacity(0.15),
                                                                  lineWidth: active ? 2 : 0.8)
                                            )
                                        Text(preset.title)
                                            .font(.system(size: 11.5, weight: active ? .semibold : .regular))
                                            .foregroundStyle(active ? AirTheme.glacialBlue : .secondary)
                                    }
                                }
                                .buttonStyle(AirPressButtonStyle())
                            }
                        }

                        sliderRow(
                            label: "留白",
                            valueText: "\(Int(model.document.state.beautify.padding)) pt",
                            value: Binding(
                                get: { Double(model.document.state.beautify.padding) },
                                set: { v in model.document.mutate { $0.beautify.padding = CGFloat(v) } }
                            ),
                            range: 16...120
                        )
                        sliderRow(
                            label: "圆角",
                            valueText: "\(Int(model.document.state.beautify.cornerRadius)) pt",
                            value: Binding(
                                get: { Double(model.document.state.beautify.cornerRadius) },
                                set: { v in model.document.mutate { $0.beautify.cornerRadius = CGFloat(v) } }
                            ),
                            range: 0...32
                        )
                        sliderRow(
                            label: "阴影",
                            valueText: "\(Int(model.document.state.beautify.shadowRadius)) pt",
                            value: Binding(
                                get: { Double(model.document.state.beautify.shadowRadius) },
                                set: { v in model.document.mutate { $0.beautify.shadowRadius = CGFloat(v) } }
                            ),
                            range: 0...48
                        )
                    }
                }

                AirInspectorSection(title: "水印与胶片质感", icon: "wand.and.rays") {
                    Toggle("添加文字水印", isOn: Binding(
                        get: { model.document.state.watermark.enabled },
                        set: { v in model.document.mutate { $0.watermark.enabled = v } }
                    ))
                    .toggleStyle(.switch)
                    .controlSize(.small)

                    if model.document.state.watermark.enabled {
                        TextField("水印文字", text: Binding(
                            get: { model.document.state.watermark.text },
                            set: { v in model.document.mutate { $0.watermark.text = v } }
                        ))
                        .textFieldStyle(.roundedBorder)

                        Picker("水印配色", selection: Binding(
                            get: { model.document.state.watermark.colorMode },
                            set: { v in model.document.mutate { $0.watermark.colorMode = v } }
                        )) {
                            ForEach(WatermarkColorMode.allCases) { Text($0.title).tag($0) }
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()

                        sliderRow(
                            label: "不透明度",
                            valueText: "\(Int(model.document.state.watermark.opacity * 100))%",
                            value: Binding(
                                get: { Double(model.document.state.watermark.opacity) },
                                set: { v in model.document.mutate { $0.watermark.opacity = CGFloat(v) } }
                            ),
                            range: 0.10...0.90
                        )

                        sliderRow(
                            label: "字号大小",
                            valueText: "\(Int(model.document.state.watermark.scale * 100))%",
                            value: Binding(
                                get: { Double(model.document.state.watermark.scale) },
                                set: { v in model.document.mutate { $0.watermark.scale = CGFloat(v) } }
                            ),
                            range: 0.6...2.0
                        )

                        Toggle("斜向平铺整张画面", isOn: Binding(
                            get: { model.document.state.watermark.tiled },
                            set: { v in model.document.mutate { $0.watermark.tiled = v } }
                        ))
                        .controlSize(.small)
                    }

                    Divider().padding(.vertical, 2)

                    Toggle("复古胶片质感", isOn: Binding(
                        get: { model.document.state.retro.enabled },
                        set: { v in model.document.mutate { $0.retro.enabled = v } }
                    ))
                    .toggleStyle(.switch)
                    .controlSize(.small)

                    if model.document.state.retro.enabled {
                        sliderRow(
                            label: "强度",
                            valueText: "\(Int(model.document.state.retro.intensity * 100))%",
                            value: Binding(
                                get: { Double(model.document.state.retro.intensity) },
                                set: { v in model.document.mutate { $0.retro.intensity = CGFloat(v) } }
                            ),
                            range: 0.2...1.0
                        )
                    }
                }

                AirInspectorSection(title: "导出与交付", icon: "square.and.arrow.up") {
                    Picker("格式", selection: $model.exportFormat) {
                        ForEach(ExportFormat.allCases) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()

                    if model.exportFormat == .jpeg {
                        sliderRow(
                            label: "画质",
                            valueText: "\(Int(model.jpegQuality * 100))%",
                            value: $model.jpegQuality,
                            range: 0.5...1.0
                        )
                    }

                    Picker("缩放", selection: $model.exportScale) {
                        ForEach(ExportScale.allCases) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()

                    HStack(spacing: 8) {
                        Button("另存为…") { model.saveAs() }
                            .frame(maxWidth: .infinity)
                        Button("复制路径") { model.copyTempPath() }
                            .frame(maxWidth: .infinity)
                    }
                    Button {
                        model.copyMarkdownReference()
                    } label: {
                        Label("保存并复制 Markdown", systemImage: "doc.richtext")
                            .frame(maxWidth: .infinity)
                    }
                }

                if let redactionStyle = model.selectedRedactionStyle {
                    HStack(spacing: 2) {
                        ForEach(AnnotationLayer.RedactionStyle.allCases) { style in
                            let active = redactionStyle == style
                            Button {
                                model.switchSelectedRedactionStyle(style)
                            } label: {
                                Text(style.title)
                                    .font(.system(size: 12, weight: active ? .semibold : .medium))
                                    .foregroundStyle(active ? AirTheme.selectedPillInk(scheme) : .secondary)
                                    .padding(.horizontal, 8)
                                    .frame(height: 24)
                                    .background(
                                        active ? AirTheme.selectedPillFill(scheme) : Color.clear,
                                        in: RoundedRectangle(cornerRadius: 5.5, style: .continuous)
                                    )
                            }
                            .buttonStyle(.plain)
                            .help("一键切换脱敏方式：\(style.title)")
                        }
                    }
                    .padding(3)
                    .background(AirTheme.trayFill(scheme), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                }

                if model.selectedLayerID != nil {
                    Button(role: .destructive) {
                        model.deleteSelectedLayer()
                    } label: {
                        Label("删除当前选中标注", systemImage: "trash")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                }
            }
            .padding(14)
        }
    }

    private func sliderRow(label: String, valueText: String, value: Binding<Double>, range: ClosedRange<Double>) -> some View {
        VStack(spacing: 4) {
            HStack {
                Text(label).font(AirType.caption).foregroundStyle(.secondary)
                Spacer()
                Text(valueText).font(AirType.caption.monospacedDigit()).foregroundStyle(.secondary)
            }
            Slider(value: value, in: range)
                .controlSize(.small)
        }
    }

    private var statusBar: some View {
        HStack(spacing: 10) {
            let crop = model.document.state.cropRect
            Text("\(Int(crop.width)) × \(Int(crop.height)) px")
                .font(AirType.captionMedium.monospacedDigit())
                .padding(.horizontal, 9)
                .padding(.vertical, 3)
                .background(AirTheme.trayFill(scheme), in: Capsule())
            Text("\(model.document.state.layers.count) 个标注图层")
                .font(AirType.caption)
                .foregroundStyle(.secondary)
            if let msg = model.statusMessage {
                Text("·  \(msg)")
                    .font(AirType.captionMedium)
                    .foregroundStyle(AirTheme.glacialBlue)
                    .lineLimit(1)
            }
            Spacer(minLength: 8)

            if model.hasEditsToCompare {
                AirIconButton(
                    icon: model.showOriginalPreview ? "eye.fill" : "eye",
                    title: model.showOriginalPreview ? "恢复显示编辑效果" : "对比未标注原图",
                    isSelected: model.showOriginalPreview,
                    size: CGSize(width: 26, height: 26)
                ) {
                    withAnimation(AirTheme.gentleEase) {
                        model.showOriginalPreview.toggle()
                    }
                }
            }

            HStack(spacing: 2) {
                zoomModePill(id: "fit", title: "适应", active: model.zoomMode == .fitWindow, helpText: "完整适应窗口 (⌘0)") {
                    model.setZoomMode(.fitWindow)
                }
                .keyboardShortcut("0", modifiers: .command)

                zoomModePill(id: "width", title: "适宽", active: model.zoomMode == .fitWidth, helpText: "铺满画布宽度，适合长截图阅读 (⌘9)") {
                    model.setZoomMode(.fitWidth)
                }
                .keyboardShortcut("9", modifiers: .command)

                zoomModePill(
                    id: "actual",
                    title: "1:1",
                    active: { if case .custom(let v) = model.zoomMode { return abs(v - 1.0) < 0.01 }; return false }(),
                    helpText: "实际逻辑大小 100% (⌘1)"
                ) {
                    model.setCustomZoom(1.0)
                }
                .keyboardShortcut("1", modifiers: .command)
            }
            .padding(2.5)
            .background(AirTheme.trayFill(scheme), in: RoundedRectangle(cornerRadius: 8, style: .continuous))

            HStack(spacing: 5) {
                AirIconButton(icon: "minus.magnifyingglass", title: "缩小 (⌘-)", size: CGSize(width: 26, height: 26)) {
                    model.stepZoom(zoomingIn: false)
                }
                .keyboardShortcut("-", modifiers: .command)

                Slider(
                    value: Binding(
                        get: { model.zoom },
                        set: { model.setCustomZoom($0) }
                    ),
                    in: PreviewZoomCalculator.minZoom...PreviewZoomCalculator.maxZoom
                )
                .controlSize(.small)
                .frame(width: 100)

                AirIconButton(icon: "plus.magnifyingglass", title: "放大 (⌘+)", size: CGSize(width: 26, height: 26)) {
                    model.stepZoom(zoomingIn: true)
                }
                .keyboardShortcut("=", modifiers: .command)

                Menu {
                    Button("适应窗口 (⌘0)") { model.setZoomMode(.fitWindow) }
                    Button("适应宽度 (⌘9)") { model.setZoomMode(.fitWidth) }
                    Button("实际大小 100% (⌘1)") { model.setCustomZoom(1.0) }
                    Divider()
                    ForEach([0.25, 0.50, 0.75, 1.50, 2.00, 3.00, 4.00], id: \.self) { level in
                        Button("\(Int(level * 100))%") { model.setCustomZoom(level) }
                    }
                } label: {
                    Text("\(Int((model.zoom * 100).rounded()))%")
                        .font(AirType.captionMedium.monospacedDigit())
                        .frame(width: 50, height: 24)
                        .background(AirTheme.trayFill(scheme), in: RoundedRectangle(cornerRadius: 6.5, style: .continuous))
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .help("缩放比例预设（支持触控板双指捏合、⌘+滚轮缩放与空格拖动画布）")
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(.bar)
    }

    private func zoomModePill(id: String, title: String, active: Bool, helpText: String, action: @escaping () -> Void) -> some View {
        Button {
            withAnimation(AirTheme.quickSpring) { action() }
        } label: {
            Text(title)
                .font(.system(size: 12, weight: active ? .semibold : .medium))
                .foregroundStyle(active ? AirTheme.glacialBlue : .secondary)
                .padding(.horizontal, 8)
                .frame(height: 22)
                .background {
                    if active {
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(scheme == .dark ? AirTheme.glacialBlue.opacity(0.24) : Color.white)
                            .shadow(color: Color.black.opacity(scheme == .dark ? 0.22 : 0.08), radius: 2, y: 1)
                            .matchedGeometryEffect(id: "editor-zoom-pill", in: zoomPillNS)
                    }
                }
        }
        .buttonStyle(.plain)
        .help(helpText)
    }
}

/// AppKit scrollable & zoomable studio canvas that renders in true source-pixel space,
/// auto-fits to viewport, and supports pinch-to-zoom, ⌘+scroll zoom, and Space+drag panning.
private struct ScrollableEditorCanvas: NSViewRepresentable {
    let model: ImageEditorModel
    let documentVersion: Int
    let zoom: Double
    let zoomMode: PreviewZoomMode
    let showOriginalPreview: Bool
    let selectedLayerID: UUID?
    let pendingSuggestionCount: Int

    private static let studioCanvasColor = NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(srgbRed: 0.10, green: 0.11, blue: 0.14, alpha: 1.0)
            : NSColor(srgbRed: 0.92, green: 0.935, blue: 0.955, alpha: 1.0)
    }

    final class Coordinator: NSObject {
        var frameObserver: NSObjectProtocol?
        weak var canvas: EditorDocumentView?
        weak var scrollView: NSScrollView?

        deinit {
            if let frameObserver {
                NotificationCenter.default.removeObserver(frameObserver)
            }
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = true
        scroll.backgroundColor = Self.studioCanvasColor
        scroll.contentView.postsFrameChangedNotifications = true

        let canvas = EditorDocumentView(model: model)
        scroll.documentView = canvas
        context.coordinator.canvas = canvas
        context.coordinator.scrollView = scroll

        context.coordinator.frameObserver = NotificationCenter.default.addObserver(
            forName: NSView.frameDidChangeNotification,
            object: scroll.contentView,
            queue: .main
        ) { [weak scroll, weak canvas] _ in
            Task { @MainActor in
                guard let scroll, let canvas else { return }
                canvas.handleViewportChanged(scroll.contentView.bounds.size)
            }
        }
        return scroll
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        _ = (documentVersion, zoom, zoomMode, showOriginalPreview, selectedLayerID, pendingSuggestionCount)
        guard let canvas = scrollView.documentView as? EditorDocumentView else { return }
        canvas.syncWithModel()
    }
}

@MainActor
private final class EditorDocumentView: NSView, NSTextFieldDelegate {
    private let model: ImageEditorModel
    private var previewLayer: AnnotationLayer?
    private var dragStart: CGPoint?
    private var dragPoints: [CGPoint] = []
    private var movingLayerOrig: AnnotationLayer?
    private var resizingLayerHandle: AnnotationLayer.ControlHandle?
    private var textField: NSTextField?
    private var textPixelOrigin: CGPoint?
    private var editingTextLayerID: UUID?
    private var editingTextLayerIsCallout = false
    private var editingTextLayerFontSize: CGFloat?
    private var editingTextLayerColor: AnnotationColor?
    private var cachedComposite: CGImage?
    private var cachedOriginal: CGImage?
    private var cachedVersion: Int = -1

    private var isSpaceHeld = false
    private var isPanning = false
    private var panStartScreen: NSPoint = .zero
    private var panStartClipOrigin: NSPoint = .zero

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    init(model: ImageEditorModel) {
        self.model = model
        super.init(frame: .zero)
        wantsLayer = true
        syncWithModel()
    }

    required init?(coder: NSCoder) { nil }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        Task { @MainActor [weak self] in
            guard let self, let scroll = self.enclosingScrollView else { return }
            self.handleViewportChanged(scroll.contentView.bounds.size)
        }
    }

    private var scaleToView: CGFloat {
        CGFloat(model.zoom) / max(1, model.document.sourceScale)
    }

    private var margin: CGFloat { PreviewZoomCalculator.defaultMargin }

    private var activeImage: CGImage {
        if model.showOriginalPreview {
            return cachedOriginal ?? model.document.sourceImage
        }
        return cachedComposite ?? model.document.sourceImage
    }

    func handleViewportChanged(_ viewportSize: CGSize) {
        guard viewportSize.width >= 120, viewportSize.height >= 120 else { return }
        refreshCachedImagesIfNeeded()
        let img = activeImage
        model.applyViewportLayout(
            viewportSize: viewportSize,
            imagePixelSize: CGSize(width: img.width, height: img.height)
        )
        syncWithModel()
    }

    private func refreshCachedImagesIfNeeded() {
        if cachedVersion != model.document.version {
            cachedComposite = model.renderPreviewImage()
            cachedOriginal = model.renderOriginalPreviewImage()
            cachedVersion = model.document.version
        }
    }

    func syncWithModel() {
        let versionChanged = cachedVersion != model.document.version
        refreshCachedImagesIfNeeded()
        let img = activeImage
        let viewport = enclosingScrollView?.contentView.bounds.size ?? NSSize(width: 840, height: 640)
        if (!model.hasInitializedFit || versionChanged) && viewport.width >= 120 && viewport.height >= 120 {
            model.applyViewportLayout(
                viewportSize: viewport,
                imagePixelSize: CGSize(width: img.width, height: img.height)
            )
        }

        let contentW = CGFloat(img.width) * scaleToView + margin * 2
        let contentH = CGFloat(img.height) * scaleToView + margin * 2
        let nextSize = NSSize(
            width: max(contentW, viewport.width).rounded(),
            height: max(contentH, viewport.height).rounded()
        )
        if frame.size != nextSize {
            setFrameSize(nextSize)
        }
        if model.pendingScrollToTop, let clip = enclosingScrollView?.contentView {
            model.pendingScrollToTop = false
            let topX = max(0, ((nextSize.width - viewport.width) / 2).rounded())
            clip.scroll(to: NSPoint(x: topX, y: 0))
            enclosingScrollView?.reflectScrolledClipView(clip)
        }
        needsDisplay = true
    }

    private var imageViewRect: CGRect {
        let img = activeImage
        let w = (CGFloat(img.width) * scaleToView).rounded()
        let h = (CGFloat(img.height) * scaleToView).rounded()
        let x = max(margin, ((bounds.width - w) / 2).rounded())
        let y = max(margin, ((bounds.height - h) / 2).rounded())
        return CGRect(x: x, y: y, width: w, height: h)
    }

    private var beautifyPaddingPixels: CGFloat {
        model.document.state.beautify.enabled && !model.showOriginalPreview ? model.document.state.beautify.padding : 0
    }

    /// Maps view point into cropped source-pixel space, accounting for Beautify canvas padding.
    private func toSourcePixel(_ pt: CGPoint) -> CGPoint {
        let rect = imageViewRect
        let crop = model.document.state.cropRect
        let pad = beautifyPaddingPixels
        let px = (pt.x - rect.minX) / max(0.01, scaleToView) - pad + crop.minX
        let py = (pt.y - rect.minY) / max(0.01, scaleToView) - pad + crop.minY
        return CGPoint(x: px, y: py)
    }

    private func toViewRect(_ pixelRect: CGRect) -> CGRect {
        let rect = imageViewRect
        let crop = model.document.state.cropRect
        let pad = beautifyPaddingPixels
        return CGRect(
            x: rect.minX + (pixelRect.minX - crop.minX + pad) * scaleToView,
            y: rect.minY + (pixelRect.minY - crop.minY + pad) * scaleToView,
            width: pixelRect.width * scaleToView,
            height: pixelRect.height * scaleToView
        )
    }

    private func drawTransparencyCheckerboard(in rect: CGRect, context: CGContext) {
        let tile: CGFloat = 10
        let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let c1 = isDark ? NSColor(white: 0.16, alpha: 1).cgColor : NSColor(white: 0.96, alpha: 1).cgColor
        let c2 = isDark ? NSColor(white: 0.21, alpha: 1).cgColor : NSColor(white: 0.88, alpha: 1).cgColor
        context.saveGState()
        context.clip(to: rect)
        context.setFillColor(c1)
        context.fill(rect)
        context.setFillColor(c2)
        var y = rect.minY
        var row = 0
        while y < rect.maxY {
            var x = rect.minX + (row % 2 == 0 ? 0 : tile)
            while x < rect.maxX {
                context.fill(CGRect(x: x, y: y, width: tile, height: tile))
                x += tile * 2
            }
            y += tile
            row += 1
        }
        context.restoreGState()
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        let drawRect = imageViewRect
        let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let needsChecker = model.document.state.beautify.enabled
            && !model.showOriginalPreview
            && model.document.state.beautify.background == .transparent

        // Subtle studio artboard shadow so white screenshots stand out cleanly from the canvas.
        context.saveGState()
        let shadowColor = NSColor.black.withAlphaComponent(isDark ? 0.50 : 0.16).cgColor
        context.setShadow(offset: CGSize(width: 0, height: -6), blur: 20, color: shadowColor)
        context.setFillColor(needsChecker ? NSColor.clear.cgColor : (isDark ? NSColor(white: 0.14, alpha: 1).cgColor : NSColor.white.cgColor))
        context.fill(drawRect)
        context.restoreGState()

        if needsChecker {
            drawTransparencyCheckerboard(in: drawRect, context: context)
        }

        let img = activeImage
        context.saveGState()
        context.translateBy(x: 0, y: drawRect.minY + drawRect.maxY)
        context.scaleBy(x: 1, y: -1)
        context.interpolationQuality = scaleToView >= 1.5 ? .none : .high
        context.draw(img, in: drawRect)
        context.restoreGState()

        // Crisp 1px framing hairline around the screenshot.
        let frameBorder = NSBezierPath(rect: drawRect.insetBy(dx: 0.5, dy: 0.5))
        (isDark ? NSColor.white.withAlphaComponent(0.12) : NSColor.black.withAlphaComponent(0.10)).setStroke()
        frameBorder.lineWidth = 1
        frameBorder.stroke()

        if model.showOriginalPreview { return }

        // Draw live drag preview overlay & selection outline.
        if let previewLayer {
            context.saveGState()
            let crop = model.document.state.cropRect
            let pad = beautifyPaddingPixels
            let contentClip = CGRect(
                x: drawRect.minX + pad * scaleToView,
                y: drawRect.minY + pad * scaleToView,
                width: crop.width * scaleToView,
                height: crop.height * scaleToView
            )
            context.clip(to: contentClip)
            context.translateBy(
                x: drawRect.minX + (pad - crop.minX) * scaleToView,
                y: drawRect.minY + (pad - crop.minY) * scaleToView
            )
            context.scaleBy(x: scaleToView, y: scaleToView)
            ImageDocument.draw(layer: previewLayer, stepIndex: model.document.state.layers.count + 1,
                               in: context, sourceImage: model.document.sourceImage)
            context.restoreGState()
        }

        if let selID = model.selectedLayerID,
           let layer = model.document.state.layers.first(where: { $0.id == selID }) {
            let box = toViewRect(layer.boundingBox)
            NSColor.systemBlue.setStroke()
            let path = NSBezierPath(rect: box)
            path.lineWidth = 1.5
            path.setLineDash([4, 3], count: 2, phase: 0)
            path.stroke()

            let handleR: CGFloat = 5.0
            for item in layer.controlHandles {
                let viewPt = toViewRect(CGRect(origin: item.point, size: .zero)).origin
                let hRect = CGRect(x: viewPt.x - handleR, y: viewPt.y - handleR, width: handleR * 2, height: handleR * 2)
                let circle = NSBezierPath(ovalIn: hRect)
                NSColor.white.setFill()
                circle.fill()
                NSColor.systemBlue.setStroke()
                circle.lineWidth = 1.8
                circle.stroke()
            }
        }

        for suggestion in model.pendingSuggestions {
            let box = toViewRect(suggestion.rect)
            (suggestion.selected ? NSColor.systemOrange : NSColor.systemGray).withAlphaComponent(0.28).setFill()
            box.fill()
            (suggestion.selected ? NSColor.systemOrange : NSColor.systemGray).setStroke()
            NSBezierPath(rect: box).stroke()
        }
    }

    private func zoomAround(windowPoint: NSPoint, factor: Double) {
        guard let scroll = enclosingScrollView else {
            model.setCustomZoom(model.zoom * factor)
            return
        }
        let clip = scroll.contentView
        let clipPt = clip.convert(windowPoint, from: nil)
        let docPt = convert(windowPoint, from: nil)
        let oldRect = imageViewRect
        let fracX = oldRect.width > 0 ? (docPt.x - oldRect.minX) / oldRect.width : 0.5
        let fracY = oldRect.height > 0 ? (docPt.y - oldRect.minY) / oldRect.height : 0.5

        let target = PreviewZoomCalculator.clamp(model.zoom * factor)
        guard abs(target - model.zoom) > 0.001 else { return }
        model.setCustomZoom(target)
        syncWithModel()

        let newRect = imageViewRect
        let targetDocX = newRect.minX + fracX * newRect.width
        let targetDocY = newRect.minY + fracY * newRect.height
        let maxX = max(0, bounds.width - clip.bounds.width)
        let maxY = max(0, bounds.height - clip.bounds.height)
        let nextOrigin = NSPoint(
            x: min(max(0, (targetDocX - clipPt.x).rounded()), maxX),
            y: min(max(0, (targetDocY - clipPt.y).rounded()), maxY)
        )
        clip.scroll(to: nextOrigin)
        scroll.reflectScrolledClipView(clip)
    }

    override func magnify(with event: NSEvent) {
        let factor = max(0.5, 1.0 + Double(event.magnification))
        zoomAround(windowPoint: event.locationInWindow, factor: factor)
    }

    override func scrollWheel(with event: NSEvent) {
        if event.modifierFlags.contains(.command) {
            let delta = Double(event.scrollingDeltaY)
            if abs(delta) > 0.01 {
                let factor = delta > 0 ? 1.0 + min(0.25, delta * 0.015) : 1.0 / (1.0 + min(0.25, -delta * 0.015))
                zoomAround(windowPoint: event.locationInWindow, factor: factor)
                return
            }
        }
        super.scrollWheel(with: event)
    }

    private func beginPan(with event: NSEvent) {
        guard let clip = enclosingScrollView?.contentView else { return }
        isPanning = true
        panStartScreen = NSEvent.mouseLocation
        panStartClipOrigin = clip.bounds.origin
        NSCursor.closedHand.set()
    }

    private func updatePan() {
        guard isPanning, let scroll = enclosingScrollView else { return }
        let clip = scroll.contentView
        let cur = NSEvent.mouseLocation
        let dx = cur.x - panStartScreen.x
        let dy = cur.y - panStartScreen.y
        let maxX = max(0, bounds.width - clip.bounds.width)
        let maxY = max(0, bounds.height - clip.bounds.height)
        // `isFlipped == true`, while NSEvent.mouseLocation has +Y upward.
        let nextOrigin = NSPoint(
            x: min(max(0, (panStartClipOrigin.x - dx).rounded()), maxX),
            y: min(max(0, (panStartClipOrigin.y + dy).rounded()), maxY)
        )
        clip.scroll(to: nextOrigin)
        scroll.reflectScrolledClipView(clip)
    }

    private func endPan() {
        isPanning = false
        if isSpaceHeld {
            NSCursor.openHand.set()
        } else {
            NSCursor.arrow.set()
        }
    }

    override func otherMouseDown(with event: NSEvent) {
        beginPan(with: event)
    }

    override func otherMouseDragged(with event: NSEvent) {
        updatePan()
    }

    override func otherMouseUp(with event: NSEvent) {
        endPan()
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        if isSpaceHeld {
            beginPan(with: event)
            return
        }
        if model.showOriginalPreview { return }

        let pt = convert(event.locationInWindow, from: nil)
        if finishText(commit: true) { return }

        if !model.pendingSuggestions.isEmpty {
            if let idx = model.pendingSuggestions.firstIndex(where: { toViewRect($0.rect).contains(pt) }) {
                model.pendingSuggestions[idx].selected.toggle()
                needsDisplay = true
                return
            }
        }

        let px = toSourcePixel(pt)
        let hitTolerance = 16 / max(0.01, scaleToView)

        // First: check control handles on the currently selected layer (in ANY tool!)
        if let selID = model.selectedLayerID,
           let selected = model.document.state.layers.first(where: { $0.id == selID }),
           let handle = selected.hitTestHandle(px, tolerance: hitTolerance) {
            movingLayerOrig = selected
            resizingLayerHandle = handle
            dragStart = px
            needsDisplay = true
            return
        }

        let hitLayer = model.document.state.layers.reversed().first(where: { $0.hitTest(px, tolerance: hitTolerance) })

        // Double-click any existing text / callout layer to re-edit in place in ANY tool!
        if event.clickCount == 2, let hitLayer, isEditableTextLayer(hitLayer) {
            beginEditingExistingTextLayer(hitLayer)
            return
        }

        // Direct layer drag without switching tools when holding Option (⌥) or clicking the selected layer.
        let wantsDirectLayerDrag = model.tool == .move
            || event.modifierFlags.contains(.option)
            || (hitLayer != nil && hitLayer?.id == model.selectedLayerID)

        if wantsDirectLayerDrag, let hitLayer {
            model.selectedLayerID = hitLayer.id
            model.color = hitLayer.color
            movingLayerOrig = hitLayer
            resizingLayerHandle = hitLayer.hitTestHandle(px, tolerance: hitTolerance)
            dragStart = px
            needsDisplay = true
            return
        }

        if model.tool == .move {
            model.selectedLayerID = nil
            if event.clickCount == 2 {
                if model.zoomMode == .fitWindow {
                    model.setCustomZoom(1.0)
                } else {
                    model.setZoomMode(.fitWindow)
                }
                return
            }
            // Dragging empty canvas in Move tool pans smoothly when zoomed in.
            beginPan(with: event)
            needsDisplay = true
            return
        }

        if model.tool == .stepNumber {
            let layer = AnnotationLayer(shape: .stepNumber(px), color: model.color, strokeWidth: model.stroke.points * model.document.sourceScale)
            model.document.appendLayer(layer)
            syncWithModel()
            return
        }

        if model.tool == .stamp {
            let layer = AnnotationLayer(
                shape: .stamp(kind: model.stampKind, center: px),
                color: model.color,
                strokeWidth: model.stroke.points * model.document.sourceScale
            )
            model.document.appendLayer(layer)
            syncWithModel()
            return
        }

        if model.tool.isTextBased {
            beginText(at: pt, pixelOrigin: px)
            return
        }

        dragStart = px
        dragPoints = [px]
    }

    override func mouseDragged(with event: NSEvent) {
        if isPanning {
            updatePan()
            return
        }
        guard let start = dragStart else { return }
        let pt = convert(event.locationInWindow, from: nil)
        let end = toSourcePixel(pt)

        if let orig = movingLayerOrig {
            if let handle = resizingLayerHandle {
                let updated = orig.resized(handle: handle, to: end, shiftSnap: event.modifierFlags.contains(.shift))
                model.document.updateLayer(updated)
            } else {
                let moved = orig.translated(dx: end.x - start.x, dy: end.y - start.y)
                model.document.updateLayer(moved)
            }
            syncWithModel()
            return
        }

        let shiftHeld = event.modifierFlags.contains(.shift)
        let rect: CGRect = {
            if shiftHeld && (model.tool == .rectangle || model.tool == .ellipse) {
                let dx = end.x - start.x
                let dy = end.y - start.y
                let side = max(abs(dx), abs(dy))
                let target = CGPoint(x: start.x + (dx >= 0 ? side : -side), y: start.y + (dy >= 0 ? side : -side))
                return CGRect(spanning: start, target)
            }
            return CGRect(spanning: start, end)
        }()
        let snappedEnd: CGPoint = {
            guard shiftHeld && (model.tool == .line || model.tool == .arrow) else { return end }
            let dx = end.x - start.x
            let dy = end.y - start.y
            let dist = hypot(dx, dy)
            let angle = (atan2(dy, dx) / (.pi / 4)).rounded() * (.pi / 4)
            return CGPoint(x: start.x + cos(angle) * dist, y: start.y + sin(angle) * dist)
        }()
        let sw = model.stroke.points * model.document.sourceScale
        let shape: AnnotationLayer.Shape?
        switch model.tool {
        case .arrow: shape = hypot(snappedEnd.x - start.x, snappedEnd.y - start.y) >= 6 ? .arrow(start: start, tip: snappedEnd) : nil
        case .line: shape = hypot(snappedEnd.x - start.x, snappedEnd.y - start.y) >= 6 ? .line(start: start, end: snappedEnd) : nil
        case .rectangle: shape = rect.width >= 4 && rect.height >= 4 ? .rectangle(rect) : nil
        case .ellipse: shape = rect.width >= 4 && rect.height >= 4 ? .ellipse(rect) : nil
        case .spotlight: shape = rect.width >= 8 && rect.height >= 8 ? .spotlight(rect) : nil
        case .loupe:
            let radius = hypot(end.x - start.x, end.y - start.y)
            shape = radius >= 18 * model.document.sourceScale
                ? .loupe(center: start, radius: radius, magnification: 2.0) : nil
        case .solidRedact: shape = rect.width >= 4 && rect.height >= 4 ? .solidRedact(rect) : nil
        case .blur: shape = rect.width >= 4 && rect.height >= 4 ? .blur(rect: rect, radius: max(10, 9 * model.document.sourceScale)) : nil
        case .mosaic: shape = rect.width >= 4 && rect.height >= 4 ? .mosaic(rect: rect, blockSize: max(12, 11 * model.document.sourceScale)) : nil
        case .brush:
            dragPoints.append(end)
            shape = dragPoints.count >= 2 ? .brush(dragPoints) : nil
        case .highlighter:
            dragPoints.append(end)
            shape = dragPoints.count >= 2 ? .highlighter(dragPoints) : nil
        default:
            shape = nil
        }
        previewLayer = shape.map { AnnotationLayer(shape: $0, color: model.color, strokeWidth: sw) }
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        if isPanning {
            endPan()
            return
        }
        if let previewLayer {
            model.document.appendLayer(previewLayer)
            self.previewLayer = nil
            syncWithModel()
        }
        dragStart = nil
        dragPoints.removeAll()
        movingLayerOrig = nil
        resizingLayerHandle = nil
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 49 && textField == nil { // Space to pan
            if !isSpaceHeld {
                isSpaceHeld = true
                NSCursor.openHand.set()
            }
            return
        }
        if event.keyCode == 51 || event.keyCode == 117 { // Backspace / Delete
            model.deleteSelectedLayer()
            syncWithModel()
            return
        }
        if textField == nil, [123, 124, 125, 126].contains(event.keyCode),
           let selID = model.selectedLayerID,
           let layer = model.document.state.layers.first(where: { $0.id == selID }) {
            let step: CGFloat = (event.modifierFlags.contains(.shift) ? 10 : 1) * model.document.sourceScale
            let dx: CGFloat = event.keyCode == 123 ? -step : event.keyCode == 124 ? step : 0
            let dy: CGFloat = event.keyCode == 126 ? -step : event.keyCode == 125 ? step : 0
            model.document.updateLayer(layer.translated(dx: dx, dy: dy))
            syncWithModel()
            return
        }
        super.keyDown(with: event)
    }

    override func keyUp(with event: NSEvent) {
        if event.keyCode == 49 {
            isSpaceHeld = false
            if !isPanning { NSCursor.arrow.set() }
            return
        }
        super.keyUp(with: event)
    }

    private func isEditableTextLayer(_ layer: AnnotationLayer) -> Bool {
        switch layer.shape {
        case .text, .callout: return true
        default: return false
        }
    }

    private func beginEditingExistingTextLayer(_ layer: AnnotationLayer) {
        let initialText: String
        let origin: CGPoint
        let fontSize: CGFloat
        let isCallout: Bool
        switch layer.shape {
        case .text(let content, let o, let fs):
            initialText = content; origin = o; fontSize = fs; isCallout = false
        case .callout(let content, let o, let fs):
            initialText = content; origin = o; fontSize = fs; isCallout = true
        default:
            return
        }
        model.selectedLayerID = layer.id
        model.color = layer.color
        editingTextLayerID = layer.id
        editingTextLayerIsCallout = isCallout
        editingTextLayerFontSize = fontSize
        editingTextLayerColor = layer.color
        let viewOrigin = toViewRect(CGRect(origin: origin, size: .zero)).origin
        presentTextField(
            at: viewOrigin,
            pixelOrigin: origin,
            initialText: initialText,
            isCallout: isCallout,
            color: layer.color,
            pixelFontSize: fontSize
        )
    }

    private func beginText(at viewPt: CGPoint, pixelOrigin: CGPoint) {
        editingTextLayerID = nil
        editingTextLayerIsCallout = model.tool == .callout
        editingTextLayerFontSize = nil
        editingTextLayerColor = nil
        presentTextField(
            at: viewPt,
            pixelOrigin: pixelOrigin,
            initialText: "",
            isCallout: model.tool == .callout,
            color: model.color,
            pixelFontSize: model.fontSize.points * model.document.sourceScale
        )
    }

    private func presentTextField(
        at viewPt: CGPoint,
        pixelOrigin: CGPoint,
        initialText: String,
        isCallout: Bool,
        color: AnnotationColor,
        pixelFontSize: CGFloat
    ) {
        let viewFont = max(12, pixelFontSize * scaleToView)
        let field = NSTextField(frame: CGRect(x: viewPt.x, y: viewPt.y, width: 260, height: max(26, viewFont * 1.45)))
        field.stringValue = initialText
        field.placeholderString = isCallout ? "输入批注标签，回车添加" : "输入文字，回车添加"
        field.font = .systemFont(ofSize: viewFont, weight: .semibold)
        if isCallout {
            field.textColor = (color == .white || color == .yellow) ? .black : .white
            field.backgroundColor = color.nsColor
        } else {
            field.textColor = color.nsColor
            field.backgroundColor = NSColor.black.withAlphaComponent(0.35)
        }
        field.drawsBackground = true
        field.isBezeled = false
        field.delegate = self
        textField = field
        textPixelOrigin = pixelOrigin
        addSubview(field)
        window?.makeFirstResponder(field)
        field.currentEditor()?.selectAll(nil)
    }

    @discardableResult
    private func finishText(commit: Bool) -> Bool {
        guard let field = textField, let origin = textPixelOrigin else { return false }
        let value = (field.currentEditor()?.string ?? field.stringValue).trimmingCharacters(in: .whitespacesAndNewlines)
        let existingID = editingTextLayerID
        let isCallout = editingTextLayerIsCallout
        let preservedFont = editingTextLayerFontSize ?? (model.fontSize.points * model.document.sourceScale)
        let preservedColor = editingTextLayerColor ?? model.color
        textField = nil
        textPixelOrigin = nil
        editingTextLayerID = nil
        editingTextLayerFontSize = nil
        editingTextLayerColor = nil
        window?.makeFirstResponder(self)
        field.removeFromSuperview()
        if commit {
            if let existingID {
                if value.isEmpty {
                    model.document.removeLayer(id: existingID)
                    model.selectedLayerID = nil
                } else if var existing = model.document.state.layers.first(where: { $0.id == existingID }) {
                    existing.shape = isCallout
                        ? .callout(content: value, origin: origin, fontSize: preservedFont)
                        : .text(content: value, origin: origin, fontSize: preservedFont)
                    existing.color = preservedColor
                    model.document.updateLayer(existing)
                }
                syncWithModel()
            } else if !value.isEmpty {
                let shape: AnnotationLayer.Shape = isCallout
                    ? .callout(content: value, origin: origin, fontSize: preservedFont)
                    : .text(content: value, origin: origin, fontSize: preservedFont)
                let layer = AnnotationLayer(
                    shape: shape,
                    color: model.color,
                    strokeWidth: model.stroke.points * model.document.sourceScale
                )
                model.document.appendLayer(layer)
                syncWithModel()
            }
        }
        return true
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        if selector == #selector(insertNewline(_:)) { return finishText(commit: true) }
        if selector == #selector(cancelOperation(_:)) { return finishText(commit: false) }
        return false
    }
}

// MARK: - Feedback Bundle Sheet

private struct FeedbackBundleSheet: View {
    @Bindable var model: ImageEditorModel
    @State private var draft: FeedbackDraft
    @State private var feedbackNotice: String?

    init(model: ImageEditorModel) {
        self.model = model
        _draft = State(initialValue: FeedbackDraft(
            appName: model.document.sourceAppName,
            appVersion: model.document.sourceAppVersion
        ))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("导出问题反馈包").font(.title3.weight(.semibold))
            TextField("问题标题（可选）", text: $draft.title)

            Group {
                Text("现象").font(.caption).foregroundStyle(.secondary)
                TextEditor(text: $draft.symptom).frame(height: 58)
                    .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(.primary.opacity(0.15)))
                Text("复现步骤").font(.caption).foregroundStyle(.secondary)
                TextEditor(text: $draft.reproSteps).frame(height: 68)
                    .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(.primary.opacity(0.15)))
                Text("预期结果").font(.caption).foregroundStyle(.secondary)
                TextEditor(text: $draft.expectedResult).frame(height: 48)
                    .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(.primary.opacity(0.15)))
            }

            GroupBox("附带环境信息（默认精简，仅写入已勾选字段）") {
                VStack(alignment: .leading, spacing: 6) {
                    Toggle("来源应用名\(draft.appName.map { "（\($0)）" } ?? "（无）")", isOn: $draft.includeAppName)
                        .disabled(draft.appName == nil)
                    Toggle("应用版本\(draft.appVersion.map { "（\($0)）" } ?? "（无）")", isOn: $draft.includeAppVersion)
                        .disabled(draft.appVersion == nil)
                    Toggle("macOS 系统版本", isOn: $draft.includeOSVersion)
                    Toggle("记录时间戳", isOn: $draft.includeTimestamp)
                }
                .padding(4)
            }

            if let feedbackNotice {
                Text(feedbackNotice).font(.caption).foregroundStyle(.secondary)
            }

            HStack {
                Button("复制 Markdown 文本") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(draft.renderMarkdown(), forType: .string)
                    feedbackNotice = "已复制 Markdown 报告。"
                }
                Spacer()
                Button("取消") { model.showFeedbackSheet = false }
                Button("导出 ZIP…") { exportZip() }
                Button("导出文件夹…") { exportFolder() }
                    .buttonStyle(.borderedProminent)
            }
        }
        .padding(18)
        .frame(width: 500)
    }

    private func exportFolder() {
        guard let img = try? model.document.renderComposite(scale: model.exportScale),
              let png = try? ImageDocument.pngData(img) else { return }
        let panel = NSSavePanel()
        panel.title = "导出反馈包文件夹"
        panel.nameFieldStringValue = ImageDocument.formatFilename(template: "反馈包-{date}-{time}")
        panel.canCreateDirectories = true
        AirTheme.presentDialog(panel) { res in
            guard res == .OK, let url = panel.url else { return }
            do {
                _ = try FeedbackBundleExporter.exportFolder(draft: draft, pngData: png, to: url)
                model.statusMessage = "已导出反馈包：\(url.lastPathComponent)"
                model.showFeedbackSheet = false
            } catch {
                feedbackNotice = "导出失败：\(error.localizedDescription)"
            }
        }
    }

    private func exportZip() {
        guard let img = try? model.document.renderComposite(scale: model.exportScale),
              let png = try? ImageDocument.pngData(img) else { return }
        let panel = NSSavePanel()
        panel.title = "导出反馈包 ZIP"
        panel.allowedContentTypes = [.zip]
        panel.nameFieldStringValue = ImageDocument.formatFilename(template: "反馈包-{date}-{time}") + ".zip"
        AirTheme.presentDialog(panel) { res in
            guard res == .OK, let url = panel.url else { return }
            do {
                _ = try FeedbackBundleExporter.exportZip(draft: draft, pngData: png, to: url)
                model.statusMessage = "已导出 ZIP 反馈包：\(url.lastPathComponent)"
                model.showFeedbackSheet = false
            } catch {
                feedbackNotice = "导出失败：\(error.localizedDescription)"
            }
        }
    }
}

// MARK: - Screenshot Diff Sheet

private enum DiffViewMode: Int, CaseIterable, Identifiable {
    case highlight = 0
    case overlay = 1
    case curtain = 2
    case sideBySide = 3

    var id: Int { rawValue }
    var title: String {
        switch self {
        case .highlight: "差异高亮"
        case .overlay: "叠加透明"
        case .curtain: "卷帘对比"
        case .sideBySide: "并排对比"
        }
    }
}

private struct ScreenshotDiffSheet: View {
    @Bindable var model: ImageEditorModel
    @State private var viewMode: DiffViewMode = .highlight
    @State private var overlayOpacity: Double = 0.5
    @State private var curtainRatio: CGFloat = 0.5
    @State private var isDropTargeted = false

    var body: some View {
        VStack(spacing: 12) {
            headerBar

            if let err = model.diffErrorMessage {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(AirTheme.adaptiveAmber)
                    Text(err)
                        .font(.caption)
                        .foregroundStyle(AirTheme.adaptiveAmber)
                    Spacer()
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .background(AirTheme.adaptiveAmber.opacity(0.14), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            }

            if let res = model.diffResult, let base = model.diffBaseline {
                metricsAndControlsBar(result: res, baseline: base)
                diffStage(result: res, baseline: base)
            } else {
                emptyBaselineDropzone
            }

            footerBar
        }
        .padding(16)
        .frame(width: 920, height: 660)
        .overlay {
            if isDropTargeted {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(AirTheme.glacialBlue, style: StrokeStyle(lineWidth: 2.5, dash: [8, 5]))
                    .background(AirTheme.glacialBlue.opacity(0.08), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay(
                        Label("松手导入基准图（支持 PNG / JPG / WebP / PSD）", systemImage: "doc.badge.plus")
                            .font(.headline)
                            .foregroundStyle(AirTheme.glacialBlue)
                            .padding(.horizontal, 16)
                            .padding(.vertical, 10)
                            .background(.regularMaterial, in: Capsule())
                    )
                    .padding(8)
                    .allowsHitTesting(false)
            }
        }
        .onDrop(of: [.fileURL], isTargeted: $isDropTargeted) { providers in
            handleFileDrop(providers)
        }
    }

    private var headerBar: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text("截图差异对比").font(.title3.weight(.semibold))
                if let base = model.diffBaseline {
                    Text("基准：\(base.sourceName ?? "已存基准图")（\(base.image.width) × \(base.image.height) px）")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }
            Spacer()

            Button {
                model.importBaselineFromFile(openDiffAfter: true)
            } label: {
                Label(model.diffBaseline == nil ? "导入基准图 (PNG / PSD)…" : "更换基准图…", systemImage: "folder.badge.plus")
            }
            .controlSize(.small)

            Picker("视图", selection: $viewMode) {
                ForEach(DiffViewMode.allCases) { mode in
                    Text(mode.title).tag(mode)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(width: 280)
        }
    }

    private func metricsAndControlsBar(result res: DiffResult, baseline: DiffBaseline) -> some View {
        HStack(spacing: 12) {
            Label(
                "差异像素：\(res.changedPixels) / \(res.totalPixels)（\(res.diffPercentString)）",
                systemImage: res.changedPixels == 0 ? "checkmark.circle.fill" : "exclamationmark.circle.fill"
            )
            .font(.callout.monospacedDigit())
            .foregroundStyle(res.changedPixels == 0 ? .green : AirTheme.adaptiveAmber)

            if res.sizeMismatch {
                Toggle(isOn: Binding(
                    get: { model.diffAlignment == .scaleToBaseline },
                    set: { scale in
                        model.diffAlignment = scale ? .scaleToBaseline : .cropOverlap
                        model.recomputeDiff()
                    }
                )) {
                    Text("按基准图尺寸缩放对齐")
                        .font(.caption.weight(.medium))
                }
                .toggleStyle(.checkbox)
                .controlSize(.small)
                .help("当设计稿（如 1x PSD）与 Retina 2x 截图尺寸不一致时，自动将当前图按基准图尺寸缩放后再比对")
            }

            Spacer()

            if viewMode == .highlight {
                HStack(spacing: 6) {
                    Text("容差 \(Int(model.diffTolerance))")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                    Slider(value: $model.diffTolerance, in: 0...16, step: 1)
                        .controlSize(.small)
                        .frame(width: 96)
                        .onChange(of: model.diffTolerance) { _, _ in model.recomputeDiff() }
                }
            } else if viewMode == .overlay {
                HStack(spacing: 6) {
                    Text("当前图不透明度 \(Int(overlayOpacity * 100))%")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                    Slider(value: $overlayOpacity, in: 0...1)
                        .controlSize(.small)
                        .frame(width: 110)
                    Button("50%") { overlayOpacity = 0.5 }
                        .controlSize(.mini)
                }
            } else if viewMode == .curtain {
                Text("左右拖动中线对比基准图与当前图")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder
    private func diffStage(result res: DiffResult, baseline: DiffBaseline) -> some View {
        switch viewMode {
        case .highlight:
            ZStack {
                Image(decorative: res.highlightedImage, scale: 2)
                    .resizable()
                    .scaledToFit()
                    .padding(12)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 10, style: .continuous))

        case .overlay:
            ZStack {
                ZStack {
                    Image(decorative: res.alignedBaselineImage, scale: 2)
                        .resizable()
                        .scaledToFit()
                    Image(decorative: res.alignedCurrentImage, scale: 2)
                        .resizable()
                        .scaledToFit()
                        .opacity(overlayOpacity)
                }
                .padding(12)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 10, style: .continuous))

        case .curtain:
            DiffCurtainCompareView(
                baselineImage: res.alignedBaselineImage,
                currentImage: res.alignedCurrentImage,
                ratio: $curtainRatio
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 10, style: .continuous))

        case .sideBySide:
            HStack(spacing: 12) {
                VStack(spacing: 6) {
                    Text("基准图 · \(baseline.sourceName ?? "已存基准")")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                    Image(decorative: res.alignedBaselineImage, scale: 2)
                        .resizable()
                        .scaledToFit()
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                .padding(10)
                .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 10, style: .continuous))

                VStack(spacing: 6) {
                    Text("当前图")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                    Image(decorative: res.alignedCurrentImage, scale: 2)
                        .resizable()
                        .scaledToFit()
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                .padding(10)
                .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private var emptyBaselineDropzone: some View {
        VStack(spacing: 12) {
            Image(systemName: "square.split.2x1")
                .font(.system(size: 36))
                .foregroundStyle(AirTheme.glacialBlue.opacity(0.85))
            Text("拖入或选择一张基准图开始对比")
                .font(.headline)
            Text("支持直接导入设计师的 .psd（需开启最大化兼容性）、PNG、JPG、WebP 或 HEIC，也可在另一张截图中点「设为对比基准」。")
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 460)
            AirPrimaryCTA(title: "选择基准图文件（PNG / PSD）…", icon: "folder.badge.plus", height: 32) {
                model.importBaselineFromFile(openDiffAfter: true)
            }
            .padding(.top, 4)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.16), style: StrokeStyle(lineWidth: 1.2, dash: [6, 5]))
        )
    }

    private var footerBar: some View {
        HStack {
            if let img = model.diffResult?.highlightedImage {
                Button("复制差异图") {
                    model.onCopyImage(img)
                }
            }
            Text("提示：可直接把 Finder 中的 PNG / PSD 拖入此窗口替换基准图")
                .font(AirType.caption)
                .foregroundStyle(.secondary)
            Spacer()
            Button("关闭") { model.showDiffSheet = false }
                .buttonStyle(.borderedProminent)
                .tint(AirTheme.glacialBlue)
        }
    }

    private func handleFileDrop(_ providers: [NSItemProvider]) -> Bool {
        guard let provider = providers.first(where: { $0.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) }) else {
            return false
        }
        provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
            let url: URL?
            if let data = item as? Data {
                url = URL(dataRepresentation: data, relativeTo: nil)
            } else if let direct = item as? URL {
                url = direct
            } else {
                url = nil
            }
            guard let fileURL = url else { return }
            Task { @MainActor in
                model.loadBaseline(from: fileURL, openDiffAfter: true)
            }
        }
        return true
    }
}

/// Interactive horizontal split-curtain comparison view (baseline left vs current right).
private struct DiffCurtainCompareView: View {
    let baselineImage: CGImage
    let currentImage: CGImage
    @Binding var ratio: CGFloat

    var body: some View {
        GeometryReader { geo in
            let aspect = CGFloat(baselineImage.width) / max(1, CGFloat(baselineImage.height))
            let availW = max(1, geo.size.width - 24)
            let availH = max(1, geo.size.height - 24)
            let fitW = min(availW, availH * aspect)
            let fitH = fitW / max(0.01, aspect)
            let splitX = fitW * min(max(ratio, 0.02), 0.98)

            ZStack {
                ZStack(alignment: .leading) {
                    Image(decorative: currentImage, scale: 2)
                        .resizable()
                        .frame(width: fitW, height: fitH)

                    Image(decorative: baselineImage, scale: 2)
                        .resizable()
                        .frame(width: fitW, height: fitH)
                        .mask(alignment: .leading) {
                            Rectangle().frame(width: splitX, height: fitH)
                        }

                    // Divider line + drag handle
                    Rectangle()
                        .fill(AirTheme.glacialBlue)
                        .frame(width: 2, height: fitH)
                        .shadow(color: .black.opacity(0.35), radius: 3)
                        .offset(x: splitX - 1)

                    Circle()
                        .fill(AirTheme.glacialBlue)
                        .frame(width: 28, height: 28)
                        .overlay(
                            Image(systemName: "arrow.left.and.right")
                                .font(.system(size: 11, weight: .bold))
                                .foregroundStyle(.white)
                        )
                        .overlay(Circle().strokeBorder(.white.opacity(0.9), lineWidth: 1.5))
                        .shadow(color: .black.opacity(0.3), radius: 4, y: 1)
                        .offset(x: splitX - 14)

                    // Left / Right corner labels
                    HStack {
                        Text("基准图")
                            .font(AirType.badge)
                            .foregroundStyle(.white)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3.5)
                            .background(Color.black.opacity(0.62), in: Capsule())
                        Spacer()
                        Text("当前图")
                            .font(AirType.badge)
                            .foregroundStyle(.white)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3.5)
                            .background(Color.black.opacity(0.62), in: Capsule())
                    }
                    .padding(8)
                    .frame(width: fitW, height: fitH, alignment: .top)
                }
                .frame(width: fitW, height: fitH)
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { value in
                            ratio = min(max(value.location.x / max(1, fitW), 0.02), 0.98)
                        }
                )
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}
