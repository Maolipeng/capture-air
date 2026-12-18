import CaptureAirCore
import SwiftUI

struct ImageEditorToolbarView: View {
    @Bindable var model: ImageEditorModel
    @FocusState.Binding var inspectorButtonFocused: Bool
    let onToggleInspector: () -> Void
    @State private var showStylePopover = false
    @State private var compactToolbar = false
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var toolSelection

    var body: some View {
        if model.isCropping {
            cropToolbar
        } else {
            topToolbar
                .onGeometryChange(for: Bool.self, of: { $0.size.width < 960 }) { compactToolbar = $0 }
                .onChange(of: model.tool) { _, _ in showStylePopover = false }
        }
    }

    private var cropToolbar: some View {
        HStack {
            Label(
                model.isRemovingBand ? L10n.t("上下拖动，框选要删除的中段", "Drag vertically to select the section to remove")
                    : L10n.t("拖动边缘调整裁剪范围", "Drag the edges to crop"),
                systemImage: model.isRemovingBand ? "scissors" : "crop"
            )
            .font(AirType.control)
            Spacer()
            if !model.isRemovingBand {
                AirIconButton(icon: "arrow.up.to.line", title: L10n.t("跳到裁剪框上边", "Jump to Top Crop Edge")) {
                    model.revealCropEdge(.top)
                }
                AirIconButton(icon: "arrow.down.to.line", title: L10n.t("跳到裁剪框下边", "Jump to Bottom Crop Edge")) {
                    model.revealCropEdge(.bottom)
                }
            }
            Button {
                model.endCrop(apply: false)
            } label: {
                Label(L10n.t("取消", "Cancel"), systemImage: "xmark")
                    .foregroundStyle(model.isRemovingBand ? AnyShapeStyle(.primary) : AnyShapeStyle(AirTheme.cancelInk(scheme)))
            }
            .keyboardShortcut(.cancelAction)
            if model.isRemovingBand {
                Button(L10n.t("删除中段", "Remove Section")) { model.endCrop(apply: true) }
                    .buttonStyle(.borderedProminent)
                    .tint(.red)
                    .keyboardShortcut(.defaultAction)
            } else {
                AirPrimaryCTA(title: L10n.t("应用裁剪", "Apply Crop"), icon: "checkmark", height: 28, compact: true, tone: .confirm) {
                    model.endCrop(apply: true)
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .airGlassBar(fallback: .bar)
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

                    if !compactToolbar {
                        AirIconButton(icon: "rotate.right", title: L10n.t("顺时针旋转 90°", "Rotate 90° Clockwise"), size: CGSize(width: 28, height: 28)) {
                            model.document.rotateClockwise()
                        }
                    }
                    AirIconButton(icon: "crop", title: L10n.t("裁剪", "Crop"), size: CGSize(width: 28, height: 28)) {
                        model.beginCrop()
                    }
                    if !compactToolbar {
                        AirIconButton(icon: "scissors", title: L10n.t("删除图片中段", "Remove Image Section"), size: CGSize(width: 28, height: 28)) {
                            model.beginCrop(removeBand: true)
                        }
                    }
                }
                .padding(2.5)
                .airToolGroup(scheme, radius: 8.5)

                HStack(spacing: 4) {
                    if !compactToolbar {
                        studioActionPill(icon: "eye.slash", title: L10n.t("智能脱敏", "Smart Redact"), disabled: model.isAnalyzing) {
                            model.runSmartRedaction()
                        }
                        studioActionPill(icon: "text.viewfinder", title: L10n.t("识字 / 翻译", "OCR / Translate")) {
                            model.triggerOCR()
                        }
                    }

                    Menu {
                        if compactToolbar {
                            Button {
                                model.document.rotateClockwise()
                            } label: { Label(L10n.t("顺时针旋转 90°", "Rotate 90° Clockwise"), systemImage: "rotate.right") }
                            Button {
                                model.beginCrop(removeBand: true)
                            } label: { Label(L10n.t("删除图片中段", "Remove Image Section"), systemImage: "scissors") }
                            Button {
                                model.runSmartRedaction()
                            } label: { Label(L10n.t("智能脱敏", "Smart Redact"), systemImage: "eye.slash") }
                                .disabled(model.isAnalyzing)
                            Button {
                                model.triggerOCR()
                            } label: { Label(L10n.t("识字 / 翻译", "OCR / Translate"), systemImage: "text.viewfinder") }
                            if !AppEdition.isLite {
                                Button {
                                    model.pinCurrent()
                                } label: { Label(L10n.t("置顶贴图", "Pin Image"), systemImage: "pin") }
                            }
                            Divider()
                        }
                        if !AppEdition.isLite {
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
                            if model.document.canExportUneditedOriginal {
                                Button { model.archiveOriginalAsEvidence() } label: {
                                    Label(
                                        model.document.hasNonDestructiveEdits
                                            ? L10n.t("存证未标注原图…", "Archive Unedited Original…")
                                            : L10n.t("存证原始截图…", "Archive Original Capture…"),
                                        systemImage: "checkmark.shield"
                                    )
                                }
                            }
                            if !model.document.isUneditedComposite {
                                let label: String = switch model.document.evidenceCompositeSourceKind {
                                case .editedImage:
                                    L10n.t("存证当前编辑图…", "Archive Edited Image…")
                                case .stitchedImage:
                                    L10n.t("存证拼接图片…", "Archive Stitched Image…")
                                case .uneditedCapture, .rawRecording, .partialRecoveredRecording, .importedFile:
                                    L10n.t("存证当前图片…", "Archive Current Image…")
                                }
                                Button { model.archiveCurrentImageAsEvidence() } label: {
                                    Label(label, systemImage: "checkmark.shield")
                                }
                            }
                            Divider()
                        }
                        Button(L10n.t("组合标注", "Group Annotations")) { model.groupSelection() }
                            .keyboardShortcut("g", modifiers: .command)
                            .disabled(model.selectionUnitCount < 2)
                        Button(L10n.t("取消组合", "Ungroup Annotations")) { model.ungroupSelection() }
                            .keyboardShortcut("g", modifiers: [.command, .shift])
                            .disabled(!model.canUngroup)
                        layoutMenu
                        Button(L10n.t("复制标注样式", "Copy Annotation Style")) { model.copyLayerStyle() }
                            .keyboardShortcut("c", modifiers: [.command, .option])
                            .disabled(model.selectedLayerID == nil)
                        Button(L10n.t("粘贴标注样式", "Paste Annotation Style")) { model.pasteLayerStyle() }
                            .keyboardShortcut("v", modifiers: [.command, .option])
                            .disabled(model.selectedLayerID == nil || model.copiedStyle == nil)
                        if !AppEdition.isLite {
                            Divider()
                            Button { model.showFeedbackSheet = true } label: { Label(L10n.t("生成问题反馈包…", "Create Issue Bundle…"), systemImage: "shippingbox") }
                        }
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
                        .airToolGroup(scheme, radius: 7.5)
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                }

                Spacer(minLength: 8)

                if !compactToolbar && !AppEdition.isLite {
                    AirIconButton(icon: "pin", title: L10n.t("置顶贴图", "Pin Image"), size: CGSize(width: 28, height: 28)) {
                        model.pinCurrent()
                    }
                }

                AirIconButton(
                    icon: "sidebar.right",
                    title: model.showInspector
                        ? L10n.t("收起右侧美化与导出栏 (⌥⌘I)", "Hide Beautify & Export Inspector (⌥⌘I)")
                        : L10n.t("展开右侧美化与导出栏 (⌥⌘I)", "Show Beautify & Export Inspector (⌥⌘I)"),
                    isSelected: model.showInspector,
                    size: CGSize(width: 28, height: 28), action: onToggleInspector
                )
                .focusable()
                .focused($inspectorButtonFocused)
                .onKeyPress(keys: [.space, .return]) { _ in onToggleInspector(); return .handled }
                .keyboardShortcut("i", modifiers: [.command, .option])

                Divider().frame(height: 18).padding(.horizontal, 2)

                Button {
                    model.quickSave()
                } label: {
                    Label(L10n.t("保存", "Save"), systemImage: "square.and.arrow.down")
                        .font(AirType.control)
                        .padding(.horizontal, 10)
                        .frame(height: 28)
                        .airToolGroup(scheme, radius: 7.5)
                }
                .buttonStyle(AirPressButtonStyle())
                .keyboardShortcut("s", modifiers: .command)
                .disabled(model.exportJob.isRunning)

                AirPrimaryCTA(title: L10n.t("复制图片", "Copy"), icon: "doc.on.doc", height: 28, compact: true) {
                    model.copyOutput()
                }
                .keyboardShortcut("c", modifiers: .command)
                .disabled(model.exportJob.isRunning)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .airGlassBar(fallback: .bar)

            Divider().opacity(0.6)

            VStack(alignment: .leading, spacing: 5) {
                if compactToolbar {
                    toolRail
                    if hasToolOptions { toolOptions }
                } else {
                    HStack(spacing: 8) {
                        toolRail
                        if hasToolOptions { toolOptions }
                    }
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(scheme == .dark ? Color.white.opacity(0.025) : Color.black.opacity(0.018))
        }
        .frame(maxWidth: .infinity)
    }

    private var toolRail: some View {
        HStack(spacing: 2) {
            toolGroup([.move])
            railDivider
            toolGroup([.arrow, .line, .rectangle, .ellipse, .brush, .highlighter])
            railDivider
            toolGroup([.text, .callout, .stepNumber, .stamp])
            railDivider
            toolGroup([.loupe, .spotlight, .blur, .mosaic, .solidRedact, .backgroundErase])
        }
        .padding(3)
        .airWorkspaceWell(cornerRadius: 9)
        .animation(reduceMotion ? nil : AirTheme.smoothSpring, value: model.tool)
    }

    private var canSetColor: Bool { model.tool == .move || model.tool.supportsColor || model.selectedLayerID != nil }
    private var canSetStroke: Bool { model.tool == .move || model.tool.supportsStroke || model.selectedLayerID != nil }
    private var canSetFont: Bool { model.tool.supportsFontSize }
    private var hasToolOptions: Bool { canSetColor || canSetStroke || canSetFont }

    private var toolOptions: some View {
        HStack(spacing: 6) {
            if canSetColor {
                AirColorSwatchGrid(
                    selected: model.color,
                    dotSize: 13.5,
                    spacing: 3.5
                ) { chosen in
                    model.selectColor(chosen)
                }
                .padding(.horizontal, 7)
                .frame(height: 30)
                .airWorkspaceWell()
            }

            if model.tool == .stamp {
                HStack(spacing: 2) {
                    ForEach(StampKind.allCases) { kind in
                        let active = model.stampKind == kind
                        Button {
                            model.stampKind = kind
                        } label: {
                            Text(kind.glyph)
                                .font(.system(size: 12.5, weight: .bold))
                                .foregroundStyle(active ? AirTheme.activePillInk(scheme) : .secondary)
                                .frame(width: 24, height: 24)
                                .airSelectionLens(
                                    active: active, in: RoundedRectangle(cornerRadius: 5.5, style: .continuous),
                                    scheme: scheme
                                )
                        }
                        .buttonStyle(.plain)
                        .help(kind.title)
                    }
                }
                .padding(3)
                .airToolGroup(scheme, radius: 8)
            }

            if canSetStroke || canSetFont {
                Button {
                    showStylePopover.toggle()
                } label: {
                    HStack(spacing: 5) {
                        if canSetStroke {
                            Circle()
                                .fill(Color.secondary)
                                .frame(width: model.stroke.dotDiameter, height: model.stroke.dotDiameter)
                                .frame(width: 12, height: 12)
                            Text(model.stroke.title)
                        }
                        if canSetFont {
                            Image(systemName: "textformat.size")
                            Text(model.fontSize.shortCode)
                        }
                    }
                    .font(AirType.control)
                    .padding(.horizontal, 8)
                    .frame(height: 28)
                    .airWorkspaceWell()
                }
                .buttonStyle(AirPressButtonStyle())
                .help(canSetFont ? L10n.t("调整文字字号", "Font Size") : L10n.t("调整标注线宽", "Stroke Width"))
                .popover(isPresented: $showStylePopover, arrowEdge: .bottom) { stylePopover }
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
                                .foregroundStyle(active ? AirTheme.activePillInk(scheme) : .secondary)
                                .frame(width: 26, height: 24)
                                .airSelectionLens(
                                    active: active, in: RoundedRectangle(cornerRadius: 5.5, style: .continuous),
                                    scheme: scheme
                                )
                        }
                        .buttonStyle(.plain)
                        .help(L10n.t("一键切换脱敏方式：\(style.title)", "Switch Redaction Style: \(style.title)"))
                    }
                }
                .padding(3)
                .airToolGroup(scheme, radius: 8)
            }

            if model.tool == .move || model.selectedLayerID != nil {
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
        // Reserve the options row so selecting an annotation never shifts the canvas under the pointer.
        .disabled(model.tool == .move && model.selectedLayerID == nil)
        .opacity(model.tool == .move && model.selectedLayerID == nil ? 0.46 : 1)
    }

    private var stylePopover: some View {
        VStack(alignment: .leading, spacing: 12) {
            if canSetStroke {
                VStack(alignment: .leading, spacing: 4) {
                    Text(L10n.t("线宽", "Stroke")).font(AirType.captionMedium).foregroundStyle(.secondary)
                    HStack(spacing: 3) {
                        ForEach(StrokePreset.allCases) { preset in
                            let active = model.stroke == preset
                            Button {
                                model.selectStroke(preset)
                            } label: {
                                Circle()
                                    .fill(active ? AirTheme.activePillInk(scheme) : Color.secondary)
                                    .frame(width: preset.dotDiameter, height: preset.dotDiameter)
                                    .frame(width: 30, height: 24)
                                    .airSelectionLens(
                                        active: active, in: RoundedRectangle(cornerRadius: 5.5, style: .continuous),
                                        scheme: scheme
                                    )
                            }
                            .buttonStyle(.plain)
                            .help(L10n.t("线宽：\(preset.title)", "Stroke: \(preset.title)"))
                        }
                    }
                    .padding(3)
                    .airToolGroup(scheme, radius: 8)
                }
            }
            if canSetFont {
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
                                    .foregroundStyle(active ? AirTheme.activePillInk(scheme) : .secondary)
                                    .frame(width: 30, height: 24)
                                    .airSelectionLens(
                                        active: active, in: RoundedRectangle(cornerRadius: 5.5, style: .continuous),
                                        scheme: scheme
                                    )
                            }
                            .buttonStyle(.plain)
                            .help(L10n.t("字号：\(preset.title)", "Font Size: \(preset.title)"))
                        }
                    }
                    .padding(3)
                    .airToolGroup(scheme, radius: 8)
                }
            }
        }
        .padding(14)
    }

    private var layoutMenu: some View {
        Menu(L10n.t("对齐与分布", "Align and Distribute")) {
            Button(L10n.t("左对齐", "Align Left")) { model.arrange(.left) }
            Button(L10n.t("顶对齐", "Align Top")) { model.arrange(.top) }
            Button(L10n.t("水平居中", "Center Horizontally")) { model.arrange(.centerX) }
            Button(L10n.t("垂直居中", "Center Vertically")) { model.arrange(.centerY) }
            Divider()
            Button(L10n.t("水平等间距", "Distribute Horizontally")) { model.arrange(.horizontal) }
                .disabled(model.selectionUnitCount < 3)
            Button(L10n.t("垂直等间距", "Distribute Vertically")) { model.arrange(.vertical) }
                .disabled(model.selectionUnitCount < 3)
        }
        .disabled(model.selectionUnitCount < 2)
    }

    private func toolGroup(_ tools: [AnnotationTool]) -> some View {
        ForEach(tools) { tool in
            AirIconButton(
                icon: tool.symbol,
                title: tool == .move ? L10n.t("移动 · Shift 点选多个标注", "Move · Shift-click to select multiple annotations") : tool.title,
                isSelected: model.tool == tool,
                size: CGSize(width: 27, height: 26),
                selectionNamespace: toolSelection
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
            .airToolGroup(scheme, radius: 7.5)
        }
        .buttonStyle(AirPressButtonStyle())
        .disabled(disabled)
    }
}
