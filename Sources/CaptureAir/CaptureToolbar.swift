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
    case exportScale(ExportScale)
    case undo
    case redo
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
    var exportScale: ExportScale = .original2x
    var canUndo = false
    var canRedo = false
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
            primaryRow
            if state.tool.supportsColor {
                Rectangle()
                    .fill(AirTheme.floatingInk(scheme).opacity(0.12))
                    .frame(height: 1)
                quickStyleRow
            }
        }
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

    private var primaryRow: some View {
        HStack(spacing: 4) {
            if let onDragDelta {
                ToolbarDragGrip(onDragDelta: onDragDelta)
                    .help("拖动移动标注工具条")
            }

            ForEach(AnnotationTool.primaryTools) { tool in
                AirIconButton(
                    icon: tool.symbol,
                    title: tool.title,
                    isSelected: state.tool == tool,
                    size: CGSize(width: 34, height: 34)
                ) {
                    perform(.tool(tool))
                }
            }

            Menu {
                Section("更多标注工具") {
                    ForEach(AnnotationTool.secondaryTools) { tool in
                        Button {
                            perform(.tool(tool))
                        } label: {
                            Label(tool.title, systemImage: tool.symbol)
                        }
                    }
                }
                Divider()
                Button {
                    perform(.smartRedact)
                } label: {
                    Label("智能遮盖敏感信息", systemImage: "eye.slash")
                }
                Button {
                    perform(.output(.openEditor))
                } label: {
                    Label("在图片编辑器中打开 (⌘E)", systemImage: "slider.horizontal.3")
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
                let secondarySelected = AnnotationTool.secondaryTools.contains(state.tool)
                Image(systemName: secondarySelected ? state.tool.symbol : "ellipsis.circle")
                    .font(.system(size: 15.5, weight: secondarySelected ? .semibold : .medium))
                    .foregroundStyle(secondarySelected ? AirTheme.selectedPillInk(scheme) : AirTheme.floatingInk(scheme).opacity(0.86))
                    .frame(width: 34, height: 34)
                    .background {
                        if secondarySelected {
                            RoundedRectangle(cornerRadius: 9, style: .continuous)
                                .fill(AirTheme.selectedPillFill(scheme))
                                .shadow(color: Color.black.opacity(scheme == .dark ? 0.24 : 0.14), radius: 2, y: 1)
                        }
                    }
                    .contentShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("更多标注与导出选项")

            separator

            AirIconButton(icon: "arrow.uturn.backward", title: "撤销 (⌘Z)", isDisabled: !state.canUndo, size: CGSize(width: 34, height: 34)) {
                perform(.undo)
            }
            AirIconButton(icon: "arrow.uturn.forward", title: "重做 (⇧⌘Z)", isDisabled: !state.canRedo, size: CGSize(width: 34, height: 34)) {
                perform(.redo)
            }

            separator

            AirIconButton(icon: "text.viewfinder", title: "识别文字 / 二维码 (⌘O)", isDisabled: state.isAnalyzing, size: CGSize(width: 34, height: 34)) {
                perform(.output(.recognizeText))
            }
            AirIconButton(icon: "slider.horizontal.3", title: "图片编辑器 (⌘E)", size: CGSize(width: 34, height: 34)) {
                perform(.output(.openEditor))
            }
            AirIconButton(icon: "pin", title: "置顶贴图", size: CGSize(width: 34, height: 34)) {
                perform(.output(.pin))
            }
            AirIconButton(icon: "arrow.down.to.line", title: "快速保存 (⌘S)", size: CGSize(width: 34, height: 34)) {
                perform(.output(.quickSave))
            }

            AirPrimaryCTA(
                title: state.exportScale == .standard1x ? "复制 1x" : "复制",
                icon: "doc.on.doc",
                height: 34,
                compact: true
            ) {
                perform(.output(.copy))
            }
            .help("复制截图 (⌘C)")
            .padding(.leading, 3)

            AirIconButton(icon: "xmark", title: "取消 (Esc)", size: CGSize(width: 34, height: 34), iconSize: 14) {
                perform(.cancel)
            }
        }
    }

    private var quickStyleRow: some View {
        HStack(spacing: 9) {
            AirColorSwatchGrid(
                selected: state.color,
                dotSize: 18,
                spacing: 7
            ) { color in
                perform(.color(color))
            }

            if state.tool.supportsStroke {
                separator
                HStack(spacing: 3) {
                    ForEach(StrokePreset.allCases) { preset in
                        let active = state.stroke == preset
                        Button {
                            perform(.stroke(preset))
                        } label: {
                            Text(preset.title)
                                .font(.system(size: 13, weight: active ? .semibold : .medium))
                                .foregroundStyle(active ? AirTheme.selectedPillInk(scheme) : AirTheme.floatingInk(scheme).opacity(0.84))
                                .frame(width: 32, height: 26)
                                .background(
                                    active ? AirTheme.selectedPillFill(scheme) : Color.clear,
                                    in: RoundedRectangle(cornerRadius: 6.5, style: .continuous)
                                )
                        }
                        .buttonStyle(.plain)
                        .help("线宽：\(preset.title)")
                    }
                }
                .padding(2)
                .background(AirTheme.trayFill(scheme), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            }

            if state.tool.supportsFontSize {
                separator
                HStack(spacing: 3) {
                    ForEach(FontSizePreset.allCases) { preset in
                        let active = state.fontSize == preset
                        Button {
                            perform(.fontSize(preset))
                        } label: {
                            Text(preset.title)
                                .font(.system(size: 13, weight: active ? .semibold : .medium))
                                .foregroundStyle(active ? AirTheme.selectedPillInk(scheme) : AirTheme.floatingInk(scheme).opacity(0.84))
                                .frame(width: 32, height: 26)
                                .background(
                                    active ? AirTheme.selectedPillFill(scheme) : Color.clear,
                                    in: RoundedRectangle(cornerRadius: 6.5, style: .continuous)
                                )
                        }
                        .buttonStyle(.plain)
                        .help("字号：\(preset.title)")
                    }
                }
                .padding(2)
                .background(AirTheme.trayFill(scheme), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            }

            Spacer(minLength: 6)
            Text(state.tool.title)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(AirTheme.floatingInk(scheme).opacity(0.76))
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
