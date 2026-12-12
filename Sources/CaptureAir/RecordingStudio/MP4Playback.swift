import AVFoundation
import CaptureAirCore

@MainActor
final class MP4Playback {
    let player: AVPlayer
    var renderOptions: (() -> VideoDemoRenderOptions?)?
    var onTimeChange: ((Double) -> Void)?

    private let sourceURL: URL
    private let duration: Double
    private let fallbackSize: CGSize
    private var timeObserverToken: Any?
    private var lastSkippedCutEnd: Double = -1
    private var resolvedVideoSize: CGSize?
    private var pendingScrubTime: CMTime?
    private var isScrubSeeking = false

    init(sourceURL: URL, duration: Double, fallbackSize: CGSize) {
        self.sourceURL = sourceURL
        self.duration = duration
        self.fallbackSize = fallbackSize
        player = AVPlayer(url: sourceURL)
    }

    func preloadVideoNaturalSize(onReady: @escaping () -> Void) {
        let asset = AVURLAsset(url: sourceURL)
        Task {
            if let track = try? await asset.loadTracks(withMediaType: .video).first,
               let size = try? await track.load(.naturalSize),
               size.width >= 2, size.height >= 2 {
                await MainActor.run { [weak self] in
                    guard let self else { return }
                    self.resolvedVideoSize = size
                    onReady()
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

    func scrub(to seconds: Double) {
        if player.rate != 0 { player.pause() }
        pendingScrubTime = CMTime(seconds: seconds, preferredTimescale: 600)
        seekNextScrubTime()
    }

    private func seekNextScrubTime() {
        guard !isScrubSeeking, let time = pendingScrubTime else { return }
        pendingScrubTime = nil
        isScrubSeeking = true
        player.seek(to: time, toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] finished in
            Task { @MainActor in
                guard let self else { return }
                self.isScrubSeeking = false
                if finished, self.pendingScrubTime == nil {
                    self.onTimeChange?(CMTimeGetSeconds(self.player.currentTime()))
                }
                self.seekNextScrubTime()
            }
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
        guard seconds.isFinite else { return }
        if !isScrubSeeking { onTimeChange?(seconds) }
        guard player.rate > 0, let options = renderOptions?() else {
            lastSkippedCutEnd = -1
            return
        }
        if seconds < options.trimStart - 0.05 {
            player.seek(to: CMTime(seconds: options.trimStart, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
            return
        }
        if seconds >= options.trimEnd - 0.03 && options.trimEnd < duration - 0.05 {
            player.pause()
            player.seek(to: CMTime(seconds: options.trimEnd, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
            return
        }
        for cut in options.cutRanges where seconds >= cut.startSeconds && seconds < cut.endSeconds - 0.03 {
            if abs(lastSkippedCutEnd - cut.endSeconds) > 0.02 {
                lastSkippedCutEnd = cut.endSeconds
                let target = min(options.trimEnd, cut.endSeconds)
                player.seek(to: CMTime(seconds: target, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
            }
            return
        }
        lastSkippedCutEnd = -1
    }

    /// Applies the exact GPU auto-zoom & gradient beautify composition to the live `AVPlayerItem`
    /// so playback and scrubbing reflect export output in real time.
    func refresh(_ options: VideoDemoRenderOptions) {
        guard let item = player.currentItem else { return }
        let currentTime = player.currentTime()
        let wasPlaying = player.rate > 0

        let targetSize = resolvedVideoSize ?? fallbackSize
        let videoComp = MediaExporter.makeDemoVideoComposition(
            for: item.asset,
            naturalSize: targetSize,
            clicks: options.clickEvents,
            autoZoomEnabled: options.autoZoomEnabled,
            autoZoomScale: options.autoZoomScale,
            beautifyEnabled: options.beautifyEnabled,
            beautifyBackground: options.beautifyBackground
        )
        item.videoComposition = videoComp

        // Force AVPlayer to repaint the current paused frame immediately with the new composition.
        if !wasPlaying, currentTime.isValid {
            player.seek(to: currentTime, toleranceBefore: .zero, toleranceAfter: .zero)
        }
    }
}
