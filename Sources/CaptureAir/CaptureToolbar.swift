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
    @State private var showStylePopover = false

    var body: some View {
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

            Button {
                showStylePopover.toggle()
            } label: {
                ZStack {
                    Circle()
                        .fill(Color(nsColor: state.color.nsColor))
                        .frame(width: 15, height: 15)
                        .overlay(Circle().strokeBorder(Color.primary.opacity(0.28), lineWidth: 1.2))
                        .shadow(color: .black.opacity(0.20), radius: 2, y: 1)
                }
                .frame(width: 30, height: 30)
                .background(showStylePopover ? Color.primary.opacity(0.08) : .clear,
                            in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            }
            .buttonStyle(AirPressButtonStyle())
            .help("颜色、线宽与字号 · \(state.color.title)")
            .popover(isPresented: $showStylePopover, arrowEdge: .bottom) {
                VStack(alignment: .leading, spacing: 12) {
                    Text("颜色").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                    AirColorSwatchGrid(selected: state.color) { perform(.color($0)) }

                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("线宽").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                            Picker("线宽", selection: Binding(
                                get: { state.stroke },
                                set: { perform(.stroke($0)) }
                            )) {
                                ForEach(StrokePreset.allCases) { Text($0.title).tag($0) }
                            }
                            .pickerStyle(.segmented)
                            .labelsHidden()
                            .frame(width: 102)
                        }
                        VStack(alignment: .leading, spacing: 4) {
                            Text("字号").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                            Picker("字号", selection: Binding(
                                get: { state.fontSize },
                                set: { perform(.fontSize($0)) }
                            )) {
                                ForEach(FontSizePreset.allCases) { Text($0.title).tag($0) }
                            }
                            .pickerStyle(.segmented)
                            .labelsHidden()
                            .frame(width: 102)
                        }
                    }
                }
                .padding(12)
            }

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
        .padding(.horizontal, 7)
        .padding(.vertical, 6)
        .fixedSize()
        .accessibilityElement(children: .contain)
        .accessibilityLabel("截图标注")
    }

    private var separator: some View {
        Rectangle()
            .fill(.primary.opacity(0.14))
            .frame(width: 1, height: 18)
            .padding(.horizontal, 4)
    }
}
