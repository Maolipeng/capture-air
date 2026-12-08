import AppKit
import CaptureAirCore
import SwiftUI
import UniformTypeIdentifiers


@MainActor
final class ImageEditorWindowManager: NSObject, NSWindowDelegate {
    private var windows: [UUID: NSWindow] = [:]

    func open(model: ImageEditorModel, title: String = L10n.t("\(L10n.appName) · 图片编辑器", "\(L10n.appName) · Image Editor")) {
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
            if model.isCropping {
                cropToolbar
            } else {
                topToolbar
            }
            Divider()
            HSplitView {
                ZStack(alignment: .bottom) {
                    ScrollableEditorCanvas(
                        model: model,
                        documentVersion: model.document.version,
                        zoom: model.zoom,
                        zoomMode: model.zoomMode,
                        isCropping: model.isCropping,
                        showOriginalPreview: model.showOriginalPreview,
                        selectedLayerID: model.selectedLayerID,
                        pendingSuggestionCount: model.pendingSuggestions.count
                    )
                    .frame(maxWidth: .infinity, maxHeight: .infinity)

                    if model.showOriginalPreview {
                        Text(L10n.t("原图预览 · 再次点击对比按钮或松开恢复编辑画面", "Original Preview · Click compare again to return to edited view"))
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(Color.black.opacity(0.68), in: Capsule())
                            .padding(.bottom, model.pendingSuggestions.isEmpty ? 16 : 64)
                    }

                    if !model.isCropping, !model.pendingSuggestions.isEmpty {
                        smartRedactionBar
                            .padding(.bottom, 16)
                    }
                }
                .frame(minWidth: 520)

                if model.showInspector {
                    inspectorSidebar
                        .disabled(model.isCropping)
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

    private var cropToolbar: some View {
        HStack {
            Label(L10n.t("拖动边缘调整裁剪范围", "Drag the edges to crop"), systemImage: "crop")
                .font(AirType.control)
            Spacer()
            Button(L10n.t("取消", "Cancel")) { model.endCrop(apply: false) }
                .keyboardShortcut(.cancelAction)
            Button(L10n.t("应用裁剪", "Apply Crop")) { model.endCrop(apply: true) }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(.bar)
    }

    private var topToolbar: some View {
        VStack(spacing: 0) {
            // Band 1: Document operations & primary outputs
            HStack(spacing: 8) {
                HStack(spacing: 3) {
                    AirIconButton(icon: "arrow.uturn.backward", title: L10n.t("撤销 (⌘Z)", "Undo (⌘Z)"), isDisabled: !model.document.canUndo, size: CGSize(width: 28, height: 28)) {
                        model.document.undo()
                    }
                    .keyboardShortcut("z", modifiers: .command)

                    AirIconButton(icon: "arrow.uturn.forward", title: L10n.t("重做 (⇧⌘Z)", "Redo (⇧⌘Z)"), isDisabled: !model.document.canRedo, size: CGSize(width: 28, height: 28)) {
                        model.document.redo()
                    }
                    .keyboardShortcut("z", modifiers: [.command, .shift])

                    AirIconButton(icon: "rotate.right", title: L10n.t("顺时针旋转 90°", "Rotate 90° Clockwise"), size: CGSize(width: 28, height: 28)) {
                        model.document.rotateClockwise()
                    }
                    AirIconButton(icon: "crop", title: L10n.t("裁剪", "Crop"), size: CGSize(width: 28, height: 28)) {
                        model.beginCrop()
                    }
                }
                .padding(2.5)
                .background(AirTheme.trayFill(scheme), in: RoundedRectangle(cornerRadius: 8.5, style: .continuous))

                HStack(spacing: 4) {
                    studioActionPill(icon: "eye.slash", title: L10n.t("智能脱敏", "Smart Redact"), disabled: model.isAnalyzing) {
                        model.runSmartRedaction()
                    }
                    studioActionPill(icon: "text.viewfinder", title: L10n.t("识字 / 翻译", "OCR / Translate")) {
                        model.triggerOCR()
                    }

                    Menu {
                        Button {
                            if let clean = try? model.document.renderForAnalysis() { model.onSendToAI(clean) }
                        } label: { Label(L10n.t("发给 AI 分析…", "Analyze with AI…"), systemImage: "sparkles") }
                        Button {
                            model.onOpenSuperActions(model.document)
                        } label: { Label(L10n.t("运行超级动作…", "Run Super Actions…"), systemImage: "wand.and.stars") }
                        Divider()
                        Button { model.saveAsDiffBaseline() } label: { Label(L10n.t("设为对比基准", "Set as Diff Baseline"), systemImage: "bookmark") }
                        Button { model.importBaselineFromFile(openDiffAfter: true) } label: {
                            Label(L10n.t("从文件导入基准图对比（PNG / PSD）…", "Compare with Baseline File (PNG / PSD)…"), systemImage: "doc.badge.plus")
                        }
                        Button { model.compareWithBaseline() } label: { Label(L10n.t("与基准图对比…", "Compare with Baseline…"), systemImage: "square.split.2x1") }
                        Divider()
                        Button { model.showFeedbackSheet = true } label: { Label(L10n.t("生成问题反馈包…", "Create Issue Bundle…"), systemImage: "shippingbox") }
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "sparkles")
                                .font(.system(size: 11.5, weight: .semibold))
                            Text(L10n.t("更多", "More"))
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

                AirIconButton(icon: "pin", title: L10n.t("置顶贴图", "Pin Image"), size: CGSize(width: 28, height: 28)) {
                    model.pinCurrent()
                }

                AirIconButton(
                    icon: "sidebar.right",
                    title: model.showInspector
                        ? L10n.t("收起右侧美化与导出栏 (⌥⌘I)", "Hide Beautify & Export Inspector (⌥⌘I)")
                        : L10n.t("展开右侧美化与导出栏 (⌥⌘I)", "Show Beautify & Export Inspector (⌥⌘I)"),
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
                    Label(L10n.t("保存", "Save"), systemImage: "square.and.arrow.down")
                        .font(AirType.control)
                        .padding(.horizontal, 10)
                        .frame(height: 28)
                        .background(AirTheme.trayFill(scheme), in: RoundedRectangle(cornerRadius: 7.5, style: .continuous))
                }
                .buttonStyle(AirPressButtonStyle())
                .keyboardShortcut("s", modifiers: .command)

                AirPrimaryCTA(title: L10n.t("复制图片", "Copy"), icon: "doc.on.doc", height: 28, compact: true) {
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
                    HStack(spacing: 5) {
                        Circle()
                            .fill(Color.secondary)
                            .frame(width: model.stroke.dotDiameter, height: model.stroke.dotDiameter)
                            .frame(width: 12, height: 12)
                        Text(model.fontSize.shortCode)
                            .font(.system(size: 11.5, weight: .semibold, design: .rounded))
                            .foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 8)
                    .frame(height: 30)
                    .background(AirTheme.trayFill(scheme), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                }
                .buttonStyle(AirPressButtonStyle())
                .help(L10n.t("调整标注线宽与文字字号", "Stroke Width & Font Size"))
                .popover(isPresented: $showColorPopover, arrowEdge: .bottom) {
                    VStack(alignment: .leading, spacing: 12) {
                        Text(L10n.t("标注颜色（按工具独立记忆）", "Annotation Color (Remembered per Tool)")).font(AirType.captionMedium).foregroundStyle(.secondary)
                        AirColorSwatchGrid(selected: model.color) { model.selectColor($0) }
                        HStack(spacing: 12) {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(L10n.t("线宽", "Stroke")).font(AirType.captionMedium).foregroundStyle(.secondary)
                                HStack(spacing: 3) {
                                    ForEach(StrokePreset.allCases) { preset in
                                        let active = model.stroke == preset
                                        Button {
                                            model.selectStroke(preset)
                                        } label: {
                                            Circle()
                                                .fill(active ? AirTheme.selectedPillInk(scheme) : Color.secondary)
                                                .frame(width: preset.dotDiameter, height: preset.dotDiameter)
                                                .frame(width: 30, height: 24)
                                                .background(
                                                    active ? AirTheme.selectedPillFill(scheme) : Color.clear,
                                                    in: RoundedRectangle(cornerRadius: 5.5, style: .continuous)
                                                )
                                        }
                                        .buttonStyle(.plain)
                                        .help(L10n.t("线宽：\(preset.title)", "Stroke: \(preset.title)"))
                                    }
                                }
                                .padding(3)
                                .background(AirTheme.trayFill(scheme), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                            }
                            VStack(alignment: .leading, spacing: 4) {
                                Text(L10n.t("字号", "Font Size")).font(AirType.captionMedium).foregroundStyle(.secondary)
                                HStack(spacing: 3) {
                                    ForEach(FontSizePreset.allCases) { preset in
                                        let active = model.fontSize == preset
                                        Button {
                                            model.fontSize = preset
                                        } label: {
                                            Text(preset.shortCode)
                                                .font(.system(size: 12, weight: active ? .bold : .medium, design: .rounded))
                                                .foregroundStyle(active ? AirTheme.selectedPillInk(scheme) : .secondary)
                                                .frame(width: 30, height: 24)
                                                .background(
                                                    active ? AirTheme.selectedPillFill(scheme) : Color.clear,
                                                    in: RoundedRectangle(cornerRadius: 5.5, style: .continuous)
                                                )
                                        }
                                        .buttonStyle(.plain)
                                        .help(L10n.t("字号：\(preset.title)", "Font Size: \(preset.title)"))
                                    }
                                }
                                .padding(3)
                                .background(AirTheme.trayFill(scheme), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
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
                                Image(systemName: style.symbol)
                                    .font(.system(size: 12, weight: active ? .semibold : .medium))
                                    .foregroundStyle(active ? AirTheme.selectedPillInk(scheme) : .secondary)
                                    .frame(width: 26, height: 24)
                                    .background(
                                        active ? AirTheme.selectedPillFill(scheme) : Color.clear,
                                        in: RoundedRectangle(cornerRadius: 5.5, style: .continuous)
                                    )
                            }
                            .buttonStyle(.plain)
                            .help(L10n.t("一键切换脱敏方式：\(style.title)", "Switch Redaction Style: \(style.title)"))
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
                    .help(L10n.t("删除当前选中的标注 (Delete)", "Delete Selected Annotation (Delete)"))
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
                Text(L10n.t("检测到 \(model.pendingSuggestions.count) 处敏感信息（已选 \(model.pendingSuggestions.filter(\.selected).count) 处）", "Found \(model.pendingSuggestions.count) sensitive items (\(model.pendingSuggestions.filter(\.selected).count) selected)"))
                    .font(.callout.weight(.medium))
                AirPrimaryCTA(title: L10n.t("一键遮盖", "Redact"), height: 26, compact: true) { model.applyPendingRedactions() }
                Button(L10n.t("取消", "Cancel")) { model.pendingSuggestions.removeAll() }
                    .controlSize(.small)
            }
            .padding(.horizontal, 6)
        }
    }

    private var inspectorSidebar: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                AirInspectorSection(title: L10n.t("美化画布", "Beautify Canvas"), icon: "sparkles.rectangle.stack") {
                    Toggle(L10n.t("启用美化背景与圆角", "Background & Rounded Corners"), isOn: Binding(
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
                                            .font(.system(size: 11, weight: active ? .semibold : .regular))
                                            .foregroundStyle(active ? AirTheme.glacialBlue : .secondary)
                                            .lineLimit(1)
                                    }
                                }
                                .buttonStyle(AirPressButtonStyle())
                            }
                        }

                        sliderRow(
                            label: L10n.t("留白", "Padding"),
                            valueText: "\(Int(model.document.state.beautify.padding)) pt",
                            value: Binding(
                                get: { Double(model.document.state.beautify.padding) },
                                set: { v in model.document.mutate { $0.beautify.padding = CGFloat(v) } }
                            ),
                            range: 16...120
                        )
                        sliderRow(
                            label: L10n.t("圆角", "Corner Radius"),
                            valueText: "\(Int(model.document.state.beautify.cornerRadius)) pt",
                            value: Binding(
                                get: { Double(model.document.state.beautify.cornerRadius) },
                                set: { v in model.document.mutate { $0.beautify.cornerRadius = CGFloat(v) } }
                            ),
                            range: 0...32
                        )
                        sliderRow(
                            label: L10n.t("阴影", "Shadow"),
                            valueText: "\(Int(model.document.state.beautify.shadowRadius)) pt",
                            value: Binding(
                                get: { Double(model.document.state.beautify.shadowRadius) },
                                set: { v in model.document.mutate { $0.beautify.shadowRadius = CGFloat(v) } }
                            ),
                            range: 0...48
                        )
                    }
                }

                AirInspectorSection(title: L10n.t("水印与胶片质感", "Watermark & Film"), icon: "wand.and.rays") {
                    Toggle(L10n.t("添加文字水印", "Text Watermark"), isOn: Binding(
                        get: { model.document.state.watermark.enabled },
                        set: { v in model.document.mutate { $0.watermark.enabled = v } }
                    ))
                    .toggleStyle(.switch)
                    .controlSize(.small)

                    if model.document.state.watermark.enabled {
                        TextField(L10n.t("水印文字", "Watermark Text"), text: Binding(
                            get: { model.document.state.watermark.text },
                            set: { v in model.document.mutate { $0.watermark.text = v } }
                        ))
                        .textFieldStyle(.roundedBorder)

                        Picker(L10n.t("水印配色", "Watermark Tone"), selection: Binding(
                            get: { model.document.state.watermark.colorMode },
                            set: { v in model.document.mutate { $0.watermark.colorMode = v } }
                        )) {
                            ForEach(WatermarkColorMode.allCases) { Text($0.title).tag($0) }
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()

                        sliderRow(
                            label: L10n.t("不透明度", "Opacity"),
                            valueText: "\(Int(model.document.state.watermark.opacity * 100))%",
                            value: Binding(
                                get: { Double(model.document.state.watermark.opacity) },
                                set: { v in model.document.mutate { $0.watermark.opacity = CGFloat(v) } }
                            ),
                            range: 0.10...0.90
                        )

                        sliderRow(
                            label: L10n.t("字号大小", "Size"),
                            valueText: "\(Int(model.document.state.watermark.scale * 100))%",
                            value: Binding(
                                get: { Double(model.document.state.watermark.scale) },
                                set: { v in model.document.mutate { $0.watermark.scale = CGFloat(v) } }
                            ),
                            range: 0.6...2.0
                        )

                        Toggle(L10n.t("斜向平铺整张画面", "Tile Diagonally"), isOn: Binding(
                            get: { model.document.state.watermark.tiled },
                            set: { v in model.document.mutate { $0.watermark.tiled = v } }
                        ))
                        .controlSize(.small)
                    }

                    Divider().padding(.vertical, 2)

                    Toggle(L10n.t("复古胶片质感", "Retro Film Look"), isOn: Binding(
                        get: { model.document.state.retro.enabled },
                        set: { v in model.document.mutate { $0.retro.enabled = v } }
                    ))
                    .toggleStyle(.switch)
                    .controlSize(.small)

                    if model.document.state.retro.enabled {
                        sliderRow(
                            label: L10n.t("强度", "Intensity"),
                            valueText: "\(Int(model.document.state.retro.intensity * 100))%",
                            value: Binding(
                                get: { Double(model.document.state.retro.intensity) },
                                set: { v in model.document.mutate { $0.retro.intensity = CGFloat(v) } }
                            ),
                            range: 0.2...1.0
                        )
                    }
                }

                AirInspectorSection(title: L10n.t("导出与交付", "Export & Share"), icon: "square.and.arrow.up") {
                    Picker(L10n.t("格式", "Format"), selection: $model.exportFormat) {
                        ForEach(ExportFormat.allCases) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()

                    if model.exportFormat == .jpeg {
                        sliderRow(
                            label: L10n.t("画质", "Quality"),
                            valueText: "\(Int(model.jpegQuality * 100))%",
                            value: $model.jpegQuality,
                            range: 0.5...1.0
                        )
                    }

                    Picker(L10n.t("缩放", "Scale"), selection: $model.exportScale) {
                        ForEach(ExportScale.allCases) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()

                    HStack(spacing: 8) {
                        Button(L10n.t("另存为…", "Save As…")) { model.saveAs() }
                            .frame(maxWidth: .infinity)
                        Button(L10n.t("复制路径", "Copy Path")) { model.copyTempPath() }
                            .frame(maxWidth: .infinity)
                    }
                    Button {
                        model.copyMarkdownReference()
                    } label: {
                        Label(L10n.t("保存并复制 Markdown", "Save & Copy Markdown"), systemImage: "doc.richtext")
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
                                HStack(spacing: 4) {
                                    Image(systemName: style.symbol)
                                        .font(.system(size: 11, weight: .semibold))
                                    Text(style.title)
                                        .font(.system(size: 11.5, weight: active ? .semibold : .medium))
                                        .lineLimit(1)
                                }
                                .foregroundStyle(active ? AirTheme.selectedPillInk(scheme) : .secondary)
                                .frame(maxWidth: .infinity)
                                .frame(height: 24)
                                .background(
                                    active ? AirTheme.selectedPillFill(scheme) : Color.clear,
                                    in: RoundedRectangle(cornerRadius: 5.5, style: .continuous)
                                )
                            }
                            .buttonStyle(.plain)
                            .help(L10n.t("一键切换脱敏方式：\(style.title)", "Switch Redaction Style: \(style.title)"))
                        }
                    }
                    .padding(3)
                    .background(AirTheme.trayFill(scheme), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                }

                if model.selectedLayerID != nil {
                    Button(role: .destructive) {
                        model.deleteSelectedLayer()
                    } label: {
                        Label(L10n.t("删除当前选中标注", "Delete Selected Annotation"), systemImage: "trash")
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
            Text(L10n.t("\(model.document.state.layers.count) 个标注图层", "\(model.document.state.layers.count) layers"))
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
                    title: model.showOriginalPreview
                        ? L10n.t("恢复显示编辑效果", "Show Edited View")
                        : L10n.t("对比未标注原图", "Compare Original"),
                    isSelected: model.showOriginalPreview,
                    size: CGSize(width: 26, height: 26)
                ) {
                    withAnimation(AirTheme.gentleEase) {
                        model.showOriginalPreview.toggle()
                    }
                }
            }

            HStack(spacing: 2) {
                zoomModePill(id: "fit", title: L10n.t("适应", "Fit"), active: model.zoomMode == .fitWindow, helpText: L10n.t("完整适应窗口 (⌘0)", "Fit to Window (⌘0)")) {
                    model.setZoomMode(.fitWindow)
                }
                .keyboardShortcut("0", modifiers: .command)

                zoomModePill(id: "width", title: L10n.t("适宽", "Width"), active: model.zoomMode == .fitWidth, helpText: L10n.t("铺满画布宽度，适合长截图阅读 (⌘9)", "Fit to Width for Long Captures (⌘9)")) {
                    model.setZoomMode(.fitWidth)
                }
                .keyboardShortcut("9", modifiers: .command)

                zoomModePill(
                    id: "actual",
                    title: "1:1",
                    active: { if case .custom(let v) = model.zoomMode { return abs(v - 1.0) < 0.01 }; return false }(),
                    helpText: L10n.t("实际逻辑大小 100% (⌘1)", "Actual Size 100% (⌘1)")
                ) {
                    model.setCustomZoom(1.0)
                }
                .keyboardShortcut("1", modifiers: .command)
            }
            .padding(2.5)
            .background(AirTheme.trayFill(scheme), in: RoundedRectangle(cornerRadius: 8, style: .continuous))

            HStack(spacing: 5) {
                AirIconButton(icon: "minus.magnifyingglass", title: L10n.t("缩小 (⌘-)", "Zoom Out (⌘-)"), size: CGSize(width: 26, height: 26)) {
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

                AirIconButton(icon: "plus.magnifyingglass", title: L10n.t("放大 (⌘+)", "Zoom In (⌘+)"), size: CGSize(width: 26, height: 26)) {
                    model.stepZoom(zoomingIn: true)
                }
                .keyboardShortcut("=", modifiers: .command)

                Menu {
                    Button(L10n.t("适应窗口 (⌘0)", "Fit to Window (⌘0)")) { model.setZoomMode(.fitWindow) }
                    Button(L10n.t("适应宽度 (⌘9)", "Fit to Width (⌘9)")) { model.setZoomMode(.fitWidth) }
                    Button(L10n.t("实际大小 100% (⌘1)", "Actual Size 100% (⌘1)")) { model.setCustomZoom(1.0) }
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
                .help(L10n.t("缩放比例预设（支持触控板双指捏合、⌘+滚轮缩放与空格拖动画布）", "Zoom Presets (Pinch, ⌘+Scroll to zoom, Space+Drag to pan)"))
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

