import AppKit
import CaptureAirCore
import Observation
import SwiftUI

@MainActor
@Observable
final class LongPreviewState {
    var progress = ScrollProgress.initial
    var isFinishing = false
}

struct LongPreview: View {
    let state: LongPreviewState
    let onFinish: () -> Void
    let onPartial: () -> Void
    let onUndo: () -> Void
    let onCancel: () -> Void
    @State private var followsLatest = true

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if !state.progress.previewTiles.isEmpty {
                ScrollTilePreview(tiles: state.progress.previewTiles, latestEdge: state.progress.latestEdge,
                                  followsLatest: followsLatest) { followsLatest = false }
            } else {
                Text(L10n.t("在选区里滚动页面", "Scroll inside the selected area"))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            Text(state.progress.status)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if !followsLatest {
                Button(L10n.t("回到最新", "Jump to Latest")) { followsLatest = true }
            }
            if [.overlapLost, .interrupted, .limit, .storageFailure].contains(state.progress.phase) {
                Button(L10n.t("保留已拼接部分", "Keep Stitched Portion"), action: onPartial)
                    .disabled(state.progress.frames == 0 || state.isFinishing)
            }
            HStack {
                Button(L10n.t("取消", "Cancel"), action: onCancel)
                Button(L10n.t("撤销", "Undo"), action: onUndo)
                    .disabled(!state.progress.canUndo)
                Spacer(minLength: 2)
                Button(L10n.t("完成", "Done"), action: onFinish)
                    .buttonStyle(.borderedProminent)
                    .disabled(state.progress.frames == 0)
            }
            .disabled(state.isFinishing)
        }
        .padding(9)
    }
}
