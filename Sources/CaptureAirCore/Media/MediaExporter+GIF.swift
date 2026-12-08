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
            image: { frames[$0].loadImage() }, maxLongEdge: maxLongEdge,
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
}
