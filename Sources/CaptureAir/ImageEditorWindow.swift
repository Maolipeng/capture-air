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
    var exportFormat: ExportFormat = .png
    var exportScale: ExportScale
    var jpegQuality: Double = 0.88
    var zoom: Double = 1.0
    var selectedLayerID: UUID?
    var pendingSuggestions: [RedactionSuggestion] = []
    var statusMessage: String?
    var isAnalyzing = false

    // Diff & Feedback sheet triggers
    var showFeedbackSheet = false
    var showDiffSheet = false
    var diffTolerance: Double = 3
    var diffResult: DiffResult?
    var diffBaseline: DiffBaseline?

    let onCopyImage: (CGImage) -> Void
    let onPinImage: (CGImage, CGFloat) -> Void
    let onQuickSave: (CGImage, ExportFormat, String?) -> URL?
    let onRecognize: (CGImage) -> Void
    let onSendToAI: (CGImage) -> Void
    let onOpenSuperActions: (ImageDocument) -> Void
    let onSetBaseline: (DiffBaseline) -> Void
    let getBaseline: () -> DiffBaseline?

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
        getBaseline: @escaping () -> DiffBaseline?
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
    }

    func renderPreviewImage() -> CGImage? {
        try? document.renderComposite(scale: .original2x, includeDecorations: true)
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
        panel.begin { [weak self] result in
            guard let self, result == .OK, let url = panel.url else { return }
            do {
                try data.write(to: url, options: .atomic)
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

    func saveAsDiffBaseline() {
        guard let clean = try? document.renderForAnalysis() else { return }
        let baseline = DiffBaseline(scaleFactor: document.sourceScale, image: clean)
        onSetBaseline(baseline)
        statusMessage = "已设为截图对比基准（\(clean.width) × \(clean.height) px）。"
    }

    func compareWithBaseline() {
        guard let baseline = getBaseline() else {
            statusMessage = "尚无基准图，请先点「设为基准」。"
            return
        }
        diffBaseline = baseline
        recomputeDiff()
        showDiffSheet = true
    }

    func recomputeDiff() {
        guard let baseline = diffBaseline,
              let current = try? document.renderForAnalysis() else { return }
        diffResult = try? ImageDiff.compare(baseline: baseline.image, current: current, tolerance: UInt8(diffTolerance))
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
        AirTheme.styleWindow(win, unifiedToolbar: true)
        win.center()
        win.delegate = self
        windows[id] = win
        NSApp.activate()
        win.makeKeyAndOrderFront(nil)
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
                        selectedLayerID: model.selectedLayerID,
                        pendingSuggestionCount: model.pendingSuggestions.count
                    )
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(Color(nsColor: .underPageBackgroundColor))

                    if !model.pendingSuggestions.isEmpty {
                        smartRedactionBar
                            .padding(.bottom, 16)
                    }
                }
                .frame(minWidth: 580)

                inspectorSidebar
                    .frame(width: 288)
                    .background(.regularMaterial)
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
        HStack(spacing: 5) {
            HStack(spacing: 2) {
                ForEach(AnnotationTool.allCases) { tool in
                    AirIconButton(
                        icon: tool.symbol,
                        title: tool.title,
                        isSelected: model.tool == tool,
                        size: CGSize(width: 28, height: 28)
                    ) {
                        model.tool = tool
                    }
                }
            }
            .padding(3)
            .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 9, style: .continuous))

            Divider().frame(height: 18).padding(.horizontal, 4)

            Button {
                showColorPopover.toggle()
            } label: {
                HStack(spacing: 5) {
                    Circle()
                        .fill(Color(nsColor: model.color.nsColor))
                        .frame(width: 14, height: 14)
                        .overlay(Circle().strokeBorder(Color.primary.opacity(0.28), lineWidth: 1))
                    Text("\(model.stroke.title) · \(model.fontSize.title)")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 8)
                .frame(height: 28)
                .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            }
            .buttonStyle(AirPressButtonStyle())
            .help("标注颜色、线宽与字号")
            .popover(isPresented: $showColorPopover, arrowEdge: .bottom) {
                VStack(alignment: .leading, spacing: 12) {
                    Text("标注颜色").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                    AirColorSwatchGrid(selected: model.color) { model.color = $0 }
                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("线宽").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                            Picker("线宽", selection: $model.stroke) {
                                ForEach(StrokePreset.allCases) { Text($0.title).tag($0) }
                            }
                            .pickerStyle(.segmented).labelsHidden().frame(width: 100)
                        }
                        VStack(alignment: .leading, spacing: 4) {
                            Text("字号").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                            Picker("字号", selection: $model.fontSize) {
                                ForEach(FontSizePreset.allCases) { Text($0.title).tag($0) }
                            }
                            .pickerStyle(.segmented).labelsHidden().frame(width: 100)
                        }
                    }
                }
                .padding(12)
            }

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

            Spacer()

            AirIconButton(icon: "eye.slash", title: "智能遮盖敏感信息", isDisabled: model.isAnalyzing, size: CGSize(width: 28, height: 28)) {
                model.runSmartRedaction()
            }
            AirIconButton(icon: "text.viewfinder", title: "识别文字 / 二维码", size: CGSize(width: 28, height: 28)) {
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
                Button { model.compareWithBaseline() } label: { Label("与基准图对比…", systemImage: "square.split.2x1") }
                Divider()
                Button { model.showFeedbackSheet = true } label: { Label("生成问题反馈包…", systemImage: "shippingbox") }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "sparkles")
                    Text("更多")
                }
                .font(.system(size: 12, weight: .medium))
                .padding(.horizontal, 9)
                .frame(height: 28)
                .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            }
            .menuStyle(.borderlessButton)
            .fixedSize()

            AirIconButton(icon: "pin", title: "置顶贴图", size: CGSize(width: 28, height: 28)) {
                model.pinCurrent()
            }

            Button("保存") { model.quickSave() }
                .controlSize(.regular)
                .keyboardShortcut("s", modifiers: .command)

            AirPrimaryCTA(title: "复制", icon: "doc.on.doc", height: 28, compact: true) {
                model.copyOutput()
            }
            .keyboardShortcut("c", modifiers: .command)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .background(.bar)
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
                                            .font(.system(size: 10, weight: active ? .semibold : .regular))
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
        VStack(spacing: 3) {
            HStack {
                Text(label).font(.caption).foregroundStyle(.secondary)
                Spacer()
                Text(valueText).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            }
            Slider(value: value, in: range)
                .controlSize(.small)
        }
    }

    private var statusBar: some View {
        HStack(spacing: 10) {
            let crop = model.document.state.cropRect
            Text("\(Int(crop.width)) × \(Int(crop.height)) px")
                .font(.caption.monospacedDigit())
                .padding(.horizontal, 8)
                .padding(.vertical, 2)
                .background(Color.primary.opacity(0.06), in: Capsule())
            Text("\(model.document.state.layers.count) 个标注图层")
                .font(.caption)
                .foregroundStyle(.secondary)
            if let msg = model.statusMessage {
                Text("·  \(msg)")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(AirTheme.glacialBlue)
            }
            Spacer()
            HStack(spacing: 6) {
                AirIconButton(icon: "minus.magnifyingglass", title: "缩小", size: CGSize(width: 24, height: 24)) {
                    model.zoom = max(0.25, model.zoom - 0.25)
                }
                Slider(value: $model.zoom, in: 0.25...3.0)
                    .controlSize(.small)
                    .frame(width: 104)
                AirIconButton(icon: "plus.magnifyingglass", title: "放大", size: CGSize(width: 24, height: 24)) {
                    model.zoom = min(3.0, model.zoom + 0.25)
                }
                Button("\(Int(model.zoom * 100))%") { model.zoom = 1.0 }
                    .font(.caption.monospacedDigit())
                    .controlSize(.small)
                    .frame(width: 48)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 7)
        .background(.bar)
    }
}

/// AppKit scrollable & zoomable editor canvas that renders in true source-pixel space.
private struct ScrollableEditorCanvas: NSViewRepresentable {
    let model: ImageEditorModel
    let documentVersion: Int
    let zoom: Double
    let selectedLayerID: UUID?
    let pendingSuggestionCount: Int

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = true
        scroll.autohidesScrollers = true
        scroll.backgroundColor = .underPageBackgroundColor
        let canvas = EditorDocumentView(model: model)
        scroll.documentView = canvas
        return scroll
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        _ = (documentVersion, zoom, selectedLayerID, pendingSuggestionCount)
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
    private var textField: NSTextField?
    private var textPixelOrigin: CGPoint?
    private var cachedComposite: CGImage?
    private var cachedVersion: Int = -1

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    init(model: ImageEditorModel) {
        self.model = model
        super.init(frame: .zero)
        syncWithModel()
    }

    required init?(coder: NSCoder) { nil }

    private var scaleToView: CGFloat {
        CGFloat(model.zoom) / max(1, model.document.sourceScale)
    }

    private var margin: CGFloat { 28 }

    func syncWithModel() {
        let crop = model.document.state.cropRect
        if cachedVersion != model.document.version {
            cachedComposite = model.renderPreviewImage()
            cachedVersion = model.document.version
        }
        let img = cachedComposite ?? model.document.sourceImage
        let w = CGFloat(img.width) * scaleToView + margin * 2
        let h = CGFloat(img.height) * scaleToView + margin * 2
        let nextSize = NSSize(width: max(w, 400), height: max(h, 300))
        if frame.size != nextSize {
            setFrameSize(nextSize)
        }
        _ = crop
        needsDisplay = true
    }

    private var imageViewRect: CGRect {
        let img = cachedComposite ?? model.document.sourceImage
        let w = CGFloat(img.width) * scaleToView
        let h = CGFloat(img.height) * scaleToView
        let x = max(margin, (bounds.width - w) / 2)
        let y = max(margin, (bounds.height - h) / 2)
        return CGRect(x: x, y: y, width: w, height: h)
    }

    private var beautifyPaddingPixels: CGFloat {
        model.document.state.beautify.enabled ? model.document.state.beautify.padding : 0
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

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        let drawRect = imageViewRect
        if let img = cachedComposite {
            NSImage(cgImage: img, size: drawRect.size).draw(
                in: drawRect, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil
            )
        }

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
        }

        for suggestion in model.pendingSuggestions {
            let box = toViewRect(suggestion.rect)
            (suggestion.selected ? NSColor.systemOrange : NSColor.systemGray).withAlphaComponent(0.28).setFill()
            box.fill()
            (suggestion.selected ? NSColor.systemOrange : NSColor.systemGray).setStroke()
            NSBezierPath(rect: box).stroke()
        }
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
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
        if model.tool == .move {
            if let hit = model.document.state.layers.reversed().first(where: { $0.hitTest(px, tolerance: 16 / scaleToView) }) {
                model.selectedLayerID = hit.id
                movingLayerOrig = hit
                dragStart = px
            } else {
                model.selectedLayerID = nil
            }
            needsDisplay = true
            return
        }

        if model.tool == .stepNumber {
            let layer = AnnotationLayer(shape: .stepNumber(px), color: model.color, strokeWidth: model.stroke.points * model.document.sourceScale)
            model.document.appendLayer(layer)
            syncWithModel()
            return
        }

        if model.tool == .text {
            beginText(at: pt, pixelOrigin: px)
            return
        }

        dragStart = px
        dragPoints = [px]
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start = dragStart else { return }
        let pt = convert(event.locationInWindow, from: nil)
        let end = toSourcePixel(pt)

        if model.tool == .move, let orig = movingLayerOrig {
            let moved = orig.translated(dx: end.x - start.x, dy: end.y - start.y)
            model.document.updateLayer(moved)
            syncWithModel()
            return
        }

        let rect = CGRect(spanning: start, end)
        let sw = model.stroke.points * model.document.sourceScale
        let shape: AnnotationLayer.Shape?
        switch model.tool {
        case .arrow: shape = hypot(rect.width, rect.height) >= 6 ? .arrow(start: start, tip: end) : nil
        case .rectangle: shape = rect.width >= 4 && rect.height >= 4 ? .rectangle(rect) : nil
        case .spotlight: shape = rect.width >= 8 && rect.height >= 8 ? .spotlight(rect) : nil
        case .loupe:
            let radius = hypot(end.x - start.x, end.y - start.y)
            shape = radius >= 18 * model.document.sourceScale
                ? .loupe(center: start, radius: radius, magnification: 2.0) : nil
        case .solidRedact: shape = rect.width >= 4 && rect.height >= 4 ? .solidRedact(rect) : nil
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
        if let previewLayer {
            model.document.appendLayer(previewLayer)
            self.previewLayer = nil
            syncWithModel()
        }
        dragStart = nil
        dragPoints.removeAll()
        movingLayerOrig = nil
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 51 || event.keyCode == 117 { // Backspace / Delete
            model.deleteSelectedLayer()
            syncWithModel()
            return
        }
        super.keyDown(with: event)
    }

    private func beginText(at viewPt: CGPoint, pixelOrigin: CGPoint) {
        let pixelFont = model.fontSize.points * model.document.sourceScale
        let viewFont = max(12, pixelFont * scaleToView)
        let field = NSTextField(frame: CGRect(x: viewPt.x, y: viewPt.y, width: 240, height: max(26, viewFont * 1.45)))
        field.placeholderString = "输入文字，回车添加"
        field.font = .systemFont(ofSize: viewFont, weight: .semibold)
        field.textColor = model.color.nsColor
        field.drawsBackground = true
        field.backgroundColor = NSColor.black.withAlphaComponent(0.35)
        field.isBezeled = false
        field.delegate = self
        textField = field
        textPixelOrigin = pixelOrigin
        addSubview(field)
        window?.makeFirstResponder(field)
    }

    @discardableResult
    private func finishText(commit: Bool) -> Bool {
        guard let field = textField, let origin = textPixelOrigin else { return false }
        let value = (field.currentEditor()?.string ?? field.stringValue).trimmingCharacters(in: .whitespacesAndNewlines)
        textField = nil
        textPixelOrigin = nil
        window?.makeFirstResponder(self)
        field.removeFromSuperview()
        if commit && !value.isEmpty {
            let layer = AnnotationLayer(
                shape: .text(content: value, origin: origin, fontSize: model.fontSize.points * model.document.sourceScale),
                color: model.color,
                strokeWidth: model.stroke.points * model.document.sourceScale
            )
            model.document.appendLayer(layer)
            syncWithModel()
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
        panel.begin { res in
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
        panel.begin { res in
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

private struct ScreenshotDiffSheet: View {
    @Bindable var model: ImageEditorModel
    @State private var viewMode = 0 // 0 = diff, 1 = side-by-side

    var body: some View {
        VStack(spacing: 12) {
            HStack {
                Text("截图差异对比").font(.title3.weight(.semibold))
                Spacer()
                Picker("视图", selection: $viewMode) {
                    Text("差异高亮").tag(0)
                    Text("并排对比").tag(1)
                }
                .pickerStyle(.segmented)
                .frame(width: 190)

                HStack(spacing: 6) {
                    Text("容差 \(Int(model.diffTolerance))")
                        .font(.caption.monospacedDigit())
                    Slider(value: $model.diffTolerance, in: 0...16, step: 1)
                        .frame(width: 90)
                        .onChange(of: model.diffTolerance) { _, _ in model.recomputeDiff() }
                }
            }

            if let res = model.diffResult {
                HStack(spacing: 12) {
                    Label("差异像素：\(res.changedPixels) / \(res.totalPixels)（\(res.diffPercentString)）",
                          systemImage: res.changedPixels == 0 ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                        .foregroundStyle(res.changedPixels == 0 ? .green : .orange)
                    if res.sizeMismatch {
                        Text("尺寸不一致，按重叠左上区域对比")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                }
                .font(.callout)

                if viewMode == 0 {
                    ScrollView([.horizontal, .vertical]) {
                        Image(decorative: res.highlightedImage, scale: 2)
                            .resizable()
                            .scaledToFit()
                            .frame(maxWidth: 780, maxHeight: 460)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color.black.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
                } else {
                    HStack(spacing: 10) {
                        if let base = model.diffBaseline?.image {
                            VStack {
                                Text("基准图").font(.caption).foregroundStyle(.secondary)
                                Image(decorative: base, scale: 2).resizable().scaledToFit()
                            }
                        }
                        if let curr = try? model.document.renderForAnalysis() {
                            VStack {
                                Text("当前图").font(.caption).foregroundStyle(.secondary)
                                Image(decorative: curr, scale: 2).resizable().scaledToFit()
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            } else {
                ContentUnavailableView("无法对比", systemImage: "square.split.2x1", description: Text("请确认基准图与当前图均有效。"))
            }

            HStack {
                if let img = model.diffResult?.highlightedImage {
                    Button("复制差异图") {
                        model.onCopyImage(img)
                    }
                }
                Spacer()
                Button("关闭") { model.showDiffSheet = false }
                    .buttonStyle(.borderedProminent)
            }
        }
        .padding(16)
        .frame(width: 840, height: 600)
    }
}
