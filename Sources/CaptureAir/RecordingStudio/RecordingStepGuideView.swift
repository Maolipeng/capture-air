import CaptureAirCore
import SwiftUI

struct RecordingStepGuideView: View {
    @Bindable var model: MP4StudioModel

    var body: some View {
        VStack(spacing: 10) {
            HStack {
                TextField(L10n.t("步骤稿标题", "Step Guide Title"), text: $model.guideTitle)
                    .textFieldStyle(.roundedBorder)
                Button(L10n.t("导出 Markdown 图文步骤包…", "Export Markdown Step Guide…")) {
                    model.exportStepGuideFolder()
                }
                .buttonStyle(.borderedProminent)
                .disabled(model.markers.isEmpty || model.isWorking)
            }
            .padding(.horizontal, 14)
            .padding(.top, 12)

            if model.markers.isEmpty {
                ContentUnavailableView(
                    L10n.t("暂无步骤标记", "No Step Markers Yet"),
                    systemImage: "flag",
                    description: Text(L10n.t("录制时按 ⌥⇧M 打标，或在上方播放视频到关键画面后点「在当前帧添加步骤」。", "Press ⌥⇧M while recording, or scrub to a key frame and click Add Step above."))
                )
            } else {
                List {
                    ForEach($model.markers) { $marker in
                        HStack(alignment: .top, spacing: 12) {
                            if let img = model.stepImages[marker.id] {
                                Image(decorative: img, scale: 2)
                                    .resizable()
                                    .scaledToFit()
                                    .frame(width: 180, height: 112)
                                    .clipShape(RoundedRectangle(cornerRadius: 6))
                                    .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(.primary.opacity(0.12)))
                            } else if model.unavailableStepImages.contains(marker.id) {
                                Image(systemName: "photo")
                                    .foregroundStyle(.secondary)
                                    .frame(width: 180, height: 112)
                            } else {
                                ProgressView()
                                    .frame(width: 180, height: 112)
                            }

                            VStack(alignment: .leading, spacing: 6) {
                                HStack {
                                    TextField(L10n.t("步骤标题", "Step Title"), text: $marker.title)
                                        .textFieldStyle(.roundedBorder)
                                    Text(MediaExporter.formatShortTime(marker.effectiveTimeSeconds))
                                        .font(.caption.monospacedDigit())
                                        .foregroundStyle(.secondary)
                                    Button(role: .destructive) {
                                        model.removeMarker(id: marker.id)
                                    } label: { Image(systemName: "trash") }
                                    .buttonStyle(.plain)
                                }
                                TextField(L10n.t("补充说明（可选）", "Notes (optional)"), text: $marker.note)
                                    .textFieldStyle(.roundedBorder)
                                HStack {
                                    Text(String(format: L10n.t("帧微调 %+.1fs", "Offset %+.1fs"), marker.frameOffsetSeconds))
                                        .font(.caption2.monospacedDigit())
                                        .frame(width: 88, alignment: .leading)
                                    Slider(
                                        value: Binding(
                                            get: { marker.frameOffsetSeconds },
                                            set: { model.updateFrameOffset(markerID: marker.id, offset: $0) }
                                        ),
                                        in: -2.0...2.0, step: 0.2
                                    )
                                }
                            }
                        }
                        .padding(.vertical, 6)
                        .task(id: marker.effectiveTimeSeconds) {
                            model.requestStepPreview(for: marker)
                        }
                    }
                }
                .scrollContentBackground(.hidden)
            }
        }
        .onDisappear { model.cancelStepPreviews() }
    }
}
