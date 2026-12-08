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
    let player: AVPlayer
    let onSaveToLibrary: (URL, Int, Int, Double, CGImage?, String?) -> Void

    var trimStart: Double = 0
    var trimEnd: Double
    var cutRanges: [VideoCutRange] = []
    var pendingCutStart: Double?
    var clickEvents: [RecordedClickEvent]
    var autoZoomEnabled: Bool = false
    var autoZoomScale: Double = 1.65
    var editingClickID: UUID? = nil
    var beautifyEnabled: Bool = false
    var beautifyBackground: BackgroundPreset = .ocean
    var markers: [StepMarker]
    private(set) var stepImages: [UUID: CGImage] = [:]
    private(set) var unavailableStepImages: Set<UUID> = []
    var guideTitle: String = L10n.t("操作步骤说明", "Step-by-Step Guide")
    var statusMessage: String?
    var isWorking = false
    var activeTab = 0 // 0 = 裁剪与演示美化, 1 = 图文步骤稿
    @ObservationIgnored private var timeObserverToken: Any?
    @ObservationIgnored private var lastSkippedCutEnd: Double = -1
    @ObservationIgnored private var resolvedVideoSize: CGSize?
    @ObservationIgnored private var previewedStepTimes: [UUID: Double] = [:]
    @ObservationIgnored private var pendingStepPreviews: [StepMarker] = []
    @ObservationIgnored private var stepPreviewTask: Task<Void, Never>?

    init(
        url: URL, duration: Double, width: Int, height: Int,
        markers: [StepMarker], clickEvents: [RecordedClickEvent],
        sourceAppName: String?, thumbnail: CGImage?,
        onSaveToLibrary: @escaping (URL, Int, Int, Double, CGImage?, String?) -> Void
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
        self.player = AVPlayer(url: url)
        self.onSaveToLibrary = onSaveToLibrary

        installPlaybackObserver()
        preloadVideoNaturalSize()
    }

    private func preloadVideoNaturalSize() {
        let asset = AVURLAsset(url: sourceURL)
        Task {
            if let track = try? await asset.loadTracks(withMediaType: .video).first,
               let size = try? await track.load(.naturalSize),
               size.width >= 2, size.height >= 2 {
                await MainActor.run { [weak self] in
                    guard let self else { return }
                    self.resolvedVideoSize = size
                    if self.autoZoomEnabled || self.beautifyEnabled {
                        self.refreshLivePreview()
                    }
                }
            }
        }
    }

    func teardownPlaybackObserver() {
        player.pause()
        if let token = timeObserverToken {
            player.removeTimeObserver(token)
            timeObserverToken = nil
        }
    }

    func ensurePlaybackObserver() {
        if timeObserverToken == nil {
            installPlaybackObserver()
        }
    }

    private func installPlaybackObserver() {
        let interval = CMTime(value: 1, timescale: 30)
        timeObserverToken = player.addPeriodicTimeObserver(forInterval: interval, queue: .main) { [weak self] time in
            MainActor.assumeIsolated {
                self?.handlePlaybackTick(at: CMTimeGetSeconds(time))
            }
        }
    }

    private func handlePlaybackTick(at seconds: Double) {
        guard player.rate > 0, seconds.isFinite else {
            lastSkippedCutEnd = -1
            return
        }
        if seconds < trimStart - 0.05 {
            player.seek(to: CMTime(seconds: trimStart, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
            return
        }
        if seconds >= trimEnd - 0.03 && trimEnd < duration - 0.05 {
            player.pause()
            player.seek(to: CMTime(seconds: trimEnd, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
            return
        }
        for cut in cutRanges where seconds >= cut.startSeconds && seconds < cut.endSeconds - 0.03 {
            if abs(lastSkippedCutEnd - cut.endSeconds) > 0.02 {
                lastSkippedCutEnd = cut.endSeconds
                let target = min(trimEnd, cut.endSeconds)
                player.seek(to: CMTime(seconds: target, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
            }
            return
        }
        lastSkippedCutEnd = -1
    }

    /// Applies the exact GPU auto-zoom & gradient beautify composition to the live `AVPlayerItem`
    /// so playback and scrubbing reflect export output in real time.
    func refreshLivePreview() {
        guard let item = player.currentItem else { return }
        let currentTime = player.currentTime()
        let wasPlaying = player.rate > 0

        let targetSize = resolvedVideoSize ?? CGSize(width: max(2, width), height: max(2, height))
        let videoComp = MediaExporter.makeDemoVideoComposition(
            for: item.asset,
            naturalSize: targetSize,
            clicks: clickEvents,
            autoZoomEnabled: autoZoomEnabled,
            autoZoomScale: CGFloat(autoZoomScale),
            beautifyEnabled: beautifyEnabled,
            beautifyBackground: beautifyBackground
        )
        item.videoComposition = videoComp

        // Force AVPlayer to repaint the current paused frame immediately with the new composition.
        if !wasPlaying, currentTime.isValid {
            player.seek(to: currentTime, toleranceBefore: .zero, toleranceAfter: .zero)
        }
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
        stepImages.removeValue(forKey: id)
        unavailableStepImages.remove(id)
        pendingStepPreviews.removeAll { $0.id == id }
        previewedStepTimes.removeValue(forKey: id)
    }

    func cancelStepPreviews() {
        stepPreviewTask?.cancel()
        stepPreviewTask = nil
        pendingStepPreviews.removeAll()
        previewedStepTimes.removeAll()
        stepImages.removeAll()
        unavailableStepImages.removeAll()
    }

    func requestStepPreview(for marker: StepMarker) {
        guard previewedStepTimes[marker.id] != marker.effectiveTimeSeconds else { return }
        pendingStepPreviews.removeAll { $0.id == marker.id }
        pendingStepPreviews.append(marker)
        unavailableStepImages.remove(marker.id)
        guard stepPreviewTask == nil else { return }
        stepPreviewTask = Task { [weak self] in
            while let model = self, !model.pendingStepPreviews.isEmpty, !Task.isCancelled {
                let next = model.pendingStepPreviews.removeFirst()
                let time = next.effectiveTimeSeconds
                let image = try? await MediaExporter.extractCrispFrame(
                    from: model.sourceURL, around: time, maximumSize: CGSize(width: 360, height: 224)
                )
                guard !Task.isCancelled else { return }
                if model.markers.first(where: { $0.id == next.id })?.effectiveTimeSeconds == time {
                    model.previewedStepTimes[next.id] = time
                    model.stepImages[next.id] = image
                    if image == nil { model.unavailableStepImages.insert(next.id) }
                }
            }
            guard !Task.isCancelled else { return }
            self?.stepPreviewTask = nil
        }
    }

    func copyMP4ToClipboard() {
        isWorking = true
        let opts = currentRenderOptions
        statusMessage = opts.needsVideoReencode
            ? L10n.t("正在 GPU 合成美化/运镜视频…", "Rendering beautified/zoomed video on GPU…")
            : L10n.t("正在准备复制视频…", "Preparing video for clipboard…")
        let src = sourceURL
        let fileName = ImageDocument.formatFilename(template: L10n.t("拾屏录屏-{date}-{time}", "CaptureAir-Recording-{date}-{time}"), appName: sourceAppName) + ".mp4"
        let targetURL = FileManager.default.temporaryDirectory.appending(path: fileName)
        Task {
            do {
                let needsExport = opts.needsVideoReencode
                    || !opts.cutRanges.isEmpty
                    || opts.trimStart > 0.05
                    || (duration - opts.trimEnd) > 0.05
                let readyURL: URL
                if needsExport {
                    readyURL = try await MediaExporter.exportDemoVideo(sourceURL: src, options: opts, to: targetURL)
                } else {
                    if FileManager.default.fileExists(atPath: targetURL.path) {
                        try FileManager.default.removeItem(at: targetURL)
                    }
                    try FileManager.default.copyItem(at: src, to: targetURL)
                    readyURL = targetURL
                }
                await MainActor.run {
                    let pb = NSPasteboard.general
                    pb.clearContents()
                    pb.writeObjects([readyURL as NSURL])
                    pb.setData(Data([1]), forType: ClipboardMonitor.internalMarkerType)
                    self.isWorking = false
                    self.statusMessage = L10n.t("已复制视频，可直接 ⌘V 发送到微信 / 飞书 / Slack", "Video copied. Paste with ⌘V in Slack, WeChat, or Lark.")
                }
            } catch {
                await MainActor.run {
                    self.isWorking = false
                    self.statusMessage = L10n.t("复制失败：\(error.localizedDescription)", "Copy failed: \(error.localizedDescription)")
                }
            }
        }
    }

    func exportMP4() {
        let panel = NSSavePanel()
        panel.title = L10n.t("导出 MP4 录屏", "Export MP4 Recording")
        panel.allowedContentTypes = [.mpeg4Movie]
        panel.nameFieldStringValue = ImageDocument.formatFilename(template: L10n.t("拾屏录屏-{date}-{time}", "CaptureAir-Recording-{date}-{time}"), appName: sourceAppName) + ".mp4"
        AirTheme.presentDialog(panel) { [weak self] res in
            guard let self, res == .OK, let dest = panel.url else { return }
            let opts = self.currentRenderOptions
            self.isWorking = true
            self.statusMessage = opts.needsVideoReencode
                ? L10n.t("正在 GPU 硬件合成演示视频…", "Rendering demo video on GPU…")
                : L10n.t("正在无损裁剪导出 MP4…", "Exporting lossless trimmed MP4…")
            let src = self.sourceURL
            Task {
                do {
                    let needsExport = opts.needsVideoReencode
                        || !opts.cutRanges.isEmpty
                        || opts.trimStart > 0.05
                        || (self.duration - opts.trimEnd) > 0.05
                    if needsExport {
                        _ = try await MediaExporter.exportDemoVideo(sourceURL: src, options: opts, to: dest)
                    } else {
                        if FileManager.default.fileExists(atPath: dest.path) {
                            try FileManager.default.removeItem(at: dest)
                        }
                        try FileManager.default.copyItem(at: src, to: dest)
                    }
                    await MainActor.run {
                        self.isWorking = false
                        self.statusMessage = L10n.t("已导出：\(dest.lastPathComponent)", "Exported: \(dest.lastPathComponent)")
                    }
                } catch {
                    await MainActor.run {
                        self.isWorking = false
                        self.statusMessage = L10n.t("导出失败：\(error.localizedDescription)", "Export failed: \(error.localizedDescription)")
                    }
                }
            }
        }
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
            self.isWorking = true
            self.statusMessage = L10n.t("正在提取并导出步骤画面…", "Extracting and exporting step frames…")
            Task {
                defer { self.isWorking = false }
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
