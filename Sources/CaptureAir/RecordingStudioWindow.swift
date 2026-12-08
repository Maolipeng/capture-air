import AppKit
// AVFoundation's older SDK annotations omit Sendable for AVAssetTrack.
@preconcurrency import AVFoundation
import AVKit
import CaptureAirCore
import SwiftUI
import UniformTypeIdentifiers

@MainActor
final class RecordingStudioWindowManager: NSObject, NSWindowDelegate {
    private var windows: [UUID: NSWindow] = [:]

    func open(
        media: RecordedMedia,
        onSaveToLibrary: @escaping (URL, Int, Int, Double, CGImage?, String?) -> Void
    ) {
        let id = UUID()
        let win: NSWindow
        switch media.payload {
        case .mp4(let url, let duration, let width, let height, let markers, let clickEvents):
            let model = MP4StudioModel(
                url: url, duration: duration, width: width, height: height,
                markers: markers, clickEvents: clickEvents,
                sourceAppName: media.sourceAppName, thumbnail: media.thumbnail,
                onSaveToLibrary: onSaveToLibrary
            )
            win = NSWindow(contentViewController: NSHostingController(rootView: MP4StudioView(model: model)))
            win.title = L10n.t("\(L10n.appName) · 录屏交付（\(width) × \(height)）", "\(L10n.appName) · Recording Studio (\(width) × \(height))")
            win.setContentSize(NSSize(width: 1040, height: 700))

        case .gif(let frames, let width, let height):
            let model = GIFStudioModel(frames: frames, width: width, height: height)
            win = NSWindow(contentViewController: NSHostingController(rootView: GIFStudioView(model: model)))
            win.title = L10n.t("\(L10n.appName) · GIF 导出（\(frames.count) 帧）", "\(L10n.appName) · GIF Studio (\(frames.count) frames)")
            win.setContentSize(NSSize(width: 780, height: 560))
        }

        win.styleMask = [.titled, .closable, .resizable, .miniaturizable]
        win.isReleasedWhenClosed = false
        AirTheme.styleWindow(win, unifiedToolbar: true, level: AirTheme.WindowPriority.workspace)
        win.center()
        win.delegate = self
        windows[id] = win
        AirTheme.presentWindow(win, level: AirTheme.WindowPriority.workspace)
    }

    func windowWillClose(_ notification: Notification) {
        guard let win = notification.object as? NSWindow,
              let key = windows.first(where: { $0.value === win })?.key else { return }
        windows.removeValue(forKey: key)
    }
}

// MARK: - MP4 Studio (Playback + Lossless Trim + Step Guide + Handoff to 拾音)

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

private struct MP4StudioView: View {
    @Bindable var model: MP4StudioModel

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Picker(L10n.t("视图", "View"), selection: $model.activeTab) {
                    Text(L10n.t("预览与首尾裁剪", "Preview & Trim")).tag(0)
                    Text(L10n.t("图文步骤稿 (\(model.markers.count))", "Step Guide (\(model.markers.count))")).tag(1)
                }
                .pickerStyle(.segmented)
                .frame(width: 300)

                Spacer()

                Button {
                    model.addMarkerAtCurrentPlayback()
                } label: {
                    Label(L10n.t("在当前帧添加步骤", "Add Step"), systemImage: "flag.badge.plus")
                }

                Button(L10n.t("在拾音中打开", "Open in Shiyin")) { model.openInRecorderApp() }
                Button(L10n.t("存入资料库", "Save to Library")) { model.saveToLibrary() }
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
            .background(.bar)

            Divider()

            if model.activeTab == 0 {
                trimAndPreviewTab
            } else {
                stepGuideTab
            }

            Divider()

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
        }
        .frame(minWidth: 860, minHeight: 540)
        .onDisappear { model.teardownPlaybackObserver() }
    }

    private var trimAndPreviewTab: some View {
        HStack(spacing: 0) {
            VStack(spacing: 12) {
                NativeVideoPlayerView(player: model.player)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .padding(.horizontal, 14)
                    .padding(.top, 12)
                    .onAppear { model.ensurePlaybackObserver() }
                    .onDisappear { model.player.pause() }

                AirInspectorSection(title: L10n.t("首尾裁剪与中间挖剪", "Trim & Mid-Cut"), icon: "scissors") {
                    let canTrim = model.duration >= 0.4
                    let maxStart = max(0.05, model.trimEnd - 0.1)
                    let minEnd = min(model.trimStart + 0.1, max(0.1, model.duration - 0.05))
                    VStack(spacing: 8) {
                        HStack {
                            Text(L10n.t("起点 \(MediaExporter.formatShortTime(model.trimStart))", "Start \(MediaExporter.formatShortTime(model.trimStart))"))
                                .font(.caption.monospacedDigit())
                                .frame(width: 84, alignment: .leading)
                            Slider(value: $model.trimStart, in: 0...maxStart)
                                .disabled(!canTrim)
                                .onChange(of: model.trimStart) { _, val in
                                    model.player.seek(to: CMTime(seconds: val, preferredTimescale: 600))
                                }
                            Text(L10n.t("终点 \(MediaExporter.formatShortTime(model.trimEnd))", "End \(MediaExporter.formatShortTime(model.trimEnd))"))
                                .font(.caption.monospacedDigit())
                                .frame(width: 84, alignment: .leading)
                            Slider(value: $model.trimEnd, in: minEnd...max(minEnd + 0.05, model.duration))
                                .disabled(!canTrim)
                                .onChange(of: model.trimEnd) { _, val in
                                    model.player.seek(to: CMTime(seconds: val, preferredTimescale: 600))
                                }
                        }

                        HStack(spacing: 8) {
                            Button {
                                model.markCutPointAtPlayhead()
                            } label: {
                                Label(
                                    model.pendingCutStart == nil
                                        ? L10n.t("标记挖剪起点", "Mark Cut Start")
                                        : L10n.t("设为挖剪终点", "Set Cut End"),
                                    systemImage: "scissors"
                                )
                            }
                            .controlSize(.small)

                            Button(L10n.t("快删当前 2 秒卡壳", "Quick Cut 2s")) {
                                model.cutTwoSecondsAtPlayhead()
                            }
                            .controlSize(.small)

                            Spacer()

                            if !model.cutRanges.isEmpty {
                                HStack(spacing: 6) {
                                    ForEach(model.cutRanges) { cut in
                                        HStack(spacing: 4) {
                                            Text(L10n.t("删 \(MediaExporter.formatShortTime(cut.startSeconds))–\(MediaExporter.formatShortTime(cut.endSeconds))", "Cut \(MediaExporter.formatShortTime(cut.startSeconds))–\(MediaExporter.formatShortTime(cut.endSeconds))"))
                                                .font(.system(size: 11, weight: .medium).monospacedDigit())
                                            Button {
                                                model.removeCutRange(id: cut.id)
                                            } label: {
                                                Image(systemName: "xmark.circle.fill")
                                                    .font(.system(size: 11))
                                            }
                                            .buttonStyle(.plain)
                                        }
                                        .padding(.horizontal, 7)
                                        .padding(.vertical, 3)
                                        .background(Color.red.opacity(0.12), in: Capsule())
                                    }
                                }
                            }
                        }
                    }
                }
                .padding(.horizontal, 14)
                .padding(.bottom, 12)
            }

            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    AirInspectorSection(title: L10n.t("自动运镜（点击平滑放大）", "Auto-Zoom (Smooth Click Zoom)"), icon: "scope") {
                        HStack {
                            Toggle(L10n.t("启用自动放大（实时预览）", "Enable Auto-Zoom (Live)"), isOn: $model.autoZoomEnabled)
                                .toggleStyle(.switch)
                                .controlSize(.small)
                                .disabled(model.clickEvents.isEmpty)
                                .onChange(of: model.autoZoomEnabled) { _, _ in
                                    model.refreshLivePreview()
                                }
                            Spacer()
                            Button {
                                model.addZoomPointAtCurrentPlayback()
                            } label: {
                                Label(L10n.t("加点", "Add"), systemImage: "plus.circle")
                                    .font(.system(size: 11, weight: .medium))
                            }
                            .buttonStyle(.plain)
                            .foregroundStyle(AirTheme.glacialBlue)
                            .help(L10n.t("在当前播放位置手动添加一个运镜放大点", "Add a manual zoom point at the current playhead"))
                        }

                        if model.clickEvents.isEmpty {
                            Text(L10n.t("本次录制未捕获区域内鼠标点击，可点右上角「加点」在当前帧手动添加运镜焦点。", "No clicks captured in this region. Click Add above to insert a manual zoom point."))
                                .font(AirType.caption)
                                .foregroundStyle(.secondary)
                        } else {
                            HStack(spacing: 6) {
                                Text(L10n.t("已启用 \(model.enabledClickCount) / \(model.clickEvents.count) 个运镜点", "\(model.enabledClickCount) / \(model.clickEvents.count) zoom points active"))
                                    .font(AirType.caption.monospacedDigit())
                                    .foregroundStyle(.secondary)
                                Spacer()
                                Button(L10n.t("全选", "All")) { model.setAllClickEvents(enabled: true) }
                                    .font(.system(size: 10.5))
                                    .buttonStyle(.plain)
                                    .foregroundStyle(AirTheme.glacialBlue)
                                Text("·").font(.caption2).foregroundStyle(.tertiary)
                                Button(L10n.t("全关", "None")) { model.setAllClickEvents(enabled: false) }
                                    .font(.system(size: 10.5))
                                    .buttonStyle(.plain)
                                    .foregroundStyle(.secondary)
                            }
                        }

                        if model.autoZoomEnabled && !model.clickEvents.isEmpty {
                            Picker(L10n.t("默认放大倍率", "Default Zoom Scale"), selection: $model.autoZoomScale) {
                                Text("1.5×").tag(1.5)
                                Text("1.65×").tag(1.65)
                                Text("2.0×").tag(2.0)
                            }
                            .pickerStyle(.segmented)
                            .onChange(of: model.autoZoomScale) { _, _ in
                                model.refreshLivePreview()
                            }

                            VStack(spacing: 5) {
                                ForEach(Array(model.clickEvents.enumerated()), id: \.element.id) { idx, click in
                                    clickEventRow(index: idx, click: click)
                                }
                            }
                        }
                    }

                    AirInspectorSection(title: L10n.t("演示美化背景与圆角", "Beautify Background & Corners"), icon: "sparkles.rectangle.stack") {
                        Toggle(L10n.t("启用渐变背景与圆角留白", "Gradient Background & Padding"), isOn: $model.beautifyEnabled)
                            .toggleStyle(.switch)
                            .controlSize(.small)
                            .onChange(of: model.beautifyEnabled) { _, _ in
                                model.refreshLivePreview()
                            }

                        if model.beautifyEnabled {
                            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 7), count: 4), spacing: 7) {
                                ForEach(BackgroundPreset.allCases.filter { $0 != .transparent }) { preset in
                                    let active = model.beautifyBackground == preset
                                    Button {
                                        model.beautifyBackground = preset
                                        model.refreshLivePreview()
                                    } label: {
                                        VStack(spacing: 3) {
                                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                                .fill(AirTheme.gradient(for: preset))
                                                .frame(height: 24)
                                                .overlay(
                                                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                                                        .strokeBorder(active ? AirTheme.glacialBlue : Color.primary.opacity(0.15), lineWidth: active ? 2 : 0.8)
                                                )
                                            Text(preset.title)
                                                .font(.system(size: 10.5, weight: active ? .semibold : .regular))
                                                .foregroundStyle(active ? AirTheme.glacialBlue : .secondary)
                                                .lineLimit(1)
                                        }
                                    }
                                    .buttonStyle(AirPressButtonStyle())
                                }
                            }
                        }
                    }

                    Text(model.currentRenderOptions.needsVideoReencode
                         ? L10n.t("实时预览与导出共享同一 GPU 管线，所见即所得；播放时自动跳过已挖剪片段。", "Preview and export share the same GPU pipeline; cut ranges are skipped during playback.")
                         : L10n.t("未启用画面增强：导出与复制走无损 Passthrough，秒级完成。", "No enhancements enabled: export & copy use fast lossless passthrough."))
                        .font(AirType.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(14)
            }
            .frame(width: 300)
            .background(.regularMaterial)
        }
    }

    @ViewBuilder
    private func clickEventRow(index: Int, click: RecordedClickEvent) -> some View {
        let isEditing = model.editingClickID == click.id
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Button {
                    model.toggleClickEvent(id: click.id)
                } label: {
                    Image(systemName: click.isEnabled ? "checkmark.circle.fill" : "circle")
                        .font(.system(size: 13))
                        .foregroundStyle(click.isEnabled ? AirTheme.glacialBlue : .secondary)
                }
                .buttonStyle(.plain)
                .help(click.isEnabled
                      ? L10n.t("点击暂时关闭此运镜点", "Click to disable this zoom point")
                      : L10n.t("点击启用此运镜点", "Click to enable this zoom point"))

                Button {
                    model.seekToClickEvent(click)
                } label: {
                    HStack(spacing: 4) {
                        Text("#\(index + 1)")
                            .font(.system(size: 10.5, weight: .semibold).monospacedDigit())
                            .foregroundStyle(.secondary)
                        Text(MediaExporter.formatShortTime(click.timestamp))
                            .font(.system(size: 11, weight: .semibold).monospacedDigit())
                        Text(MP4StudioModel.focusRegionLabel(x: click.normalizedX, y: click.normalizedY))
                            .font(.system(size: 10))
                            .foregroundStyle(.secondary)
                        if let custom = click.customScale {
                            Text(String(format: "%.1f×", custom))
                                .font(.system(size: 9.5, weight: .semibold).monospacedDigit())
                                .foregroundStyle(AirTheme.glacialBlue)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .opacity(click.isEnabled ? 1.0 : 0.45)
                .help(L10n.t("跳转到此运镜点实时预览", "Jump to this zoom point for live preview"))

                Button {
                    withAnimation(AirTheme.quickSpring) {
                        model.editingClickID = isEditing ? nil : click.id
                    }
                    model.seekToClickEvent(click)
                } label: {
                    Image(systemName: isEditing ? "slider.horizontal.3" : "scope")
                        .font(.system(size: 11))
                        .foregroundStyle(isEditing ? AirTheme.glacialBlue : .secondary)
                        .frame(width: 20, height: 20)
                }
                .buttonStyle(.plain)
                .help(L10n.t("微调此运镜点的焦点区域、倍率与时长", "Fine-tune focus area, zoom scale, and hold duration"))

                Button {
                    model.removeClickEvent(id: click.id)
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 18, height: 18)
                }
                .buttonStyle(.plain)
                .help(L10n.t("删除此点击运镜点", "Remove this zoom point"))
            }

            if isEditing {
                VStack(alignment: .leading, spacing: 7) {
                    HStack(spacing: 6) {
                        Text(L10n.t("时刻", "Time")).font(.system(size: 10.5)).foregroundStyle(.secondary)
                        Button("-0.5s") { model.nudgeClickTimestamp(id: click.id, delta: -0.5) }
                            .controlSize(.mini)
                        Button("+0.5s") { model.nudgeClickTimestamp(id: click.id, delta: 0.5) }
                            .controlSize(.mini)
                        Spacer()
                        Text(L10n.t("停留", "Hold")).font(.system(size: 10.5)).foregroundStyle(.secondary)
                        ForEach([(0.7, L10n.t("短", "Short")), (1.15, L10n.t("中", "Med")), (2.1, L10n.t("长", "Long"))], id: \.0) { dur, title in
                            let sel = abs(click.holdDuration - dur) < 0.2
                            Button(title) {
                                model.updateClickHoldDuration(id: click.id, holdDuration: dur)
                            }
                            .font(.system(size: 10, weight: sel ? .semibold : .regular))
                            .padding(.horizontal, 5)
                            .padding(.vertical, 2)
                            .background(sel ? AirTheme.glacialBlue.opacity(0.20) : Color.primary.opacity(0.06), in: Capsule())
                            .buttonStyle(.plain)
                        }
                    }

                    HStack(spacing: 5) {
                        Text(L10n.t("倍率", "Zoom")).font(.system(size: 10.5)).foregroundStyle(.secondary)
                        ForEach([(nil as CGFloat?, L10n.t("全局", "Auto")), (1.4, "1.4×"), (1.7, "1.7×"), (2.1, "2.1×")], id: \.1) { val, title in
                            let sel = (val == nil && click.customScale == nil)
                                || (val != nil && click.customScale != nil && abs(val! - click.customScale!) < 0.06)
                            Button(title) {
                                model.updateClickScale(id: click.id, customScale: val)
                            }
                            .font(.system(size: 10, weight: sel ? .semibold : .regular))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(sel ? AirTheme.glacialBlue.opacity(0.20) : Color.primary.opacity(0.06), in: Capsule())
                            .buttonStyle(.plain)
                        }
                    }

                    HStack(spacing: 8) {
                        Text(L10n.t("焦点位置", "Focus")).font(.system(size: 10.5)).foregroundStyle(.secondary)
                        let anchors: [CGFloat] = [0.2, 0.5, 0.8]
                        VStack(spacing: 3) {
                            ForEach(anchors, id: \.self) { ay in
                                HStack(spacing: 3) {
                                    ForEach(anchors, id: \.self) { ax in
                                        let near = abs(click.normalizedX - ax) < 0.16 && abs(click.normalizedY - ay) < 0.16
                                        Button {
                                            model.updateClickFocus(id: click.id, normalizedX: ax, normalizedY: ay)
                                        } label: {
                                            RoundedRectangle(cornerRadius: 3, style: .continuous)
                                                .fill(near ? AirTheme.glacialBlue : Color.primary.opacity(0.14))
                                                .frame(width: 24, height: 14)
                                        }
                                        .buttonStyle(.plain)
                                    }
                                }
                            }
                        }
                        Spacer()
                    }
                }
                .padding(.top, 3)
                .padding(.leading, 18)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(
            (isEditing ? AirTheme.glacialBlue.opacity(0.08) : Color.primary.opacity(0.04)),
            in: RoundedRectangle(cornerRadius: 7, style: .continuous)
        )
    }

    private var stepGuideTab: some View {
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
            }
        }
        .onDisappear { model.cancelStepPreviews() }
    }
}

// MARK: - Native AppKit AVPlayerView (avoids _AVKit_SwiftUI runtime metadata crash)

private struct NativeVideoPlayerView: NSViewRepresentable {
    let player: AVPlayer

    func makeNSView(context: Context) -> AVPlayerView {
        let view = AVPlayerView()
        view.player = player
        view.controlsStyle = .inline
        view.showsFullScreenToggleButton = false
        view.allowsPictureInPicturePlayback = false
        return view
    }

    func updateNSView(_ nsView: AVPlayerView, context: Context) {
        if nsView.player !== player {
            nsView.player = player
        }
    }
}

// MARK: - GIF Studio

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

private struct GIFStudioView: View {
    @Bindable var model: GIFStudioModel

    var body: some View {
        VStack(spacing: 12) {
            if let img = model.currentPreviewFrame {
                Image(decorative: img, scale: 2)
                    .resizable()
                    .scaledToFit()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color.black.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
            }

            GroupBox(L10n.t("GIF 范围与参数（已选 \(model.selectedFrames.count) / \(model.frames.count) 帧）", "GIF Range & Options (\(model.selectedFrames.count) / \(model.frames.count) frames)")) {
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

                    HStack(spacing: 16) {
                        Picker(L10n.t("最大长边", "Max Edge"), selection: $model.maxLongEdge) {
                            Text("640 px").tag(640)
                            Text("800 px").tag(800)
                            Text("960 px").tag(960)
                        }
                        .frame(width: 200)

                        Toggle(L10n.t("无限循环", "Loop Forever"), isOn: $model.loopForever)
                        Spacer()
                    }
                }
                .padding(6)
            }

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
        .task(id: model.previewIndex) { await model.loadPreview() }
    }
}
