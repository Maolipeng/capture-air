import AVFoundation
import CoreGraphics
import CoreImage
import Foundation
import ImageIO
import UniformTypeIdentifiers

public struct GIFFrame: @unchecked Sendable {
    public let image: CGImage
    public let timestamp: Double

    public init(image: CGImage, timestamp: Double) {
        self.image = image
        self.timestamp = timestamp
    }
}

public struct RecordedClickEvent: Identifiable, Codable, Equatable, Sendable {
    public let id: UUID
    public var timestamp: Double
    /// Normalized 0...1 from left edge of recorded frame.
    public var normalizedX: CGFloat
    /// Normalized 0...1 from top edge of recorded frame.
    public var normalizedY: CGFloat
    /// Whether this click triggers an auto-zoom (can be toggled off per-point without deleting).
    public var isEnabled: Bool
    /// Optional per-point zoom scale override (`nil` inherits global auto-zoom scale).
    public var customScale: CGFloat?
    /// How long the zoom holds at peak magnification in seconds.
    public var holdDuration: Double

    public init(
        id: UUID = UUID(),
        timestamp: Double,
        normalizedX: CGFloat,
        normalizedY: CGFloat,
        isEnabled: Bool = true,
        customScale: CGFloat? = nil,
        holdDuration: Double = 1.15
    ) {
        self.id = id
        self.timestamp = max(0, timestamp)
        self.normalizedX = min(max(0, normalizedX), 1)
        self.normalizedY = min(max(0, normalizedY), 1)
        self.isEnabled = isEnabled
        self.customScale = customScale.map { min(max(1.1, $0), 2.4) }
        self.holdDuration = min(max(0.3, holdDuration), 5.0)
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        timestamp = max(0, try c.decode(Double.self, forKey: .timestamp))
        normalizedX = min(max(0, try c.decode(CGFloat.self, forKey: .normalizedX)), 1)
        normalizedY = min(max(0, try c.decode(CGFloat.self, forKey: .normalizedY)), 1)
        isEnabled = try c.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? true
        customScale = try c.decodeIfPresent(CGFloat.self, forKey: .customScale)
        holdDuration = try c.decodeIfPresent(Double.self, forKey: .holdDuration) ?? 1.15
    }
}

public struct VideoCutRange: Identifiable, Codable, Equatable, Sendable {
    public let id: UUID
    public var startSeconds: Double
    public var endSeconds: Double

    public init(id: UUID = UUID(), startSeconds: Double, endSeconds: Double) {
        self.id = id
        self.startSeconds = min(startSeconds, endSeconds)
        self.endSeconds = max(startSeconds, endSeconds)
    }

    public var duration: Double { max(0, endSeconds - startSeconds) }
}

public struct VideoDemoRenderOptions: Equatable, Sendable {
    public var trimStart: Double
    public var trimEnd: Double
    public var cutRanges: [VideoCutRange]
    public var clickEvents: [RecordedClickEvent]
    public var autoZoomEnabled: Bool
    public var autoZoomScale: CGFloat
    public var beautifyEnabled: Bool
    public var beautifyBackground: BackgroundPreset

    public init(
        trimStart: Double,
        trimEnd: Double,
        cutRanges: [VideoCutRange] = [],
        clickEvents: [RecordedClickEvent] = [],
        autoZoomEnabled: Bool = false,
        autoZoomScale: CGFloat = 1.65,
        beautifyEnabled: Bool = false,
        beautifyBackground: BackgroundPreset = .ocean
    ) {
        self.trimStart = trimStart
        self.trimEnd = trimEnd
        self.cutRanges = cutRanges
        self.clickEvents = clickEvents
        self.autoZoomEnabled = autoZoomEnabled
        self.autoZoomScale = autoZoomScale
        self.beautifyEnabled = beautifyEnabled
        self.beautifyBackground = beautifyBackground
    }

    public var needsVideoReencode: Bool {
        beautifyEnabled || (autoZoomEnabled && clickEvents.contains(where: \.isEnabled))
    }
}

/// Pure timeline slicer supporting head/tail trim + multiple middle cut-out ranges,
/// plus timestamp remapping for click-driven auto-zoom.
public enum VideoTimelineSlicer {
    public static func keptSegments(
        trimStart: Double,
        trimEnd: Double,
        cutRanges: [VideoCutRange]
    ) -> [ClosedRange<Double>] {
        guard trimEnd > trimStart + 0.05 else { return [] }
        let clampedCuts = cutRanges
            .map { (max(trimStart, $0.startSeconds), min(trimEnd, $0.endSeconds)) }
            .filter { $0.1 - $0.0 >= 0.05 }
            .sorted { $0.0 < $1.0 }

        var mergedCuts: [(Double, Double)] = []
        for cut in clampedCuts {
            if let last = mergedCuts.last, cut.0 <= last.1 + 0.02 {
                mergedCuts[mergedCuts.count - 1].1 = max(last.1, cut.1)
            } else {
                mergedCuts.append(cut)
            }
        }

        var segments: [ClosedRange<Double>] = []
        var cursor = trimStart
        for (cutStart, cutEnd) in mergedCuts {
            if cutStart - cursor >= 0.05 {
                segments.append(cursor...cutStart)
            }
            cursor = max(cursor, cutEnd)
        }
        if trimEnd - cursor >= 0.05 {
            segments.append(cursor...trimEnd)
        }
        return segments
    }

    public static func remapClickEvents(
        _ clicks: [RecordedClickEvent],
        keptSegments: [ClosedRange<Double>]
    ) -> [RecordedClickEvent] {
        var result: [RecordedClickEvent] = []
        var accumulated = 0.0
        for seg in keptSegments {
            for click in clicks where click.isEnabled && click.timestamp >= seg.lowerBound && click.timestamp <= seg.upperBound {
                let mapped = accumulated + (click.timestamp - seg.lowerBound)
                result.append(RecordedClickEvent(
                    id: click.id,
                    timestamp: mapped,
                    normalizedX: click.normalizedX,
                    normalizedY: click.normalizedY,
                    isEnabled: true,
                    customScale: click.customScale,
                    holdDuration: click.holdDuration
                ))
            }
            accumulated += (seg.upperBound - seg.lowerBound)
        }
        return result.sorted { $0.timestamp < $1.timestamp }
    }
}

/// Smooth ease-in-out auto-zoom camera curve evaluated per video frame around recorded click points.
public enum VideoZoomCurve {
    public struct Sample: Equatable, Sendable {
        public let scale: CGFloat
        /// Normalized 0...1 focus center (top-left origin).
        public let centerX: CGFloat
        public let centerY: CGFloat
    }

    private static func easeInOut(_ t: Double) -> Double {
        let x = min(max(t, 0), 1)
        return x < 0.5 ? 4 * x * x * x : 1 - pow(-2 * x + 2, 3) / 2
    }

    public static func evaluate(
        at time: Double,
        clicks: [RecordedClickEvent],
        maxScale: CGFloat = 1.65
    ) -> Sample {
        Prepared(clicks: clicks).evaluate(at: time, maxScale: maxScale)
    }

    private static let zoomOut = 0.45

    struct Prepared: Sendable {
        private let clicks: [RecordedClickEvent]
        private let longestInfluence: Double

        init(clicks: [RecordedClickEvent]) {
            self.clicks = clicks.filter(\.isEnabled).sorted { $0.timestamp < $1.timestamp }
            longestInfluence = (self.clicks.map { max(0.3, $0.holdDuration) }.max() ?? 0) + VideoZoomCurve.zoomOut
        }

        var isEmpty: Bool { clicks.isEmpty }

        func evaluate(at time: Double, maxScale: CGFloat) -> Sample {
            var low = 0
            var high = clicks.count
            while low < high {
                let mid = low + (high - low) / 2
                if time - clicks[mid].timestamp > longestInfluence {
                    low = mid + 1
                } else {
                    high = mid
                }
            }
            return VideoZoomCurve.evaluate(at: time, nearbyClicks: clicks[low...], maxScale: maxScale)
        }
    }

    private static func evaluate(
        at time: Double, nearbyClicks: ArraySlice<RecordedClickEvent>, maxScale: CGFloat
    ) -> Sample {
        guard !nearbyClicks.isEmpty, maxScale > 1.02 else {
            return Sample(scale: 1.0, centerX: 0.5, centerY: 0.5)
        }
        let zoomIn = 0.35

        // Find active click window (either inside a click window or smoothly gliding between adjacent clicks)
        var bestWeight: Double = 0
        var weightedX: Double = 0
        var weightedY: Double = 0
        var weightedTargetScale: Double = 0
        var weightSum: Double = 0

        for click in nearbyClicks {
            let hold = max(0.3, click.holdDuration)
            let dt = time - click.timestamp
            if dt < -0.10 { break }
            let w: Double
            if dt > hold + zoomOut {
                w = 0
            } else if dt < zoomIn - 0.10 {
                w = easeInOut((dt + 0.10) / zoomIn)
            } else if dt <= hold {
                w = 1.0
            } else {
                w = 1.0 - easeInOut((dt - hold) / zoomOut)
            }
            if w > 0.001 {
                bestWeight = max(bestWeight, w)
                weightedX += Double(click.normalizedX) * w
                weightedY += Double(click.normalizedY) * w
                weightedTargetScale += Double(click.customScale ?? maxScale) * w
                weightSum += w
            }
        }

        guard bestWeight > 0.001, weightSum > 0 else {
            return Sample(scale: 1.0, centerX: 0.5, centerY: 0.5)
        }
        let cx = CGFloat(weightedX / weightSum)
        let cy = CGFloat(weightedY / weightSum)
        let targetScale = CGFloat(weightedTargetScale / weightSum)
        let scale = 1.0 + (targetScale - 1.0) * CGFloat(bestWeight)
        return Sample(scale: scale, centerX: cx, centerY: cy)
    }
}

public struct StepMarker: Identifiable, Codable, Equatable, Sendable {
    public let id: UUID
    public var timelineSeconds: Double
    public var frameOffsetSeconds: Double
    public var title: String
    public var note: String

    public init(
        id: UUID = UUID(),
        timelineSeconds: Double,
        frameOffsetSeconds: Double = 0,
        title: String = "",
        note: String = ""
    ) {
        self.id = id
        self.timelineSeconds = timelineSeconds
        self.frameOffsetSeconds = frameOffsetSeconds
        self.title = title
        self.note = note
    }

    public var effectiveTimeSeconds: Double {
        max(0, timelineSeconds + frameOffsetSeconds)
    }
}

public struct TranscriptSegment: Identifiable, Codable, Equatable, Sendable {
    public let id: UUID
    public let startSeconds: Double
    public let endSeconds: Double
    public let text: String

    public init(id: UUID = UUID(), startSeconds: Double, endSeconds: Double, text: String) {
        self.id = id
        self.startSeconds = startSeconds
        self.endSeconds = endSeconds
        self.text = text
    }
}

public enum MediaExportError: LocalizedError, Sendable {
    case emptyInput
    case exportFailed(String)
    case frameExtractionFailed

    public var errorDescription: String? {
        switch self {
        case .emptyInput: L10n.t("没有可导出的媒体片段。", "No media segments to export.")
        case .exportFailed(let reason): L10n.t("媒体导出失败：\(reason)", "Media export failed: \(reason)")
        case .frameExtractionFailed: L10n.t("无法从视频提取清晰帧。", "Unable to extract a sharp frame from video.")
        }
    }
}

public enum MediaExporter {

    // MARK: - GIF Encoding (ImageIO)

    public static func encodeGIF(
        frames: [GIFFrame],
        maxLongEdge: Int = 960,
        loopCount: Int = 0,
        defaultFrameDelay: Double = 0.1
    ) throws -> Data {
        guard !frames.isEmpty else { throw MediaExportError.emptyInput }
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(
            data, UTType.gif.identifier as CFString, frames.count, nil
        ) else {
            throw MediaExportError.exportFailed(L10n.t("无法创建 GIF 编码器", "Unable to create GIF encoder"))
        }
        try writeGIFFrames(
            to: dest, count: frames.count, timestamp: { frames[$0].timestamp },
            image: { frames[$0].image }, maxLongEdge: maxLongEdge,
            loopCount: loopCount, defaultFrameDelay: defaultFrameDelay
        )
        return data as Data
    }

    public static func exportGIF(
        frames: [GIFFrameArchive.Frame], maxLongEdge: Int, loopCount: Int, to url: URL
    ) throws {
        guard !frames.isEmpty else { throw MediaExportError.emptyInput }
        let fm = FileManager.default
        let staged = url.deletingLastPathComponent().appending(path: ".capture-air-\(UUID()).gif")
        defer { try? fm.removeItem(at: staged) }
        guard let destination = CGImageDestinationCreateWithURL(
            staged as CFURL, UTType.gif.identifier as CFString, frames.count, nil
        ) else {
            throw MediaExportError.exportFailed(L10n.t("无法创建 GIF 编码器", "Unable to create GIF encoder"))
        }
        try writeGIFFrames(
            to: destination, count: frames.count, timestamp: { frames[$0].timestamp },
            image: { frames[$0].loadImage(maxPixelSize: maxLongEdge) }, maxLongEdge: maxLongEdge,
            loopCount: loopCount, defaultFrameDelay: 0.1
        )
        if fm.fileExists(atPath: url.path) {
            _ = try fm.replaceItemAt(url, withItemAt: staged)
        } else {
            try fm.moveItem(at: staged, to: url)
        }
    }

    private static func writeGIFFrames(
        to dest: CGImageDestination, count: Int, timestamp: (Int) -> Double,
        image: (Int) -> CGImage?, maxLongEdge: Int, loopCount: Int, defaultFrameDelay: Double
    ) throws {
        let fileProps: [CFString: Any] = [
            kCGImagePropertyGIFDictionary: [
                kCGImagePropertyGIFLoopCount: loopCount
            ]
        ]
        CGImageDestinationSetProperties(dest, fileProps as CFDictionary)

        for index in 0..<count {
            try autoreleasepool {
                guard let frame = image(index) else { throw MediaExportError.frameExtractionFailed }
                let delay = index + 1 < count
                    ? min(max(timestamp(index + 1) - timestamp(index), 0.04), 1.0)
                    : defaultFrameDelay
                let scaled = scaleImageIfNeeded(frame, maxLongEdge: maxLongEdge)
                let frameProps: [CFString: Any] = [
                    kCGImagePropertyGIFDictionary: [
                        kCGImagePropertyGIFDelayTime: delay,
                        kCGImagePropertyGIFUnclampedDelayTime: delay
                    ]
                ]
                CGImageDestinationAddImage(dest, scaled, frameProps as CFDictionary)
            }
        }

        guard CGImageDestinationFinalize(dest) else {
            throw MediaExportError.exportFailed(L10n.t("GIF 封装失败", "Failed to finalize GIF"))
        }
    }

    private static func scaleImageIfNeeded(_ image: CGImage, maxLongEdge: Int) -> CGImage {
        let w = image.width
        let h = image.height
        let longest = max(w, h)
        guard longest > maxLongEdge, maxLongEdge > 0 else { return image }
        let ratio = CGFloat(maxLongEdge) / CGFloat(longest)
        let targetW = max(1, Int((CGFloat(w) * ratio).rounded()))
        let targetH = max(1, Int((CGFloat(h) * ratio).rounded()))
        let cs = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        guard let ctx = ImageDocument.bitmap(width: targetW, height: targetH, colorSpace: cs) else { return image }
        ctx.interpolationQuality = .high
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: targetW, height: targetH))
        return ctx.makeImage() ?? image
    }

    // MARK: - Audio Encoding Helpers

    /// Stereo 48 kHz AAC settings with explicit channel layout so both 2-channel system audio
    /// and 1-channel mono microphones (MacBook mic / AirPods HFP) encode cleanly in AVAssetWriter.
    public static func stereoAACAudioSettings(bitrate: Int = 128_000) -> [String: Any] {
        var layout = AudioChannelLayout()
        layout.mChannelLayoutTag = kAudioChannelLayoutTag_Stereo
        let layoutData = Data(bytes: &layout, count: MemoryLayout<AudioChannelLayout>.size)
        return [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: 48_000,
            AVNumberOfChannelsKey: 2,
            AVChannelLayoutKey: layoutData,
            AVEncoderBitRateKey: bitrate
        ]
    }

    // MARK: - Segment Stitching (Pause/Resume Continuous Timeline & Multi-Track Audio Mix)

    /// Concatenates one or more completed MP4 segments into a single continuous MP4,
    /// omitting paused intervals while preserving video and all audio tracks.
    /// When segments contain multiple audio tracks (e.g. System Audio + Microphone),
    /// mixes them into a single universal stereo AAC track so QuickTime / WeChat / Safari play both.
    public static func stitchSegments(_ segmentURLs: [URL], to outputURL: URL) async throws -> URL {
        guard !segmentURLs.isEmpty else { throw MediaExportError.emptyInput }

        // Inspect maximum audio track count across segments so we know whether mixing is required.
        var maxAudioTrackCount = 0
        for url in segmentURLs {
            let asset = AVURLAsset(url: url)
            let audioTracks = (try? await asset.loadTracks(withMediaType: .audio)) ?? []
            maxAudioTrackCount = max(maxAudioTrackCount, audioTracks.count)
        }

        if segmentURLs.count == 1 && maxAudioTrackCount <= 1 {
            if FileManager.default.fileExists(atPath: outputURL.path) {
                try FileManager.default.removeItem(at: outputURL)
            }
            try FileManager.default.copyItem(at: segmentURLs[0], to: outputURL)
            return outputURL
        }

        let composition = AVMutableComposition()
        guard let compVideo = composition.addMutableTrack(
            withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid
        ) else {
            throw MediaExportError.exportFailed(L10n.t("无法创建视频轨道", "Unable to create video track"))
        }
        var compAudioTracks: [AVMutableCompositionTrack] = []
        var cursor = CMTime.zero

        for url in segmentURLs {
            let asset = AVURLAsset(url: url)
            let duration = try await asset.load(.duration)
            guard duration.isValid, duration > .zero else { continue }
            let range = CMTimeRange(start: .zero, duration: duration)

            if let srcVideo = try await asset.loadTracks(withMediaType: .video).first {
                try compVideo.insertTimeRange(range, of: srcVideo, at: cursor)
            }
            let srcAudios = try await asset.loadTracks(withMediaType: .audio)
            for (idx, srcAudio) in srcAudios.enumerated() {
                while compAudioTracks.count <= idx {
                    guard let newTrack = composition.addMutableTrack(
                        withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid
                    ) else { break }
                    compAudioTracks.append(newTrack)
                }
                if idx < compAudioTracks.count {
                    let trackDuration = (try? await srcAudio.load(.timeRange).duration) ?? duration
                    let clampedDuration = CMTimeMinimum(duration, trackDuration)
                    if clampedDuration.isValid, clampedDuration > .zero {
                        try compAudioTracks[idx].insertTimeRange(
                            CMTimeRange(start: .zero, duration: clampedDuration),
                            of: srcAudio,
                            at: cursor
                        )
                    }
                }
            }
            cursor = CMTimeAdd(cursor, duration)
        }

        let needsAudioMix = compAudioTracks.count > 1
        var audioMix: AVAudioMix?
        if needsAudioMix {
            let mix = AVMutableAudioMix()
            mix.inputParameters = compAudioTracks.map { track in
                let params = AVMutableAudioMixInputParameters(track: track)
                params.setVolume(1.0, at: .zero)
                return params
            }
            audioMix = mix
        }

        return try await exportComposition(
            composition,
            timeRange: nil,
            audioMix: audioMix,
            preferPassthrough: !needsAudioMix,
            to: outputURL
        )
    }

    // MARK: - Lossless Head/Tail Trim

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
        to outputURL: URL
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
            return try await exportComposition(composition, timeRange: nil, preferPassthrough: true, to: outputURL)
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
            to: outputURL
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

    private static func exportComposition(
        _ asset: AVAsset,
        timeRange: CMTimeRange?,
        audioMix: AVAudioMix? = nil,
        videoComposition: AVVideoComposition? = nil,
        preferPassthrough: Bool = true,
        to outputURL: URL
    ) async throws -> URL {
        if FileManager.default.fileExists(atPath: outputURL.path) {
            try FileManager.default.removeItem(at: outputURL)
        }
        let primaryPreset = (preferPassthrough && videoComposition == nil) ? AVAssetExportPresetPassthrough : AVAssetExportPresetHighestQuality
        guard let session = AVAssetExportSession(asset: asset, presetName: primaryPreset)
                ?? AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetHighestQuality) else {
            throw MediaExportError.exportFailed(L10n.t("无法初始化导出会话", "Unable to initialize export session"))
        }
        session.outputURL = outputURL
        session.outputFileType = .mp4
        session.shouldOptimizeForNetworkUse = true
        if let timeRange { session.timeRange = timeRange }
        if let audioMix { session.audioMix = audioMix }
        if let videoComposition { session.videoComposition = videoComposition }

        final class ExportBox: @unchecked Sendable {
            let session: AVAssetExportSession
            init(_ session: AVAssetExportSession) { self.session = session }
        }
        let box = ExportBox(session)

        return try await withCheckedThrowingContinuation { continuation in
            box.session.exportAsynchronously {
                switch box.session.status {
                case .completed:
                    continuation.resume(returning: outputURL)
                case .failed:
                    continuation.resume(throwing: MediaExportError.exportFailed(box.session.error?.localizedDescription ?? L10n.t("未知错误", "Unknown error")))
                case .cancelled:
                    continuation.resume(throwing: CancellationError())
                default:
                    continuation.resume(throwing: MediaExportError.exportFailed(L10n.t("导出状态异常", "Unexpected export status")))
                }
            }
        }
    }

    // MARK: - Crisp Frame Extraction for Step-by-Step Guides

    /// Samples up to 3 nearby frames around `timeSeconds` and picks the sharpest one.
    public static func extractCrispFrame(
        from videoURL: URL,
        around timeSeconds: Double,
        spreadSeconds: Double = 0.15,
        maximumSize: CGSize = .zero
    ) async throws -> CGImage {
        let asset = AVURLAsset(url: videoURL)
        let duration = try await asset.load(.duration)
        let maxSec = max(0, CMTimeGetSeconds(duration))

        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = maximumSize
        generator.requestedTimeToleranceBefore = CMTime(seconds: 0.05, preferredTimescale: 600)
        generator.requestedTimeToleranceAfter = CMTime(seconds: 0.05, preferredTimescale: 600)

        let offsets: [Double] = spreadSeconds > 0 ? [-spreadSeconds, 0, spreadSeconds] : [0]
        var best: (image: CGImage, sharpness: Double)?

        for offset in offsets {
            try Task.checkCancellation()
            let t = min(max(0, timeSeconds + offset), maxSec)
            let cm = CMTime(seconds: t, preferredTimescale: 600)
            if let img = try? await generator.image(at: cm).image {
                let score = sharpnessScore(of: img)
                if best.map({ score > $0.sharpness }) ?? true {
                    best = (img, score)
                }
            }
        }
        try Task.checkCancellation()
        guard let winner = best?.image else { throw MediaExportError.frameExtractionFailed }
        return winner
    }

    private static func sharpnessScore(of image: CGImage) -> Double {
        let w = min(image.width, 160)
        let h = min(image.height, 90)
        guard w >= 4, h >= 4 else { return 0 }
        var gray = [UInt8](repeating: 0, count: w * h)
        let cs = CGColorSpaceCreateDeviceGray()
        guard let ctx = CGContext(
            data: &gray, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
            space: cs, bitmapInfo: CGImageAlphaInfo.none.rawValue
        ) else { return 0 }
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        var gradSum = 0
        for y in 1..<(h - 1) {
            let row = y * w
            for x in 1..<(w - 1) {
                let gx = abs(Int(gray[row + x + 1]) - Int(gray[row + x - 1]))
                let gy = abs(Int(gray[row + w + x]) - Int(gray[row - w + x]))
                gradSum += gx + gy
            }
        }
        return Double(gradSum) / Double(w * h)
    }

    // MARK: - Step-by-Step Guide & Subtitle Export

    public static func exportStepGuide(
        title: String,
        steps: [(marker: StepMarker, image: CGImage)],
        to directoryURL: URL
    ) throws -> URL {
        guard !steps.isEmpty else { throw MediaExportError.emptyInput }
        var writer = try StepGuideWriter(title: title, directory: directoryURL)
        for (index, item) in steps.enumerated() {
            try writer.append(item.marker, image: item.image, number: index + 1)
        }
        return try writer.finish()
    }

    public static func exportStepGuide(
        title: String, markers: [StepMarker], videoURL: URL, to directoryURL: URL
    ) async throws -> URL {
        guard !markers.isEmpty else { throw MediaExportError.emptyInput }
        var writer: StepGuideWriter?
        var written = 0
        for marker in markers {
            try Task.checkCancellation()
            let image = try? await extractCrispFrame(from: videoURL, around: marker.effectiveTimeSeconds)
            try Task.checkCancellation()
            guard let image else { continue }
            if writer == nil { writer = try StepGuideWriter(title: title, directory: directoryURL) }
            written += 1
            try writer?.append(marker, image: image, number: written)
        }
        guard let writer else { throw MediaExportError.frameExtractionFailed }
        return try writer.finish()
    }

    private struct StepGuideWriter {
        let directory: URL
        var md: [String]

        init(title: String, directory: URL) throws {
            self.directory = directory
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let heading = title.trimmingCharacters(in: .whitespacesAndNewlines)
            md = ["# \(heading.isEmpty ? L10n.t("操作步骤稿", "Step-by-Step Guide") : heading)", ""]
        }

        mutating func append(_ marker: StepMarker, image: CGImage, number num: Int) throws {
            let imgName = String(format: "step-%02d.png", num)
            let imgURL = directory.appending(path: imgName)
            let png = try ImageDocument.pngData(image)
            try png.write(to: imgURL, options: .atomic)

            let stepTitle = marker.title.trimmingCharacters(in: .whitespacesAndNewlines)
            let timeStr = MediaExporter.formatShortTime(marker.effectiveTimeSeconds)
            let fallbackStep = L10n.t("步骤 \(num)", "Step \(num)")
            md.append(L10n.t("## \(num). \(stepTitle.isEmpty ? fallbackStep : stepTitle)（\(timeStr)）", "## \(num). \(stepTitle.isEmpty ? fallbackStep : stepTitle) (\(timeStr))"))
            md.append("")
            let note = marker.note.trimmingCharacters(in: .whitespacesAndNewlines)
            if !note.isEmpty {
                md.append(note)
                md.append("")
            }
            md.append("![\(fallbackStep)](./\(imgName))")
            md.append("")
        }

        func finish() throws -> URL {
            let mdURL = directory.appending(path: "steps.md")
            try Data(md.joined(separator: "\n").utf8).write(to: mdURL, options: .atomic)
            return mdURL
        }
    }

    public static func formatSRT(_ segments: [TranscriptSegment]) -> String {
        segments.enumerated().map { idx, seg in
            "\(idx + 1)\n\(formatSRTTime(seg.startSeconds)) --> \(formatSRTTime(seg.endSeconds))\n\(seg.text)"
        }.joined(separator: "\n\n")
    }

    public static func formatTXT(_ segments: [TranscriptSegment]) -> String {
        segments.map { "[\(formatShortTime($0.startSeconds))] \($0.text)" }.joined(separator: "\n")
    }

    public static func formatJSON(_ segments: [TranscriptSegment]) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(segments)
    }

    public static func formatShortTime(_ seconds: Double) -> String {
        let total = max(0, Int(seconds.rounded()))
        return String(format: "%02d:%02d", total / 60, total % 60)
    }

    private static func formatSRTTime(_ seconds: Double) -> String {
        let clamped = max(0, seconds)
        let ms = Int((clamped * 1000).rounded())
        let h = ms / 3_600_000
        let m = (ms % 3_600_000) / 60_000
        let s = (ms % 60_000) / 1000
        let rem = ms % 1000
        return String(format: "%02d:%02d:%02d,%03d", h, m, s, rem)
    }
}
