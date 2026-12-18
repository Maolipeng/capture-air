import CaptureAirCore
import SwiftUI

struct MP4StudioView: View {
    @Bindable var model: MP4StudioModel

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                AirSegmentedControl(options: MP4StudioModel.Tab.allCases, selection: model.activeTab) { tab in
                    switch tab {
                    case .preview: L10n.t("预览与首尾裁剪", "Preview & Trim")
                    case .stepGuide: L10n.t("图文步骤稿 (\(model.markers.count))", "Step Guide (\(model.markers.count))")
                    }
                } onSelect: {
                    model.activeTab = $0
                }
                .accessibilityLabel(L10n.t("视图", "View"))

                Spacer()

                Button {
                    model.addMarkerAtCurrentPlayback()
                } label: {
                    Label(L10n.t("在当前帧添加步骤", "Add Step"), systemImage: "flag.badge.plus")
                }

                if !AppEdition.isLite {
                    Menu {
                        Button {
                            model.saveToLibrary()
                        } label: {
                            Label(L10n.t("存入资料库", "Save to Library"), systemImage: "square.grid.2x2")
                        }
                        Button {
                            model.onArchiveEvidence(
                                model.sourceURL, model.isPartialRecovery, model.sourceAppName,
                                model.capturedAt, model.captureEndedAt
                            )
                        } label: {
                            Label(
                                model.isPartialRecovery
                                    ? L10n.t("存证部分恢复录屏", "Archive Recovered Recording")
                                    : L10n.t("存证原始录屏", "Archive Raw Recording"),
                                systemImage: "checkmark.shield"
                            )
                        }
                        Divider()
                        Button {
                            model.openInRecorderApp()
                        } label: {
                            Label(L10n.t("在拾音中打开", "Open in Shiyin"), systemImage: "waveform")
                        }
                    } label: {
                        Label(L10n.t("更多", "More"), systemImage: "ellipsis.circle")
                    }
                    .fixedSize()
                    .help(L10n.t("资料库、本地存证与外部应用", "Library, Evidence & External Apps"))
                }
                Button(L10n.t("导出 MP4…", "Export MP4…")) { model.exportMP4() }
                    .disabled(model.isWorking)
                AirPrimaryCTA(title: L10n.t("复制视频", "Copy Video"), icon: "doc.on.doc", height: 28, compact: true) {
                    model.copyMP4ToClipboard()
                }
                .keyboardShortcut("c", modifiers: .command)
                .disabled(model.isWorking)
                .opacity(model.isWorking ? 0.45 : 1)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .airGlassBar(fallback: .bar)

            Divider()

            if model.activeTab == .preview {
                MP4TimelineView(model: model)
            } else {
                RecordingStepGuideView(model: model)
            }

            Divider()

            ExportJobBar(job: model.exportJob)
            HStack {
                Text(L10n.t("\(model.width) × \(model.height) px · 总时长 \(MediaExporter.formatShortTime(model.duration))", "\(model.width) × \(model.height) px · Duration \(MediaExporter.formatShortTime(model.duration))"))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                if let msg = model.statusMessage {
                    Text("·  \(msg)").font(.caption)
                }
                Spacer()
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 7)
            .airGlassBar()
        }
        .frame(minWidth: 860, minHeight: 540)
        .airWorkspace()
        .onDisappear {
            model.exportJob.cancel()
            model.teardownPlaybackObserver()
        }
    }
}
