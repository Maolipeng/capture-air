import AppKit
import AVKit
import CaptureAirCore
import SwiftUI
import UniformTypeIdentifiers

struct RecordingReview: View {
    let url: URL
    @State private var player: AVPlayer?
    @State private var duration = 0.0
    @State private var start = 0.0
    @State private var end = 0.0
    @State private var isExporting = false
    @State private var feedback: String?

    var body: some View {
        VStack(spacing: 10) {
            VideoPlayer(player: player)
                .background(.black)
            if duration >= 0.2 {
                HStack {
                    Text(L10n.t("起点", "Start"))
                    Slider(value: Binding(get: { start }, set: { seekStart($0) }), in: 0...duration)
                        .accessibilityLabel(L10n.t("裁剪起点", "Trim Start"))
                    Text(time(start)).monospacedDigit()
                }
                HStack {
                    Text(L10n.t("终点", "End"))
                    Slider(value: Binding(get: { end }, set: { seekEnd($0) }), in: 0...duration)
                        .accessibilityLabel(L10n.t("裁剪终点", "Trim End"))
                    Text(time(end)).monospacedDigit()
                }
            }
            HStack {
                Button(L10n.t("在访达显示", "Reveal in Finder")) {
                    NSWorkspace.shared.activateFileViewerSelecting([url])
                }
                Spacer()
                if let feedback { Text(feedback).font(.caption).foregroundStyle(.secondary) }
                Button(L10n.t("导出裁剪副本", "Export Trimmed Copy")) { export() }
                    .buttonStyle(.borderedProminent)
                    .disabled(duration < 0.2 || isExporting || (start == 0 && end == duration))
            }
        }
        .padding(12)
        .task {
            let player = AVPlayer(url: url)
            self.player = player
            do {
                let seconds = try await player.currentItem?.asset.load(.duration).seconds ?? 0
                guard seconds.isFinite, seconds > 0 else { return }
                duration = seconds
                end = seconds
            } catch { feedback = error.localizedDescription }
        }
        .onDisappear { player?.pause() }
    }

    private func seekStart(_ value: Double) {
        start = min(value, max(0, end - 0.1))
        seek(start)
    }

    private func seekEnd(_ value: Double) {
        end = max(value, min(duration, start + 0.1))
        seek(end)
    }

    private func seek(_ seconds: Double) {
        player?.pause()
        player?.seek(to: CMTime(seconds: seconds, preferredTimescale: 600))
    }

    private func time(_ seconds: Double) -> String {
        let whole = Int(seconds)
        return String(format: "%d:%04.1f", whole / 60, seconds.truncatingRemainder(dividingBy: 60))
    }

    private func export() {
        guard !isExporting else { return }
        let lower = start
        let upper = end
        isExporting = true
        Task {
            defer { isExporting = false }
            let panel = NSSavePanel()
            panel.allowedContentTypes = [.mpeg4Movie]
            panel.nameFieldStringValue = "\(url.deletingPathExtension().lastPathComponent)-trim.mp4"
            guard await panel.begin() == .OK, let output = panel.url else { return }
            guard output.resolvingSymlinksInPath() != url.resolvingSymlinksInPath() else {
                feedback = L10n.t("请用新文件名保存裁剪副本。", "Choose a new filename for the trimmed copy.")
                return
            }
            do {
                let staging = try FileManager.default.url(for: .itemReplacementDirectory, in: .userDomainMask,
                                                          appropriateFor: output, create: true)
                defer { try? FileManager.default.removeItem(at: staging) }
                let temporary = staging.appending(path: "trim.mp4")
                _ = try await MediaExporter.trimVideo(sourceURL: url, startSeconds: lower, endSeconds: upper, to: temporary)
                if FileManager.default.fileExists(atPath: output.path) {
                    _ = try FileManager.default.replaceItemAt(output, withItemAt: temporary)
                } else {
                    try FileManager.default.moveItem(at: temporary, to: output)
                }
                feedback = L10n.t("已导出", "Exported")
            } catch { feedback = error.localizedDescription }
        }
    }
}
