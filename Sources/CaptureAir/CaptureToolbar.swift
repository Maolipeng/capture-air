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
    var tool: AnnotationTool = .arrow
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
    let state: ToolbarState
    let onDragDelta: ((CGSize) -> Void)?
    let perform: (ToolbarAction) -> Void
    @Environment(\.colorScheme) private var scheme

    init(
        state: ToolbarState,
        onDragDelta: ((CGSize) -> Void)? = nil,
        perform: @escaping (ToolbarAction) -> Void
    ) {
        self.state = state
        self.onDragDelta = onDragDelta
        self.perform = perform
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        VStack(alignment: .leading, spacing: 7) {
            toolsRow
                .frame(height: 33)
            Rectangle()
                .fill(AirTheme.floatingInk(scheme).opacity(0.12))
                .frame(height: 1)
            actionsAndStyleRow
                .frame(height: 31)
        }
        .frame(width: 676)
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(AirTheme.floatingSurfaceFill(scheme), in: shape)
        .overlay(
            shape.strokeBorder(AirTheme.floatingBorder(scheme), lineWidth: 1)
        )
        .fixedSize()
        .accessibilityElement(children: .contain)
        .accessibilityLabel("截图标注")
    }

    private var toolsRow: some View {
        HStack(spacing: 3) {
            if let onDragDelta {
                ToolbarDragGrip(onDragDelta: onDragDelta)
                    .help("拖动移动标注工具条")
            }

            toolGroup([.move])
            separator
            toolGroup([.arrow, .line, .rectangle, .ellipse])
            separator
            toolGroup([.brush, .highlighter, .text, .callout, .stepNumber, .stamp])
            separator
            toolGroup([.loupe, .spotlight])
            separator
            toolGroup([.blur, .mosaic, .solidRedact])
            Spacer(minLength: 0)
        }
    }

    private func toolGroup(_ tools: [AnnotationTool]) -> some View {
        HStack(spacing: 2.5) {
            ForEach(tools) { tool in
                AirIconButton(
                    icon: tool.symbol,
                    title: tool.title,
                    isSelected: state.tool == tool,
                    size: CGSize(width: 32, height: 32),
                    iconSize: 14.5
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
                            Text(style.title)
                                .font(.system(size: 12, weight: active ? .semibold : .medium))
                                .foregroundStyle(active ? AirTheme.selectedPillInk(scheme) : AirTheme.floatingInk(scheme).opacity(0.84))
                                .padding(.horizontal, 9)
                                .frame(height: 24)
                                .background(
                                    active ? AirTheme.selectedPillFill(scheme) : Color.clear,
                                    in: RoundedRectangle(cornerRadius: 6, style: .continuous)
                                )
                        }
                        .buttonStyle(.plain)
                        .help("切换脱敏样式：\(style.title)")
                    }
                }
                .padding(2)
                .background(AirTheme.trayFill(scheme), in: RoundedRectangle(cornerRadius: 7.5, style: .continuous))

                AirIconButton(icon: "trash", title: "删除所选标注 (Delete)", size: CGSize(width: 28, height: 28), iconSize: 13) {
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
                                    .foregroundStyle(active ? AirTheme.selectedPillInk(scheme) : AirTheme.floatingInk(scheme).opacity(0.84))
                                    .frame(width: 26, height: 24)
                                    .background(
                                        active ? AirTheme.selectedPillFill(scheme) : Color.clear,
                                        in: RoundedRectangle(cornerRadius: 6, style: .continuous)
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
                                Text(preset.title)
                                    .font(.system(size: 12.5, weight: active ? .semibold : .medium))
                                    .foregroundStyle(active ? AirTheme.selectedPillInk(scheme) : AirTheme.floatingInk(scheme).opacity(0.84))
                                    .frame(width: 26, height: 24)
                                    .background(
                                        active ? AirTheme.selectedPillFill(scheme) : Color.clear,
                                        in: RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    )
                            }
                            .buttonStyle(.plain)
                            .help("线宽：\(preset.title)")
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
                                Text(preset.title)
                                    .font(.system(size: 12.5, weight: active ? .semibold : .medium))
                                    .foregroundStyle(active ? AirTheme.selectedPillInk(scheme) : AirTheme.floatingInk(scheme).opacity(0.84))
                                    .frame(width: 26, height: 24)
                                    .background(
                                        active ? AirTheme.selectedPillFill(scheme) : Color.clear,
                                        in: RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    )
                            }
                            .buttonStyle(.plain)
                            .help("字号：\(preset.title)")
                        }
                    }
                    .padding(2)
                    .background(AirTheme.trayFill(scheme), in: RoundedRectangle(cornerRadius: 7.5, style: .continuous))
                }

                if state.hasSelectedLayer {
                    AirIconButton(icon: "trash", title: "删除所选标注 (Delete)", size: CGSize(width: 28, height: 28), iconSize: 13) {
                        perform(.deleteSelectedLayer)
                    }
                }
            } else {
                HStack(spacing: 6) {
                    Image(systemName: state.tool.symbol)
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(AirTheme.glacialBlue)
                    Text(state.tool.quickHint)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(AirTheme.floatingInk(scheme).opacity(0.82))
                        .lineLimit(1)
                }
                .padding(.horizontal, 8)
                .frame(height: 26)
                .background(AirTheme.trayFill(scheme), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            }

            Spacer(minLength: 4)

            AirIconButton(icon: "arrow.uturn.backward", title: "撤销 (⌘Z)", isDisabled: !state.canUndo, size: CGSize(width: 31, height: 31), iconSize: 14) {
                perform(.undo)
            }
            AirIconButton(icon: "arrow.uturn.forward", title: "重做 (⇧⌘Z)", isDisabled: !state.canRedo, size: CGSize(width: 31, height: 31), iconSize: 14) {
                perform(.redo)
            }

            separator

            AirIconButton(icon: "text.viewfinder", title: "识别文字 / 二维码 (⌘O)", isDisabled: state.isAnalyzing, size: CGSize(width: 31, height: 31), iconSize: 14) {
                perform(.output(.recognizeText))
            }
            AirIconButton(icon: "slider.horizontal.3", title: "图片编辑器 (⌘E)", size: CGSize(width: 31, height: 31), iconSize: 14) {
                perform(.output(.openEditor))
            }
            AirIconButton(icon: "pin", title: "置顶贴图", size: CGSize(width: 31, height: 31), iconSize: 14) {
                perform(.output(.pin))
            }
            AirIconButton(icon: "arrow.down.to.line", title: "快速保存 (⌘S)", size: CGSize(width: 31, height: 31), iconSize: 14) {
                perform(.output(.quickSave))
            }

            Menu {
                Button {
                    perform(.smartRedact)
                } label: {
                    Label("智能遮盖敏感信息", systemImage: "eye.slash")
                }
                Button {
                    perform(.output(.sendToAI))
                } label: {
                    Label("发给 AI 分析（发送前预览）", systemImage: "sparkles")
                }
                Button {
                    perform(.output(.runSuperAction))
                } label: {
                    Label("运行超级动作…", systemImage: "wand.and.stars")
                }
                Divider()
                Section("导出缩放") {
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
                    Label("另存为… (⇧⌘S)", systemImage: "square.and.arrow.down.on.square")
                }
                Button {
                    perform(.output(.copyTempPath))
                } label: {
                    Label("存临时文件并复制路径", systemImage: "link")
                }
                Button {
                    perform(.output(.copyMarkdown))
                } label: {
                    Label("保存并复制 Markdown 引用", systemImage: "doc.richtext")
                }
            } label: {
                Image(systemName: "ellipsis.circle")
                    .font(.system(size: 14.5, weight: .medium))
                    .foregroundStyle(AirTheme.floatingInk(scheme).opacity(0.86))
                    .frame(width: 31, height: 31)
                    .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("智能遮盖、AI、超级动作与更多导出")

            AirPrimaryCTA(
                title: state.exportScale == .standard1x ? "复制 1x" : "复制",
                icon: "doc.on.doc",
                height: 31,
                compact: true
            ) {
                perform(.output(.copy))
            }
            .help("复制截图 (Return / ⌘C)")

            AirIconButton(icon: "xmark", title: "取消 (Esc)", size: CGSize(width: 31, height: 31), iconSize: 13.5) {
                perform(.cancel)
            }
        }
    }

    private var separator: some View {
        Rectangle()
            .fill(AirTheme.floatingInk(scheme).opacity(0.18))
            .frame(width: 1, height: 20)
            .padding(.horizontal, 4)
    }
}

private struct ToolbarDragGrip: View {
    let onDragDelta: (CGSize) -> Void
    @Environment(\.colorScheme) private var scheme
    @State private var lastTranslation: CGSize = .zero

    var body: some View {
        Image(systemName: "line.3.horizontal")
            .rotationEffect(.degrees(90))
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(AirTheme.floatingInk(scheme).opacity(0.46))
            .frame(width: 20, height: 34)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 1)
                    .onChanged { value in
                        let delta = CGSize(
                            width: value.translation.width - lastTranslation.width,
                            height: value.translation.height - lastTranslation.height
                        )
                        lastTranslation = value.translation
                        onDragDelta(delta)
                    }
                    .onEnded { _ in
                        lastTranslation = .zero
                    }
            )
    }
}
