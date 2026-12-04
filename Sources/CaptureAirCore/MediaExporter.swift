import AVFoundation
import CoreGraphics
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
        case .emptyInput: "没有可导出的媒体片段。"
        case .exportFailed(let reason): "媒体导出失败：\(reason)"
        case .frameExtractionFailed: "无法从视频提取清晰帧。"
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
            throw MediaExportError.exportFailed("无法创建 GIF 编码器")
        }

        let fileProps: [CFString: Any] = [
            kCGImagePropertyGIFDictionary: [
                kCGImagePropertyGIFLoopCount: loopCount
            ]
        ]
        CGImageDestinationSetProperties(dest, fileProps as CFDictionary)

        for (index, frame) in frames.enumerated() {
            let delay: Double
            if index + 1 < frames.count {
                delay = min(max(frames[index + 1].timestamp - frame.timestamp, 0.04), 1.0)
            } else {
                delay = defaultFrameDelay
            }
            let scaled = scaleImageIfNeeded(frame.image, maxLongEdge: maxLongEdge)
            let frameProps: [CFString: Any] = [
                kCGImagePropertyGIFDictionary: [
                    kCGImagePropertyGIFDelayTime: delay,
                    kCGImagePropertyGIFUnclampedDelayTime: delay
                ]
            ]
            CGImageDestinationAddImage(dest, scaled, frameProps as CFDictionary)
        }

        guard CGImageDestinationFinalize(dest) else {
            throw MediaExportError.exportFailed("GIF 封装失败")
        }
        return data as Data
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
            throw MediaExportError.exportFailed("无法创建视频轨道")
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

    private static func exportComposition(
        _ asset: AVAsset,
        timeRange: CMTimeRange?,
        audioMix: AVAudioMix? = nil,
        preferPassthrough: Bool = true,
        to outputURL: URL
    ) async throws -> URL {
        if FileManager.default.fileExists(atPath: outputURL.path) {
            try FileManager.default.removeItem(at: outputURL)
        }
        let primaryPreset = preferPassthrough ? AVAssetExportPresetPassthrough : AVAssetExportPresetHighestQuality
        guard let session = AVAssetExportSession(asset: asset, presetName: primaryPreset)
                ?? AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetHighestQuality) else {
            throw MediaExportError.exportFailed("无法初始化导出会话")
        }
        session.outputURL = outputURL
        session.outputFileType = .mp4
        session.shouldOptimizeForNetworkUse = true
        if let timeRange { session.timeRange = timeRange }
        if let audioMix { session.audioMix = audioMix }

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
                    continuation.resume(throwing: MediaExportError.exportFailed(box.session.error?.localizedDescription ?? "未知错误"))
                case .cancelled:
                    continuation.resume(throwing: CancellationError())
                default:
                    continuation.resume(throwing: MediaExportError.exportFailed("导出状态异常"))
                }
            }
        }
    }

    // MARK: - Crisp Frame Extraction for Step-by-Step Guides

    /// Samples up to 3 nearby frames around `timeSeconds` and picks the sharpest one.
    public static func extractCrispFrame(
        from videoURL: URL,
        around timeSeconds: Double,
        spreadSeconds: Double = 0.15
    ) async throws -> CGImage {
        let asset = AVURLAsset(url: videoURL)
        let duration = try await asset.load(.duration)
        let maxSec = max(0, CMTimeGetSeconds(duration))

        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.requestedTimeToleranceBefore = CMTime(seconds: 0.05, preferredTimescale: 600)
        generator.requestedTimeToleranceAfter = CMTime(seconds: 0.05, preferredTimescale: 600)

        let offsets: [Double] = spreadSeconds > 0 ? [-spreadSeconds, 0, spreadSeconds] : [0]
        var best: (image: CGImage, sharpness: Double)?

        for offset in offsets {
            let t = min(max(0, timeSeconds + offset), maxSec)
            let cm = CMTime(seconds: t, preferredTimescale: 600)
            if let img = try? await generator.image(at: cm).image {
                let score = sharpnessScore(of: img)
                if best.map({ score > $0.sharpness }) ?? true {
                    best = (img, score)
                }
            }
        }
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
        let fm = FileManager.default
        if !fm.fileExists(atPath: directoryURL.path) {
            try fm.createDirectory(at: directoryURL, withIntermediateDirectories: true)
        }

        let heading = title.trimmingCharacters(in: .whitespacesAndNewlines)
        var md: [String] = ["# \(heading.isEmpty ? "操作步骤稿" : heading)", ""]

        for (index, item) in steps.enumerated() {
            let num = index + 1
            let imgName = String(format: "step-%02d.png", num)
            let imgURL = directoryURL.appending(path: imgName)
            let png = try ImageDocument.pngData(item.image)
            try png.write(to: imgURL, options: .atomic)

            let stepTitle = item.marker.title.trimmingCharacters(in: .whitespacesAndNewlines)
            let timeStr = formatShortTime(item.marker.effectiveTimeSeconds)
            md.append("## \(num). \(stepTitle.isEmpty ? "步骤 \(num)" : stepTitle)（\(timeStr)）")
            md.append("")
            let note = item.marker.note.trimmingCharacters(in: .whitespacesAndNewlines)
            if !note.isEmpty {
                md.append(note)
                md.append("")
            }
            md.append("![步骤 \(num)](./\(imgName))")
            md.append("")
        }

        let mdURL = directoryURL.appending(path: "steps.md")
        try Data(md.joined(separator: "\n").utf8).write(to: mdURL, options: .atomic)
        return mdURL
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
