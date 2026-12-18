import CaptureAirCore
import SwiftUI

enum CaptureOutput {
    case copy
    case quickSave
    case saveAs
    case pin
    case openEditor
    case recognizeText
    case sendToAI
    case runSuperAction
    case copyTempPath
    case copyMarkdown

    /// True for concrete screenshot deliveries; false for ephemeral OCR / AI / Super Action lookups.
    var archivesOriginalForEvidence: Bool {
        switch self {
        case .copy, .quickSave, .saveAs, .pin, .openEditor, .copyTempPath, .copyMarkdown:
            true
        case .recognizeText, .sendToAI, .runSuperAction:
            false
        }
    }
}

enum ToolbarAction {
    case tool(AnnotationTool)
    case color(AnnotationColor)
    case stroke(StrokePreset)
    case fontSize(FontSizePreset)
    case stampKind(StampKind)
    case redactionStyle(AnnotationLayer.RedactionStyle)
    case exportScale(ExportScale)
    case undo
    case redo
    case deleteSelectedLayer
    case smartRedact
    case output(CaptureOutput)
    case cancel
}

@MainActor
@Observable
final class ToolbarState {
    var availableWidth: CGFloat = CaptureToolbar.fullWidth
    var tool: AnnotationTool = .move
    var color: AnnotationColor = .red
    var stroke: StrokePreset = .medium
    var fontSize: FontSizePreset = .medium
    var stampKind: StampKind = .check
    var exportScale: ExportScale = .original2x
    var canUndo = false
    var canRedo = false
    var hasSelectedLayer = false
    var selectedRedactionStyle: AnnotationLayer.RedactionStyle? = nil
    var isAnalyzing = false
}

struct CaptureToolbar: View {
    static let fullWidth: CGFloat = 708
    let state: ToolbarState
    let onDragDelta: ((CGSize) -> Void)?
    let onDragEnded: () -> Void
    let perform: (ToolbarAction) -> Void
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var toolSelection

    init(
        state: ToolbarState,
        onDragDelta: ((CGSize) -> Void)? = nil,
        onDragEnded: @escaping () -> Void = {},
        perform: @escaping (ToolbarAction) -> Void
    ) {
        self.state = state
        self.onDragDelta = onDragDelta
        self.onDragEnded = onDragEnded
        self.perform = perform
    }

    var body: some View {
        let radius: CGFloat = AirGlassRuntime.shared.isLiquidGlassActive ? 18 : 14
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        Group {
            if state.availableWidth < Self.fullWidth {
                ScrollView(.horizontal) { rows }
                    .frame(width: max(1, state.availableWidth - 20), height: 79)
            } else {
                rows
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background {
            if !AirGlassRuntime.shared.isLiquidGlassActive {
                shape.fill(AirTheme.floatingSurfaceFill(scheme))
            }
        }
        .overlay(
            shape.strokeBorder(
                AirGlassRuntime.shared.isLiquidGlassActive
                    ? AnyShapeStyle(AirTheme.glassRim(scheme))
                    : AnyShapeStyle(AirTheme.floatingBorder(scheme)),
                lineWidth: 1
            )
            .allowsHitTesting(false)
        )
        .fixedSize()
        .accessibilityElement(children: .contain)
        .accessibilityLabel(L10n.t("截图标注", "Capture Annotations"))
    }

    private var rows: some View {
        VStack(alignment: .leading, spacing: 7) {
            toolsRow
                .frame(height: 33)
            Rectangle()
                .fill(AirTheme.floatingInk(scheme).opacity(0.12))
                .frame(height: 1)
            actionsAndStyleRow
                .frame(height: 31)
        }
        .frame(width: Self.fullWidth - 20)
    }

    private var toolsRow: some View {
        HStack(spacing: 3) {
            if let onDragDelta {
                CaptureBarGrip(onDragDelta: onDragDelta, onDragEnded: onDragEnded)
                    .help(L10n.t("拖动移动标注工具条", "Drag to move annotation toolbar"))
            }

            toolGroup([.move])
            separator
            toolGroup([.arrow, .line, .rectangle, .ellipse])
            separator
            toolGroup([.brush, .highlighter, .text, .callout, .stepNumber, .stamp])
            separator
            toolGroup([.loupe, .spotlight])
            separator
            toolGroup([.blur, .mosaic, .solidRedact, .backgroundErase])
            Spacer(minLength: 0)
        }
        .animation(reduceMotion ? nil : AirTheme.smoothSpring, value: state.tool)
    }

    private func toolGroup(_ tools: [AnnotationTool]) -> some View {
        HStack(spacing: 2.5) {
            ForEach(tools) { tool in
                AirIconButton(
                    icon: tool.symbol,
                    title: tool.title,
                    isSelected: state.tool == tool,
                    size: CGSize(width: 32, height: 32),
                    iconSize: 14.5,
                    selectionNamespace: toolSelection
                ) {
                    perform(.tool(tool))
                }
            }
        }
    }

    private var actionsAndStyleRow: some View {
        HStack(spacing: 5) {
            if let redactionStyle = state.selectedRedactionStyle {
                HStack(spacing: 2) {
                    ForEach(AnnotationLayer.RedactionStyle.allCases) { style in
                        let active = redactionStyle == style
                        Button {
                            perform(.redactionStyle(style))
                        } label: {
                            Image(systemName: style.symbol)
                                .font(.system(size: 12.5, weight: active ? .semibold : .medium))
                                .foregroundStyle(active ? AirTheme.activePillInk(scheme) : AirTheme.floatingAdaptiveInk(scheme, emphasized: false))
                                .frame(width: 28, height: 24)
                                .airSelectionLens(
                                    active: active, in: RoundedRectangle(cornerRadius: 6, style: .continuous),
                                    scheme: scheme
                                )
                        }
                        .buttonStyle(.plain)
                        .help(L10n.t("切换脱敏样式：\(style.title)", "Redaction style: \(style.title)"))
                    }
                }
                .padding(2)
                .background(AirTheme.trayFill(scheme), in: RoundedRectangle(cornerRadius: 7.5, style: .continuous))

                AirIconButton(icon: "trash", title: L10n.t("删除所选标注 (Delete)", "Delete Selected (Delete)"), size: CGSize(width: 28, height: 28), iconSize: 13) {
                    perform(.deleteSelectedLayer)
                }
            } else if state.tool.supportsColor || state.hasSelectedLayer {
                AirColorSwatchGrid(
                    selected: state.color,
                    dotSize: 16,
                    spacing: 5.5
                ) { color in
                    perform(.color(color))
                }

                if state.tool == .stamp {
                    HStack(spacing: 2) {
                        ForEach(StampKind.allCases) { kind in
                            let active = state.stampKind == kind
                            Button {
                                perform(.stampKind(kind))
                            } label: {
                                Text(kind.glyph)
                                    .font(.system(size: 13, weight: .bold))
                                    .foregroundStyle(active ? AirTheme.activePillInk(scheme) : AirTheme.floatingAdaptiveInk(scheme, emphasized: false))
                                    .frame(width: 26, height: 24)
                                    .airSelectionLens(
                                        active: active, in: RoundedRectangle(cornerRadius: 6, style: .continuous),
                                        scheme: scheme
                                    )
                            }
                            .buttonStyle(.plain)
                            .help(kind.title)
                        }
                    }
                    .padding(2)
                    .background(AirTheme.trayFill(scheme), in: RoundedRectangle(cornerRadius: 7.5, style: .continuous))
                } else if state.tool.supportsStroke {
                    HStack(spacing: 2) {
                        ForEach(StrokePreset.allCases) { preset in
                            let active = state.stroke == preset
                            Button {
                                perform(.stroke(preset))
                            } label: {
                                Circle()
                                    .fill(active ? AirTheme.activePillInk(scheme) : AirTheme.floatingAdaptiveInk(scheme, emphasized: false))
                                    .frame(width: preset.dotDiameter, height: preset.dotDiameter)
                                    .frame(width: 26, height: 24)
                                    .airSelectionLens(
                                        active: active, in: RoundedRectangle(cornerRadius: 6, style: .continuous),
                                        scheme: scheme
                                    )
                            }
                            .buttonStyle(.plain)
                            .help(L10n.t("线宽：\(preset.title)", "Stroke: \(preset.title)"))
                        }
                    }
                    .padding(2)
                    .background(AirTheme.trayFill(scheme), in: RoundedRectangle(cornerRadius: 7.5, style: .continuous))
                } else if state.tool.supportsFontSize {
                    HStack(spacing: 2) {
                        ForEach(FontSizePreset.allCases) { preset in
                            let active = state.fontSize == preset
                            Button {
                                perform(.fontSize(preset))
                            } label: {
                                Text(preset.shortCode)
                                    .font(.system(size: 12, weight: active ? .bold : .medium))
                                    .foregroundStyle(active ? AirTheme.activePillInk(scheme) : AirTheme.floatingAdaptiveInk(scheme, emphasized: false))
                                    .frame(width: 26, height: 24)
                                    .airSelectionLens(
                                        active: active, in: RoundedRectangle(cornerRadius: 6, style: .continuous),
                                        scheme: scheme
                                    )
                            }
                            .buttonStyle(.plain)
                            .help(L10n.t("字号：\(preset.title)", "Font size: \(preset.title)"))
                        }
                    }
                    .padding(2)
                    .background(AirTheme.trayFill(scheme), in: RoundedRectangle(cornerRadius: 7.5, style: .continuous))
                }

                if state.hasSelectedLayer {
                    AirIconButton(icon: "trash", title: L10n.t("删除所选标注 (Delete)", "Delete Selected (Delete)"), size: CGSize(width: 28, height: 28), iconSize: 13) {
                        perform(.deleteSelectedLayer)
                    }
                }
            } else {
                HStack(spacing: 6) {
                    Image(systemName: state.tool.symbol)
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(AirTheme.glacialBlue)
                    Text(state.tool.quickHint)
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(AirTheme.floatingInk(scheme))
                        .lineLimit(1)
                }
                .padding(.horizontal, 9)
                .frame(height: 26)
                .background(
                    AirGlassRuntime.shared.isLiquidGlassActive
                        ? AirTheme.dockBacking(scheme, increased: false, control: true)
                        : AirTheme.trayFill(scheme),
                    in: RoundedRectangle(cornerRadius: 7, style: .continuous)
                )
            }

            Spacer(minLength: 4)

            AirIconButton(icon: "arrow.uturn.backward", title: L10n.t("撤销 (⌘Z)", "Undo (⌘Z)"), isDisabled: !state.canUndo, size: CGSize(width: 31, height: 31), iconSize: 14) {
                perform(.undo)
            }
            AirIconButton(icon: "arrow.uturn.forward", title: L10n.t("重做 (⇧⌘Z)", "Redo (⇧⌘Z)"), isDisabled: !state.canRedo, size: CGSize(width: 31, height: 31), iconSize: 14) {
                perform(.redo)
            }

            separator

            AirIconButton(icon: "text.viewfinder", title: L10n.t("识别文字 / 二维码 (⌘O)", "OCR & QR Code (⌘O)"), isDisabled: state.isAnalyzing, size: CGSize(width: 31, height: 31), iconSize: 14) {
                perform(.output(.recognizeText))
            }
            AirIconButton(icon: "slider.horizontal.3", title: L10n.t("图片编辑器 (⌘E)", "Image Editor (⌘E)"), size: CGSize(width: 31, height: 31), iconSize: 14) {
                perform(.output(.openEditor))
            }
            if !AppEdition.isLite {
                AirIconButton(icon: "pin", title: L10n.t("置顶贴图", "Pin to Screen"), size: CGSize(width: 31, height: 31), iconSize: 14) {
                    perform(.output(.pin))
                }
            }
            AirIconButton(icon: "arrow.down.to.line", title: L10n.t("快速保存 (⌘S)", "Quick Save (⌘S)"), size: CGSize(width: 31, height: 31), iconSize: 14) {
                perform(.output(.quickSave))
            }

            Menu {
                Button {
                    perform(.smartRedact)
                } label: {
                    Label(L10n.t("智能遮盖敏感信息", "Smart Redact Secrets"), systemImage: "eye.slash")
                }
                if !AppEdition.isLite {
                    Button {
                        perform(.output(.sendToAI))
                    } label: {
                        Label(L10n.t("发给 AI 分析（发送前预览）", "Ask AI (Preview Before Send)"), systemImage: "sparkles")
                    }
                    Button {
                        perform(.output(.runSuperAction))
                    } label: {
                        Label(L10n.t("运行超级动作…", "Run Super Action…"), systemImage: "wand.and.stars")
                    }
                }
                Divider()
                Section(L10n.t("导出缩放", "Export Scale")) {
                    ForEach(ExportScale.allCases) { scale in
                        Button {
                            perform(.exportScale(scale))
                        } label: {
                            HStack {
                                Text(scale.title)
                                if state.exportScale == scale { Image(systemName: "checkmark") }
                            }
                        }
                    }
                }
                Divider()
                Button {
                    perform(.output(.saveAs))
                } label: {
                    Label(L10n.t("另存为… (⇧⌘S)", "Save As… (⇧⌘S)"), systemImage: "square.and.arrow.down.on.square")
                }
                Button {
                    perform(.output(.copyTempPath))
                } label: {
                    Label(L10n.t("存临时文件并复制路径", "Save Temp File & Copy Path"), systemImage: "link")
                }
                Button {
                    perform(.output(.copyMarkdown))
                } label: {
                    Label(L10n.t("保存并复制 Markdown 引用", "Save & Copy Markdown Link"), systemImage: "doc.richtext")
                }
            } label: {
                Image(systemName: "ellipsis.circle")
                    .font(.system(size: 14.5, weight: .medium))
                    .foregroundStyle(AirTheme.floatingAdaptiveInk(scheme))
                    .frame(width: 31, height: 31)
                    .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help(L10n.t("智能遮盖、AI、超级动作与更多导出", "Smart Redact, AI, Super Actions & More"))

            separator

            AirIconButton(
                icon: "xmark",
                title: L10n.t("取消 (Esc)", "Cancel (Esc)"),
                size: CGSize(width: 31, height: 31),
                iconSize: 13.5,
                foregroundInk: AirTheme.cancelInk(scheme),
                hoverTint: AirTheme.cancelRed
            ) {
                perform(.cancel)
            }

            let copyTitle = state.exportScale == .standard1x
                ? L10n.t("复制 1x 截图并完成", "Copy 1x Screenshot and Finish")
                : L10n.t("复制截图并完成", "Copy Screenshot and Finish")
            AirPrimaryCTA(title: copyTitle, icon: "checkmark", height: 31, iconOnly: true, tone: .confirm) {
                perform(.output(.copy))
            }
            .help("\(copyTitle) (Return / ⌘C)")
        }
    }

    private var separator: some View {
        Rectangle()
            .fill(AirTheme.floatingInk(scheme).opacity(0.18))
            .frame(width: 1, height: 20)
            .padding(.horizontal, 4)
    }
}
