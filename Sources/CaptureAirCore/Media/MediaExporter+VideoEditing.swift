import AVFoundation
import CoreGraphics
import CoreImage
import Foundation

extension MediaExporter {
    public static func trimVideo(
        sourceURL: URL,
        startSeconds: Double,
        endSeconds: Double,
        to outputURL: URL
    ) async throws -> URL {
        let asset = AVURLAsset(url: sourceURL)
        let duration = try await asset.load(.duration)
        let totalSec = max(0, CMTimeGetSeconds(duration))
        let clampedStart = min(max(0, startSeconds), totalSec)
        let clampedEnd = min(max(clampedStart + 0.1, endSeconds), totalSec)
        let range = CMTimeRange(
            start: CMTime(seconds: clampedStart, preferredTimescale: 600),
            end: CMTime(seconds: clampedEnd, preferredTimescale: 600)
        )
        return try await exportComposition(asset, timeRange: range, to: outputURL)
    }

    /// Exports an MP4 with head/tail trim, optional middle cut-outs, and optional GPU-accelerated
    /// gradient beautification + click-driven smooth auto-zoom. Falls back to instant lossless
    /// Passthrough whenever visual re-encoding is not requested.
    public static func exportDemoVideo(
        sourceURL: URL,
        options: VideoDemoRenderOptions,
        to outputURL: URL,
        progress: @escaping @Sendable (MediaExportProgress) -> Void = { _ in }
    ) async throws -> URL {
        let asset = AVURLAsset(url: sourceURL)
        let totalDuration = try await asset.load(.duration)
        let totalSec = max(0.1, CMTimeGetSeconds(totalDuration))
        let clampedStart = min(max(0, options.trimStart), max(0, totalSec - 0.1))
        let clampedEnd = min(max(clampedStart + 0.1, options.trimEnd), totalSec)

        let kept = VideoTimelineSlicer.keptSegments(
            trimStart: clampedStart,
            trimEnd: clampedEnd,
            cutRanges: options.cutRanges
        )
        guard !kept.isEmpty else { throw MediaExportError.emptyInput }

        let composition = AVMutableComposition()
        guard let compVideo = composition.addMutableTrack(
            withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid
        ) else {
            throw MediaExportError.exportFailed(L10n.t("无法创建视频轨道", "Unable to create video track"))
        }
        let sourceVideoTracks = try await asset.loadTracks(withMediaType: .video)
        guard let srcVideo = sourceVideoTracks.first else {
            throw MediaExportError.exportFailed(L10n.t("未找到视频轨道", "No video track found"))
        }
        let sourceAudioTracks = (try? await asset.loadTracks(withMediaType: .audio)) ?? []
        let compAudio = sourceAudioTracks.isEmpty ? nil : composition.addMutableTrack(
            withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid
        )

        var cursor = CMTime.zero
        for seg in kept {
            try Task.checkCancellation()
            let range = CMTimeRange(
                start: CMTime(seconds: seg.lowerBound, preferredTimescale: 600),
                end: CMTime(seconds: seg.upperBound, preferredTimescale: 600)
            )
            try compVideo.insertTimeRange(range, of: srcVideo, at: cursor)
            if let compAudio, let srcAudio = sourceAudioTracks.first {
                try? compAudio.insertTimeRange(range, of: srcAudio, at: cursor)
            }
            cursor = cursor + range.duration
        }

        if !options.needsVideoReencode {
            return try await exportComposition(composition, timeRange: nil, preferPassthrough: true, to: outputURL, progress: progress)
        }

        let naturalSize = try await srcVideo.load(.naturalSize)
        let remappedClicks = options.autoZoomEnabled
            ? VideoTimelineSlicer.remapClickEvents(options.clickEvents, keptSegments: kept)
            : []

        let videoComp = makeDemoVideoComposition(
            for: composition,
            naturalSize: naturalSize,
            clicks: remappedClicks,
            autoZoomEnabled: options.autoZoomEnabled,
            autoZoomScale: options.autoZoomScale,
            beautifyEnabled: options.beautifyEnabled,
            beautifyBackground: options.beautifyBackground
        )

        return try await exportComposition(
            composition,
            timeRange: nil,
            videoComposition: videoComp,
            preferPassthrough: videoComp == nil,
            to: outputURL, progress: progress
        )
    }

    /// Builds a GPU-accelerated `AVVideoComposition` applying smooth click-driven auto-zoom and/or
    /// gradient canvas beautify with rounded corners. Shared by both live `AVPlayerItem` preview and final export.
    public static func makeDemoVideoComposition(
        for asset: AVAsset,
        naturalSize: CGSize,
        clicks: [RecordedClickEvent],
        autoZoomEnabled: Bool,
        autoZoomScale: CGFloat,
        beautifyEnabled: Bool,
        beautifyBackground: BackgroundPreset
    ) -> AVVideoComposition? {
        let zoomCurve = VideoZoomCurve.Prepared(clicks: autoZoomEnabled ? clicks : [])
        let autoZoomOn = !zoomCurve.isEmpty
        let beautifyOn = beautifyEnabled
        guard autoZoomOn || beautifyOn else { return nil }

        let srcW = max(2, naturalSize.width)
        let srcH = max(2, naturalSize.height)
        let pad: CGFloat = beautifyOn ? max(28, min(srcW, srcH) * 0.055).rounded() : 0
        let outW = (Int((srcW + pad * 2).rounded()) / 2) * 2
        let outH = (Int((srcH + pad * 2).rounded()) / 2) * 2
        let renderSize = CGSize(width: outW, height: outH)

        let staticBackdrop: CIImage? = beautifyOn
            ? makeGradientBackdropCI(preset: beautifyBackground, size: renderSize)
            : nil
        let roundedMask: CIImage? = beautifyOn
            ? makeRoundedRectMaskCI(
                rect: CGRect(x: pad, y: pad, width: srcW, height: srcH),
                cornerRadius: max(12, min(srcW, srcH) * 0.022),
                canvasSize: renderSize
            )
            : nil
        let zoomScale = max(1.1, min(autoZoomScale, 2.4))

        let videoComp = AVMutableVideoComposition(asset: asset) { request in
            var frame = request.sourceImage.clampedToExtent()
            let extent = CGRect(x: 0, y: 0, width: srcW, height: srcH)

            if autoZoomOn {
                let t = CMTimeGetSeconds(request.compositionTime)
                let sample = zoomCurve.evaluate(at: t, maxScale: zoomScale)
                if sample.scale > 1.005 {
                    let s = sample.scale
                    // CoreImage origin is bottom-left; recorded clicks are top-left normalized.
                    let fx = sample.centerX * srcW
                    let fy = (1.0 - sample.centerY) * srcH
                    var tx = srcW * 0.5 - fx * s
                    var ty = srcH * 0.5 - fy * s
                    // Clamp translation so zoomed frame never shows black margins.
                    tx = min(0, max(srcW - srcW * s, tx))
                    ty = min(0, max(srcH - srcH * s, ty))
                    frame = frame
                        .transformed(by: CGAffineTransform(scaleX: s, y: s).concatenating(CGAffineTransform(translationX: tx, y: ty)))
                        .cropped(to: extent)
                } else {
                    frame = frame.cropped(to: extent)
                }
            } else {
                frame = frame.cropped(to: extent)
            }

            if beautifyOn, let backdrop = staticBackdrop, let mask = roundedMask {
                let positioned = frame.transformed(by: CGAffineTransform(translationX: pad, y: pad))
                let blended = CIFilter(name: "CIBlendWithMask", parameters: [
                    kCIInputImageKey: positioned,
                    kCIInputBackgroundImageKey: backdrop,
                    kCIInputMaskImageKey: mask
                ])?.outputImage ?? positioned.composited(over: backdrop)
                request.finish(with: blended.cropped(to: CGRect(origin: .zero, size: renderSize)), context: ImageDocument.sharedCIContext)
            } else {
                request.finish(with: frame, context: ImageDocument.sharedCIContext)
            }
        }
        videoComp.renderSize = renderSize
        videoComp.frameDuration = CMTime(value: 1, timescale: 30)
        return videoComp
    }

    private static func makeGradientBackdropCI(preset: BackgroundPreset, size: CGSize) -> CIImage? {
        let w = max(2, Int(size.width))
        let h = max(2, Int(size.height))
        let cs = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        guard let ctx = ImageDocument.bitmap(width: w, height: h, colorSpace: cs) else { return nil }
        let colors = preset.gradientColors
        if colors.count >= 2, let grad = CGGradient(colorsSpace: cs, colors: colors as CFArray, locations: nil) {
            ctx.drawLinearGradient(grad, start: CGPoint(x: 0, y: CGFloat(h)), end: CGPoint(x: CGFloat(w), y: 0), options: [])
        } else if let c = colors.first {
            ctx.setFillColor(c)
            ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        } else {
            ctx.setFillColor(CGColor(srgbRed: 0.09, green: 0.13, blue: 0.22, alpha: 1))
            ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        }
        guard let cg = ctx.makeImage() else { return nil }
        return CIImage(cgImage: cg)
    }

    private static func makeRoundedRectMaskCI(rect: CGRect, cornerRadius: CGFloat, canvasSize: CGSize) -> CIImage? {
        let w = max(2, Int(canvasSize.width))
        let h = max(2, Int(canvasSize.height))
        let cs = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        guard let ctx = ImageDocument.bitmap(width: w, height: h, colorSpace: cs) else { return nil }
        ctx.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        let path = CGPath(roundedRect: rect, cornerWidth: cornerRadius, cornerHeight: cornerRadius, transform: nil)
        ctx.addPath(path)
        ctx.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
        ctx.fillPath()
        guard let cg = ctx.makeImage() else { return nil }
        return CIImage(cgImage: cg)
    }

    static func exportComposition(
        _ asset: AVAsset,
        timeRange: CMTimeRange?,
        audioMix: AVAudioMix? = nil,
        videoComposition: AVVideoComposition? = nil,
        preferPassthrough: Bool = true,
        to outputURL: URL,
        progress: @escaping @Sendable (MediaExportProgress) -> Void = { _ in }
    ) async throws -> URL {
        try Task.checkCancellation()
        try MediaExportFile.checkVolume(for: outputURL)
        let fm = FileManager.default
        let stageDirectory = outputURL.deletingLastPathComponent()
            .appending(path: ".capture-air-\(UUID())", directoryHint: .isDirectory)
        try fm.createDirectory(at: stageDirectory, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: stageDirectory) }
        let staged = stageDirectory.appending(path: "output.mp4")
        let primaryPreset = (preferPassthrough && videoComposition == nil) ? AVAssetExportPresetPassthrough : AVAssetExportPresetHighestQuality
        guard let session = AVAssetExportSession(asset: asset, presetName: primaryPreset)
                ?? AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetHighestQuality) else {
            throw MediaExportError.exportFailed(L10n.t("无法初始化导出会话", "Unable to initialize export session"))
        }
        session.outputURL = staged
        session.outputFileType = .mp4
        session.shouldOptimizeForNetworkUse = true
        if let timeRange { session.timeRange = timeRange }
        if let audioMix { session.audioMix = audioMix }
        if let videoComposition { session.videoComposition = videoComposition }

        let export = CancellableAssetExport(session: session)
        progress(.processing(fraction: nil))
        let polling = Task {
            while !Task.isCancelled {
                let value = Double(export.session.progress)
                if value > 0 { progress(.processing(fraction: value)) }
                try? await Task.sleep(for: .milliseconds(120))
            }
        }
        defer { polling.cancel() }

        try await withTaskCancellationHandler {
            try await export.run()
        } onCancel: {
            export.cancel()
        }

        polling.cancel()
        progress(.finalizing)
        try MediaExportFile.publish(staged, to: outputURL)
        return outputURL
    }
}

private final class CancellableAssetExport: @unchecked Sendable {
    let session: AVAssetExportSession
    private let lock = NSLock()
    private var started = false
    private var cancelled = false

    init(session: AVAssetExportSession) {
        self.session = session
    }

    func run() async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            lock.withLock {
                guard !cancelled else {
                    continuation.resume(throwing: CancellationError())
                    return
                }
                started = true
                session.exportAsynchronously { [self] in
                    switch session.status {
                    case .completed: continuation.resume()
                    case .cancelled: continuation.resume(throwing: CancellationError())
                    default:
                        let detail = session.error?.localizedDescription ?? L10n.t("导出状态异常", "Unexpected export status")
                        continuation.resume(throwing: MediaExportError.exportFailed(detail))
                    }
                }
            }
        }
    }

    func cancel() {
        let shouldCancel = lock.withLock {
            cancelled = true
            return started
        }
        if shouldCancel { session.cancelExport() }
    }
}
