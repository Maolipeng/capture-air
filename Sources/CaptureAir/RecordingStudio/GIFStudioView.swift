import CaptureAirCore
import SwiftUI

struct GIFStudioView: View {
    @Bindable var model: GIFStudioModel

    var body: some View {
        VStack(spacing: 12) {
            if let img = model.currentPreviewFrame {
                Image(decorative: img, scale: 2)
                    .resizable()
                    .scaledToFit()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .airWorkspaceWell()
            }

            AirInspectorSection(
                title: L10n.t("GIF 范围与参数（已选 \(model.selectedFrames.count) / \(model.frames.count) 帧）",
                              "GIF Range & Options (\(model.selectedFrames.count) / \(model.frames.count) frames)"),
                icon: "photo.stack"
            ) {
                VStack(spacing: 8) {
                    if model.frames.count > 1 {
                        HStack {
                            Text(L10n.t("起始帧 \(model.startIndex + 1)", "Start #\(model.startIndex + 1)")).font(.caption.monospacedDigit()).frame(width: 78, alignment: .leading)
                            Slider(value: Binding(
                                get: { Double(model.startIndex) },
                                set: {
                                    model.startIndex = min(Int($0), model.endIndex)
                                    model.previewIndex = model.startIndex
                                }
                            ), in: 0...Double(model.frames.count - 1), step: 1)
                        }
                        HStack {
                            Text(L10n.t("结束帧 \(model.endIndex + 1)", "End #\(model.endIndex + 1)")).font(.caption.monospacedDigit()).frame(width: 78, alignment: .leading)
                            Slider(value: Binding(
                                get: { Double(model.endIndex) },
                                set: {
                                    model.endIndex = max(Int($0), model.startIndex)
                                    model.previewIndex = model.endIndex
                                }
                            ), in: 0...Double(model.frames.count - 1), step: 1)
                        }
                    }

                    HStack(spacing: 14) {
                        Picker(L10n.t("最大长边", "Max Edge"), selection: $model.maxLongEdge) {
                            Text("640 px").tag(640)
                            Text("800 px").tag(800)
                            Text("960 px").tag(960)
                        }
                        .frame(width: 175)

                        Picker(L10n.t("体积上限", "Size Limit"), selection: $model.sizeLimit) {
                            ForEach(GIFStudioModel.SizeLimit.allCases) { limit in
                                Text(limit.title).tag(limit)
                            }
                        }
                        .frame(width: 230)

                        Toggle(L10n.t("无限循环", "Loop Forever"), isOn: $model.loopForever)
                        Spacer()
                    }
                }
            }

            ExportJobBar(job: model.exportJob)
            HStack {
                if let msg = model.statusMessage {
                    Text(msg).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Button(L10n.t("导出 GIF…", "Export GIF…")) { model.exportGIF() }
                    .disabled(model.isExporting)
                AirPrimaryCTA(title: L10n.t("复制 GIF", "Copy GIF"), icon: "doc.on.doc", height: 28, compact: true) {
                    model.copyGIFToClipboard()
                }
                .keyboardShortcut("c", modifiers: .command)
                .disabled(model.isExporting)
                .opacity(model.isExporting ? 0.45 : 1)
            }
        }
        .padding(16)
        .frame(minWidth: 680, minHeight: 480)
        .airWorkspace()
        .task(id: model.previewIndex) { await model.loadPreview() }
        .onDisappear { model.exportJob.cancel() }
    }
}
