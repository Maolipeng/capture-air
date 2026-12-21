import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

extension MediaExporter {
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
        frames: [GIFFrameArchive.Frame], maxLongEdge: Int, loopCount: Int,
        maxFileSizeBytes: Int? = nil,
        to url: URL,
        progress: @Sendable (MediaExportProgress) -> Void = { _ in }
    ) throws {
        guard !frames.isEmpty else { throw MediaExportError.emptyInput }
        let fm = FileManager.default
        try Task.checkCancellation()
        try MediaExportFile.checkVolume(for: url)
        // ImageIO creates its own temporary sibling while a URL destination is open.
        let stageDirectory = url.deletingLastPathComponent()
            .appending(path: ".capture-air-\(UUID())", directoryHint: .isDirectory)
        try fm.createDirectory(at: stageDirectory, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: stageDirectory) }

        let attempts: [(scale: Double, stride: Int)] = maxFileSizeBytes == nil
            ? [(1.0, 1)]
            : [(1.0, 1), (0.78, 1), (0.62, 2), (0.48, 2), (0.40, 3)]

        var lastStaged: URL?
        for (attemptIdx, attempt) in attempts.enumerated() {
            try Task.checkCancellation()
            let subsampled: [GIFFrameArchive.Frame]
            if attempt.stride <= 1 || frames.count <= 4 {
                subsampled = frames
            } else {
                var picked: [GIFFrameArchive.Frame] = []
                picked.reserveCapacity((frames.count + attempt.stride - 1) / attempt.stride + 1)
                for idx in stride(from: 0, to: frames.count, by: attempt.stride) {
                    picked.append(frames[idx])
                }
                if let last = frames.last, picked.last?.timestamp != last.timestamp {
                    picked.append(last)
                }
                subsampled = picked
            }
            let effectiveEdge = max(320, Int((Double(maxLongEdge) * attempt.scale).rounded()))
            let staged = stageDirectory.appending(path: "output-\(attemptIdx).gif")
            guard let destination = CGImageDestinationCreateWithURL(
                staged as CFURL, UTType.gif.identifier as CFString, subsampled.count, nil
            ) else {
                throw MediaExportError.exportFailed(L10n.t("无法创建 GIF 编码器", "Unable to create GIF encoder"))
            }
            try writeGIFFrames(
                to: destination, count: subsampled.count, timestamp: { subsampled[$0].timestamp },
                image: { subsampled[$0].loadImage() }, maxLongEdge: effectiveEdge,
                loopCount: loopCount, defaultFrameDelay: 0.1, progress: progress
            )
            lastStaged = staged
            guard let limit = maxFileSizeBytes else { break }
            let size = (try? staged.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            if size > 0 && size <= limit {
                break
            }
        }

        guard let finalStaged = lastStaged else {
            throw MediaExportError.exportFailed(L10n.t("GIF 封装失败", "Failed to finalize GIF"))
        }
        try MediaExportFile.publish(finalStaged, to: url)
    }

    private static func writeGIFFrames(
        to dest: CGImageDestination, count: Int, timestamp: (Int) -> Double,
        image: (Int) -> CGImage?, maxLongEdge: Int, loopCount: Int, defaultFrameDelay: Double,
        progress: @Sendable (MediaExportProgress) -> Void = { _ in }
    ) throws {
        let fileProps: [CFString: Any] = [
            kCGImagePropertyGIFDictionary: [
                kCGImagePropertyGIFLoopCount: loopCount
            ]
        ]
        CGImageDestinationSetProperties(dest, fileProps as CFDictionary)

        for index in 0..<count {
            try Task.checkCancellation()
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
            progress(.processing(fraction: Double(index + 1) / Double(count)))
        }

        try Task.checkCancellation()
        progress(.finalizing)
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
}
