import AppKit
import AVFoundation
import CaptureAirCore
import Observation
import UniformTypeIdentifiers

@MainActor
@Observable
final class MP4StudioModel {
    let sourceURL: URL
    let duration: Double
    let width: Int
    let height: Int
    let sourceAppName: String?
    let thumbnail: CGImage?
    let isPartialRecovery: Bool
    let capturedAt: Date?
    let captureEndedAt: Date?
    private let playback: MP4Playback
    private let stepPreviews: RecordingStepPreviews
    var player: AVPlayer { playback.player }
    let onSaveToLibrary: (URL, Int, Int, Double, CGImage?, String?) -> Void
    let onArchiveEvidence: (URL, Bool, String?, Date?, Date?) -> Void
    let onDidDeliver: (RecordingStudioWindowManager.DeliveryAction) -> Void

    var trimStart: Double = 0
    var trimEnd: Double
    var cutRanges: [VideoCutRange] = []
    var pendingCutStart: Double?
    private(set) var playheadTime: Double = 0
    var clickEvents: [RecordedClickEvent]
    var autoZoomEnabled: Bool = false
    var autoZoomScale: Double = 1.65
    var editingClickID: UUID? = nil
    var beautifyEnabled: Bool = false
    var beautifyBackground: BackgroundPreset = .ocean
    var markers: [StepMarker]
    var stepImages: [UUID: CGImage] { stepPreviews.images }
    var unavailableStepImages: Set<UUID> { stepPreviews.unavailable }
    var guideTitle: String = L10n.t("操作步骤说明", "Step-by-Step Guide")
    var statusMessage: String?
    let exportJob = ExportJob()
    private var isMakingGuide = false
    var isWorking: Bool { exportJob.isRunning || isMakingGuide }
    enum Tab: CaseIterable, Identifiable {
        case preview, stepGuide

        var id: Self { self }
    }

    var activeTab: Tab = .preview

    init(
        url: URL, duration: Double, width: Int, height: Int,
        markers: [StepMarker], clickEvents: [RecordedClickEvent],
        sourceAppName: String?, thumbnail: CGImage?,
        isPartialRecovery: Bool = false,
        capturedAt: Date? = nil,
        captureEndedAt: Date? = nil,
        onSaveToLibrary: @escaping (URL, Int, Int, Double, CGImage?, String?) -> Void,
        onArchiveEvidence: @escaping (URL, Bool, String?, Date?, Date?) -> Void = { _, _, _, _, _ in },
        onDidDeliver: @escaping (RecordingStudioWindowManager.DeliveryAction) -> Void = { _ in }
    ) {
        self.sourceURL = url
        self.duration = max(0.2, duration)
        self.trimEnd = max(0.2, duration)
        self.width = width
        self.height = height
        self.markers = markers
        self.clickEvents = clickEvents
        self.sourceAppName = sourceAppName
        self.thumbnail = thumbnail
        self.isPartialRecovery = isPartialRecovery
        self.capturedAt = capturedAt
        self.captureEndedAt = captureEndedAt
        playback = MP4Playback(
            sourceURL: url, duration: self.duration, fallbackSize: CGSize(width: max(2, width), height: max(2, height))
        )
        stepPreviews = RecordingStepPreviews(sourceURL: url)
        self.onSaveToLibrary = onSaveToLibrary
        self.onArchiveEvidence = onArchiveEvidence
        self.onDidDeliver = onDidDeliver

        playback.renderOptions = { [weak self] in self?.currentRenderOptions }
        playback.onTimeChange = { [weak self] seconds in
            guard let self, seconds.isFinite else { return }
            self.playheadTime = min(max(0, seconds), self.duration)
        }
        playback.ensurePlaybackObserver()
        playback.preloadVideoNaturalSize { [weak self] in
            guard let self, autoZoomEnabled || beautifyEnabled else { return }
            refreshLivePreview()
        }
        stepPreviews.currentTime = { [weak self] id in
            self?.markers.first(where: { $0.id == id })?.effectiveTimeSeconds
        }
    }

    func teardownPlaybackObserver() { playback.teardownPlaybackObserver() }
    func ensurePlaybackObserver() { playback.ensurePlaybackObserver() }
    func refreshLivePreview() { playback.refresh(currentRenderOptions) }

    enum TrimEdge { case start, end }

    func updateTrimEdge(_ edge: TrimEdge, to seconds: Double) {
        guard duration >= 0.4, seconds.isFinite else { return }
        switch edge {
        case .start:
            let target = max(0, min(seconds, trimEnd - 0.1))
            guard trimStart != target else { return }
            trimStart = target
            seekTimeline(to: target)
        case .end:
            let target = min(duration, max(seconds, trimStart + 0.1))
            guard trimEnd != target else { return }
            trimEnd = target
            seekTimeline(to: target)
        }
    }

    func seekTimeline(to seconds: Double) {
        guard seconds.isFinite else { return }
        playheadTime = min(max(0, seconds), duration)
        playback.scrub(to: playheadTime)
    }

    var enabledClickCount: Int {
        clickEvents.filter(\.isEnabled).count
    }

    func seekToClickEvent(_ click: RecordedClickEvent) {
        // Seek right into the peak zoom window slightly after the click timestamp so user sees full zoom immediately.
        let target = min(trimEnd, max(trimStart, click.timestamp + 0.18))
        player.seek(to: CMTime(seconds: target, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
    }

    func toggleClickEvent(id: UUID) {
        guard let idx = clickEvents.firstIndex(where: { $0.id == id }) else { return }
        clickEvents[idx].isEnabled.toggle()
        refreshLivePreview()
    }

    func setAllClickEvents(enabled: Bool) {
        for idx in clickEvents.indices {
            clickEvents[idx].isEnabled = enabled
        }
        refreshLivePreview()
    }

    func removeClickEvent(id: UUID) {
        clickEvents.removeAll { $0.id == id }
        if editingClickID == id { editingClickID = nil }
        refreshLivePreview()
    }

    func addZoomPointAtCurrentPlayback() {
        let t = min(max(trimStart, CMTimeGetSeconds(player.currentTime())), trimEnd)
        let event = RecordedClickEvent(timestamp: t, normalizedX: 0.5, normalizedY: 0.5)
        clickEvents.append(event)
        clickEvents.sort { $0.timestamp < $1.timestamp }
        autoZoomEnabled = true
        editingClickID = event.id
        refreshLivePreview()
        seekToClickEvent(event)
        statusMessage = L10n.t("已在 \(MediaExporter.formatShortTime(t)) 添加手动运镜点", "Added zoom point at \(MediaExporter.formatShortTime(t))")
    }

    func updateClickFocus(id: UUID, normalizedX: CGFloat, normalizedY: CGFloat) {
        guard let idx = clickEvents.firstIndex(where: { $0.id == id }) else { return }
        clickEvents[idx].normalizedX = min(max(0, normalizedX), 1)
        clickEvents[idx].normalizedY = min(max(0, normalizedY), 1)
        clickEvents[idx].isEnabled = true
        refreshLivePreview()
        seekToClickEvent(clickEvents[idx])
    }

    func updateClickScale(id: UUID, customScale: CGFloat?) {
        guard let idx = clickEvents.firstIndex(where: { $0.id == id }) else { return }
        clickEvents[idx].customScale = customScale
        refreshLivePreview()
        seekToClickEvent(clickEvents[idx])
    }

    func updateClickHoldDuration(id: UUID, holdDuration: Double) {
        guard let idx = clickEvents.firstIndex(where: { $0.id == id }) else { return }
        clickEvents[idx].holdDuration = min(max(0.3, holdDuration), 5.0)
        refreshLivePreview()
    }

    func nudgeClickTimestamp(id: UUID, delta: Double) {
        guard let idx = clickEvents.firstIndex(where: { $0.id == id }) else { return }
        let next = min(max(0, clickEvents[idx].timestamp + delta), duration)
        clickEvents[idx].timestamp = next
        let updated = clickEvents[idx]
        clickEvents.sort { $0.timestamp < $1.timestamp }
        refreshLivePreview()
        seekToClickEvent(updated)
    }

    static func focusRegionLabel(x: CGFloat, y: CGFloat) -> String {
        let hIdx = x < 0.34 ? 0 : (x > 0.66 ? 2 : 1)
        let vIdx = y < 0.34 ? 0 : (y > 0.66 ? 2 : 1)
        switch (hIdx, vIdx) {
        case (0, 0): return L10n.t("左上", "T-L")
        case (1, 0): return L10n.t("中上", "T-C")
        case (2, 0): return L10n.t("右上", "T-R")
        case (0, 1): return L10n.t("左中", "C-L")
        case (1, 1): return L10n.t("居中", "Center")
        case (2, 1): return L10n.t("右中", "C-R")
        case (0, 2): return L10n.t("左下", "B-L")
        case (1, 2): return L10n.t("中下", "B-C")
        default: return L10n.t("右下", "B-R")
        }
    }

    var currentRenderOptions: VideoDemoRenderOptions {
        VideoDemoRenderOptions(
            trimStart: trimStart,
            trimEnd: trimEnd,
            cutRanges: cutRanges,
            clickEvents: clickEvents,
            autoZoomEnabled: autoZoomEnabled,
            autoZoomScale: CGFloat(autoZoomScale),
            beautifyEnabled: beautifyEnabled,
            beautifyBackground: beautifyBackground
        )
    }

    func markCutPointAtPlayhead() {
        let t = min(max(trimStart, CMTimeGetSeconds(player.currentTime())), trimEnd)
        if let start = pendingCutStart {
            if abs(t - start) >= 0.2 {
                cutRanges.append(VideoCutRange(startSeconds: start, endSeconds: t))
                cutRanges.sort { $0.startSeconds < $1.startSeconds }
                statusMessage = L10n.t("已标记挖剪片段（共 \(cutRanges.count) 段）", "Marked cut segment (\(cutRanges.count) total)")
            }
            pendingCutStart = nil
        } else {
            pendingCutStart = t
            statusMessage = L10n.t("已定挖剪起点 \(MediaExporter.formatShortTime(t))，播放到终点后再点一次确认", "Cut start set at \(MediaExporter.formatShortTime(t)); click again at end")
        }
    }

    func cutTwoSecondsAtPlayhead() {
        let t = min(max(trimStart, CMTimeGetSeconds(player.currentTime())), max(trimStart, trimEnd - 0.3))
        let end = min(trimEnd, t + 2.0)
        guard end - t >= 0.2 else { return }
        cutRanges.append(VideoCutRange(startSeconds: t, endSeconds: end))
        cutRanges.sort { $0.startSeconds < $1.startSeconds }
        pendingCutStart = nil
        statusMessage = L10n.t("已挖剪 \(MediaExporter.formatShortTime(t)) – \(MediaExporter.formatShortTime(end))", "Cut \(MediaExporter.formatShortTime(t)) – \(MediaExporter.formatShortTime(end))")
    }

    func removeCutRange(id: UUID) {
        cutRanges.removeAll { $0.id == id }
    }

    func addMarkerAtCurrentPlayback() {
        let t = max(0, CMTimeGetSeconds(player.currentTime()))
        let marker = StepMarker(timelineSeconds: t, title: L10n.t("步骤 \(markers.count + 1)", "Step \(markers.count + 1)"))
        markers.append(marker)
        markers.sort { $0.timelineSeconds < $1.timelineSeconds }
    }

    func updateFrameOffset(markerID: UUID, offset: Double) {
        guard let idx = markers.firstIndex(where: { $0.id == markerID }) else { return }
        markers[idx].frameOffsetSeconds = offset
    }

    func removeMarker(id: UUID) {
        markers.removeAll { $0.id == id }
        stepPreviews.remove(id: id)
    }

    func cancelStepPreviews() { stepPreviews.cancel() }
    func requestStepPreview(for marker: StepMarker) { stepPreviews.request(for: marker) }

    func copyMP4ToClipboard() {
        guard !isWorking else { return }
        let folder = FileManager.default.temporaryDirectory
        runExport(to: folder.appending(path: "\(UUID())-\(exportFilename)"), copy: true)
    }

    func exportMP4() {
        guard !isWorking else { return }
        let panel = NSSavePanel()
        panel.title = L10n.t("导出 MP4 录屏", "Export MP4 Recording")
        panel.allowedContentTypes = [.mpeg4Movie]
        panel.nameFieldStringValue = exportFilename
        AirTheme.presentDialog(panel) { [weak self] res in
            guard let self, res == .OK, let dest = panel.url, !self.isWorking else { return }
            self.runExport(to: dest, copy: false)
        }
    }

    private var exportFilename: String {
        ImageDocument.formatFilename(template: L10n.t("拾屏录屏-{date}-{time}", "CaptureAir-Recording-{date}-{time}"),
                                     appName: sourceAppName) + ".mp4"
    }

    private func runExport(to destination: URL, copy: Bool) {
        let output = MP4StudioExport(sourceURL: sourceURL, duration: duration, options: currentRenderOptions)
        let existingThumb = thumbnail
        let exportedDuration = max(0.1, trimEnd - trimStart - cutRanges.reduce(0) { $0 + max(0, $1.endSeconds - $1.startSeconds) })
        statusMessage = nil
        exportJob.start(copy ? L10n.t("复制 MP4", "Copy MP4") : L10n.t("导出 MP4", "Export MP4"),
                        target: copy ? nil : .init(name: destination.lastPathComponent, type: .mpeg4Movie)) { [weak self] replacement, report in
            let destination = replacement ?? destination
            do {
                let (ready, thumb) = try await ExportJob.work {
                    let url = try await output.write(to: destination, progress: report)
                    let resolvedThumb = existingThumb ?? Self.extractThumbnail(from: url)
                    return (url, resolvedThumb)
                }
                if copy {
                    try Task.checkCancellation()
                    let pb = NSPasteboard.general
                    pb.clearContents()
                    guard pb.writeObjects([ready as NSURL]) else { throw CaptureError.unableToCopy }
                    pb.setData(Data([1]), forType: ClipboardMonitor.internalMarkerType)
                    self?.statusMessage = L10n.t("已复制视频，可用 ⌘V 粘贴", "Video copied. Paste with ⌘V.")
                    self?.onDidDeliver(.copiedVideo(ready, thumbnail: thumb, duration: exportedDuration))
                } else {
                    self?.statusMessage = L10n.t("已导出：\(ready.lastPathComponent)", "Exported: \(ready.lastPathComponent)")
                    self?.onDidDeliver(.exportedVideo(ready, thumbnail: thumb, duration: exportedDuration))
                }
            } catch {
                if copy { try? FileManager.default.removeItem(at: destination) }
                throw error
            }
        }
    }

    private nonisolated static func extractThumbnail(from url: URL) -> CGImage? {
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 720, height: 720)
        return try? generator.copyCGImage(at: .zero, actualTime: nil)
    }

    func saveToLibrary() {
        onSaveToLibrary(sourceURL, width, height, duration, thumbnail, sourceAppName)
        statusMessage = L10n.t("已存入\(L10n.appName)本地资料库", "Saved to \(L10n.appName) Library")
    }

    func openInRecorderApp() {
        let candidates: [URL?] = [
            NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.shiyin.recorder"),
            NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.recorder.mac"),
            URL(fileURLWithPath: "/Applications/拾音.app"),
            URL(fileURLWithPath: NSHomeDirectory() + "/Applications/拾音.app")
        ]
        if let appURL = candidates.compactMap({ $0 }).first(where: { FileManager.default.fileExists(atPath: $0.path) }) {
            let cfg = NSWorkspace.OpenConfiguration()
            NSWorkspace.shared.open([sourceURL], withApplicationAt: appURL, configuration: cfg) { [weak self] _, err in
                Task { @MainActor in
                    self?.statusMessage = err == nil
                        ? L10n.t("已移交给「拾音」打开", "Opened in Shiyin")
                        : L10n.t("打开拾音失败：\(err!.localizedDescription)", "Failed to open Shiyin: \(err!.localizedDescription)")
                }
            }
        } else {
            statusMessage = L10n.t("未检测到已安装的「拾音」应用，可先导出 MP4 后手动导入。", "Shiyin app not found. Export MP4 first and import manually.")
        }
    }

    func exportStepGuideFolder() {
        guard !markers.isEmpty, !isWorking else { return }
        let panel = NSSavePanel()
        panel.title = L10n.t("导出图文步骤稿文件夹", "Export Step Guide Folder")
        panel.nameFieldStringValue = ImageDocument.formatFilename(template: L10n.t("图文步骤-{date}-{time}", "StepGuide-{date}-{time}"))
        panel.canCreateDirectories = true
        AirTheme.presentDialog(panel) { [weak self] res in
            guard let self, res == .OK, let dir = panel.url else { return }
            let markers = self.markers
            let title = self.guideTitle
            self.isMakingGuide = true
            self.statusMessage = L10n.t("正在提取并导出步骤画面…", "Extracting and exporting step frames…")
            Task {
                defer { self.isMakingGuide = false }
                do {
                    let mdURL = try await MediaExporter.exportStepGuide(
                        title: title, markers: markers, videoURL: self.sourceURL, to: dir
                    )
                    self.statusMessage = L10n.t("已导出图文步骤稿：\(mdURL.lastPathComponent)", "Exported step guide: \(mdURL.lastPathComponent)")
                } catch {
                    self.statusMessage = L10n.t("导出失败：\(error.localizedDescription)", "Export failed: \(error.localizedDescription)")
                }
            }
        }
    }
}
