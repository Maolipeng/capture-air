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
    let onDidDeliver: (RecordingStudioWindowManager.DeliveryAction) -> Void

    enum SizeLimit: Int, CaseIterable, Identifiable {
        case unlimited = 0
        case mb10 = 10_000_000
        case mb5 = 5_000_000

        var id: Int { rawValue }

        var title: String {
            switch self {
            case .unlimited: L10n.t("不限制体积", "No Limit")
            case .mb10: L10n.t("≤ 10 MB（GitHub / Slack）", "≤ 10 MB (GitHub / Slack)")
            case .mb5: L10n.t("≤ 5 MB（微信 / 轻量）", "≤ 5 MB (WeChat / Compact)")
            }
        }

        var byteLimit: Int? { rawValue > 0 ? rawValue : nil }
    }

    var startIndex: Int = 0
    var endIndex: Int
    var previewIndex: Int = 0
    var maxLongEdge: Int = 960
    var sizeLimit: SizeLimit = .unlimited
    var loopForever = true
    var statusMessage: String?
    let exportJob = ExportJob()
    var isExporting: Bool { exportJob.isRunning }

    private(set) var currentPreviewFrame: CGImage?

    init(
        frames: [GIFFrameArchive.Frame],
        width: Int,
        height: Int,
        onDidDeliver: @escaping (RecordingStudioWindowManager.DeliveryAction) -> Void = { _ in }
    ) {
        self.frames = frames
        self.width = width
        self.height = height
        self.onDidDeliver = onDidDeliver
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
        guard !slice.isEmpty, !isExporting else { return }
        let destination = FileManager.default.temporaryDirectory.appending(path: "\(UUID())-\(exportFilename)")
        runExport(slice, to: destination, copy: true)
    }

    func exportGIF() {
        let slice = selectedFrames
        guard !slice.isEmpty, !isExporting else { return }
        let panel = NSSavePanel()
        panel.title = L10n.t("导出 GIF 动图", "Export GIF Animation")
        panel.allowedContentTypes = [.gif]
        panel.nameFieldStringValue = exportFilename
        AirTheme.presentDialog(panel) { [weak self] res in
            guard let self, res == .OK, let url = panel.url, !self.isExporting else { return }
            self.runExport(slice, to: url, copy: false)
        }
    }

    private var exportFilename: String {
        ImageDocument.formatFilename(template: L10n.t("拾屏动图-{date}-{time}", "CaptureAir-GIF-{date}-{time}")) + ".gif"
    }

    private func runExport(_ slice: [GIFFrameArchive.Frame], to destination: URL, copy: Bool) {
        let maxEdge = maxLongEdge
        let maxBytes = sizeLimit.byteLimit
        let loopCount = loopForever ? 0 : 1
        let fallbackThumb = currentPreviewFrame
        statusMessage = nil
        exportJob.start(copy ? L10n.t("复制 GIF", "Copy GIF") : L10n.t("导出 GIF", "Export GIF"),
                        target: copy ? nil : .init(name: destination.lastPathComponent, type: .gif)) { [weak self] replacement, report in
            let destination = replacement ?? destination
            do {
                let (data, thumb) = try await ExportJob.work {
                    try MediaExporter.exportGIF(frames: slice, maxLongEdge: maxEdge, loopCount: loopCount,
                                                maxFileSizeBytes: maxBytes,
                                                to: destination, progress: report)
                    let payload = copy ? try Data(contentsOf: destination, options: .mappedIfSafe) : nil
                    let firstThumb = slice.first?.loadImage(maxPixelSize: 720) ?? fallbackThumb
                    return (payload, firstThumb)
                }
                let size = data?.count ?? (try? destination.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
                let sizeLabel = ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file)
                if let data {
                    try Task.checkCancellation()
                    let pb = NSPasteboard.general
                    pb.clearContents()
                    let item = NSPasteboardItem()
                    item.setString(destination.absoluteString, forType: .fileURL)
                    item.setData(Data([1]), forType: ClipboardMonitor.internalMarkerType)
                    guard item.setData(data, forType: NSPasteboard.PasteboardType(UTType.gif.identifier)),
                          pb.writeObjects([item]) else { throw CaptureError.unableToCopy }
                    self?.statusMessage = L10n.t("已复制 GIF（\(sizeLabel)），可用 ⌘V 粘贴", "Copied GIF (\(sizeLabel)). Paste with ⌘V.")
                    self?.onDidDeliver(.copiedGIF(destination, thumbnail: thumb, sizeLabel: sizeLabel))
                } else {
                    self?.statusMessage = L10n.t("已导出 \(destination.lastPathComponent)（\(sizeLabel)）", "Exported \(destination.lastPathComponent) (\(sizeLabel))")
                    self?.onDidDeliver(.exportedGIF(destination, thumbnail: thumb, sizeLabel: sizeLabel))
                }
            } catch {
                if copy { try? FileManager.default.removeItem(at: destination) }
                throw error
            }
        }
    }
}
