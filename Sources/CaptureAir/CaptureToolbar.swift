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
    let perform: (ToolbarAction) -> Void
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            primaryRow
            if state.tool.supportsColor {
                Divider()
                    .opacity(0.65)
                quickStyleRow
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .fixedSize()
        .accessibilityElement(children: .contain)
        .accessibilityLabel("截图标注")
    }

    private var primaryRow: some View {
        HStack(spacing: 3) {
            ForEach(AnnotationTool.primaryTools) { tool in
                AirIconButton(
                    icon: tool.symbol,
                    title: tool.title,
                    isSelected: state.tool == tool,
                    size: CGSize(width: 30, height: 30)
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
                    .font(.system(size: 13.5, weight: secondarySelected ? .semibold : .medium))
                    .foregroundStyle(secondarySelected ? AirTheme.glacialBlue : .primary.opacity(0.84))
                    .frame(width: 30, height: 30)
                    .background {
                        if secondarySelected {
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .fill(AirTheme.glacialBlue.opacity(0.18))
                        }
                    }
                    .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("更多标注与导出选项")

            separator

            AirIconButton(icon: "arrow.uturn.backward", title: "撤销 (⌘Z)", isDisabled: !state.canUndo) {
                perform(.undo)
            }
            AirIconButton(icon: "arrow.uturn.forward", title: "重做 (⇧⌘Z)", isDisabled: !state.canRedo) {
                perform(.redo)
            }

            separator

            AirIconButton(icon: "text.viewfinder", title: "识别文字 / 二维码 (⌘O)", isDisabled: state.isAnalyzing) {
                perform(.output(.recognizeText))
            }
            AirIconButton(icon: "slider.horizontal.3", title: "图片编辑器 (⌘E)") {
                perform(.output(.openEditor))
            }
            AirIconButton(icon: "pin", title: "置顶贴图") {
                perform(.output(.pin))
            }
            AirIconButton(icon: "arrow.down.to.line", title: "快速保存 (⌘S)") {
                perform(.output(.quickSave))
            }

            AirPrimaryCTA(
                title: state.exportScale == .standard1x ? "复制 1x" : "复制",
                icon: "doc.on.doc",
                height: 30,
                compact: true
            ) {
                perform(.output(.copy))
            }
            .help("复制截图 (⌘C)")
            .padding(.leading, 2)

            AirIconButton(icon: "xmark", title: "取消 (Esc)") {
                perform(.cancel)
            }
        }
    }

    private var quickStyleRow: some View {
        HStack(spacing: 8) {
            AirColorSwatchGrid(
                selected: state.color,
                dotSize: 15,
                spacing: 5
            ) { color in
                perform(.color(color))
            }

            if state.tool.supportsStroke {
                separator
                HStack(spacing: 2) {
                    ForEach(StrokePreset.allCases) { preset in
                        let active = state.stroke == preset
                        Button {
                            perform(.stroke(preset))
                        } label: {
                            Text(preset.title)
                                .font(.system(size: 11.5, weight: active ? .semibold : .medium))
                                .foregroundStyle(active ? AirTheme.glacialBlue : .secondary)
                                .frame(width: 26, height: 22)
                                .background(
                                    active ? AirTheme.glacialBlue.opacity(scheme == .dark ? 0.24 : 0.14) : Color.clear,
                                    in: RoundedRectangle(cornerRadius: 5.5, style: .continuous)
                                )
                        }
                        .buttonStyle(.plain)
                        .help("线宽：\(preset.title)")
                    }
                }
                .padding(2)
                .background(AirTheme.trayFill(scheme), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            }

            if state.tool.supportsFontSize {
                separator
                HStack(spacing: 2) {
                    ForEach(FontSizePreset.allCases) { preset in
                        let active = state.fontSize == preset
                        Button {
                            perform(.fontSize(preset))
                        } label: {
                            Text(preset.title)
                                .font(.system(size: 11.5, weight: active ? .semibold : .medium))
                                .foregroundStyle(active ? AirTheme.glacialBlue : .secondary)
                                .frame(width: 26, height: 22)
                                .background(
                                    active ? AirTheme.glacialBlue.opacity(scheme == .dark ? 0.24 : 0.14) : Color.clear,
                                    in: RoundedRectangle(cornerRadius: 5.5, style: .continuous)
                                )
                        }
                        .buttonStyle(.plain)
                        .help("字号：\(preset.title)")
                    }
                }
                .padding(2)
                .background(AirTheme.trayFill(scheme), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            }

            Spacer(minLength: 4)
            Text(state.tool.title)
                .font(AirType.caption)
                .foregroundStyle(.secondary)
        }
    }

    private var separator: some View {
        Rectangle()
            .fill(.primary.opacity(0.14))
            .frame(width: 1, height: 18)
            .padding(.horizontal, 4)
    }
}
