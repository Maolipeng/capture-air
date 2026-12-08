import AppKit
import CaptureAirCore
import Observation
import UniformTypeIdentifiers

@MainActor
@Observable
final class GIFStudioModel {
    let frames: [GIFFrameArchive.Frame]
    let width: Int
    let height: Int

    var startIndex: Int = 0
    var endIndex: Int
    var previewIndex: Int = 0
    var maxLongEdge: Int = 960
    var loopForever = true
    var statusMessage: String?
    var isExporting = false

    private(set) var currentPreviewFrame: CGImage?

    init(frames: [GIFFrameArchive.Frame], width: Int, height: Int) {
        self.frames = frames
        self.width = width
        self.height = height
        self.endIndex = max(0, frames.count - 1)
    }

    var selectedFrames: [GIFFrameArchive.Frame] {
        guard !frames.isEmpty else { return [] }
        let lo = min(max(0, startIndex), frames.count - 1)
        let hi = min(max(lo, endIndex), frames.count - 1)
        return Array(frames[lo...hi])
    }

    func loadPreview() async {
        guard !frames.isEmpty else { return }
        let frame = frames[min(max(0, previewIndex), frames.count - 1)]
        do {
            try await Task.sleep(for: .milliseconds(35))
            let image = await Task.detached(priority: .userInitiated) {
                frame.loadImage(maxPixelSize: 720)
            }.value
            guard !Task.isCancelled else { return }
            currentPreviewFrame = image
        } catch {
            return
        }
    }

    func copyGIFToClipboard() {
        let slice = selectedFrames
        guard !slice.isEmpty else { return }
        isExporting = true
        statusMessage = L10n.t("正在编码 GIF 以便复制…", "Encoding GIF for clipboard…")
        let maxEdge = maxLongEdge
        let loop = loopForever ? 0 : 1
        let fileName = ImageDocument.formatFilename(template: L10n.t("拾屏动图-{date}-{time}", "CaptureAir-GIF-{date}-{time}")) + ".gif"
        let tempURL = FileManager.default.temporaryDirectory.appending(path: "\(UUID())-\(fileName)")
        Task.detached(priority: .userInitiated) {
            do {
                try MediaExporter.exportGIF(frames: slice, maxLongEdge: maxEdge, loopCount: loop, to: tempURL)
                let data = try Data(contentsOf: tempURL, options: .mappedIfSafe)
                let sizeStr = ByteCountFormatter.string(fromByteCount: Int64(data.count), countStyle: .file)
                await MainActor.run {
                    let pb = NSPasteboard.general
                    pb.clearContents()
                    pb.writeObjects([tempURL as NSURL])
                    pb.setData(data, forType: NSPasteboard.PasteboardType(UTType.gif.identifier))
                    pb.setData(Data([1]), forType: ClipboardMonitor.internalMarkerType)
                    self.isExporting = false
                    self.statusMessage = L10n.t("已复制 GIF（\(sizeStr)），可直接 ⌘V 发送", "Copied GIF (\(sizeStr)). Paste with ⌘V.")
                }
            } catch {
                try? FileManager.default.removeItem(at: tempURL)
                await MainActor.run {
                    self.isExporting = false
                    self.statusMessage = L10n.t("复制失败：\(error.localizedDescription)", "Copy failed: \(error.localizedDescription)")
                }
            }
        }
    }

    func exportGIF() {
        let slice = selectedFrames
        guard !slice.isEmpty else { return }
        let panel = NSSavePanel()
        panel.title = L10n.t("导出 GIF 动图", "Export GIF Animation")
        panel.allowedContentTypes = [.gif]
        panel.nameFieldStringValue = ImageDocument.formatFilename(template: L10n.t("拾屏动图-{date}-{time}", "CaptureAir-GIF-{date}-{time}")) + ".gif"
        AirTheme.presentDialog(panel) { [weak self] res in
            guard let self, res == .OK, let url = panel.url else { return }
            self.isExporting = true
            self.statusMessage = L10n.t("正在用 ImageIO 编码 GIF…", "Encoding GIF via ImageIO…")
            let maxEdge = self.maxLongEdge
            let loop = self.loopForever ? 0 : 1
            Task.detached(priority: .userInitiated) {
                do {
                    try MediaExporter.exportGIF(frames: slice, maxLongEdge: maxEdge, loopCount: loop, to: url)
                    let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
                    let sizeStr = ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file)
                    await MainActor.run {
                        self.isExporting = false
                        self.statusMessage = L10n.t("已导出 \(url.lastPathComponent)（\(sizeStr)）", "Exported \(url.lastPathComponent) (\(sizeStr))")
                    }
                } catch {
                    await MainActor.run {
                        self.isExporting = false
                        self.statusMessage = L10n.t("导出失败：\(error.localizedDescription)", "Export failed: \(error.localizedDescription)")
                    }
                }
            }
        }
    }
}
