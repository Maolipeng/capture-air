import AVFoundation
import CoreGraphics
import Foundation

extension MediaExporter {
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
