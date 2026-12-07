import CoreGraphics
import Foundation

/// Pure CoreGraphics compositor that stitches a cross-display selection across
/// arbitrary multi-monitor layouts (including mixed Retina 2x + external 1x DPIs).
public enum MultiDisplayCompositor {
    public struct DisplaySlice: Sendable {
        /// Display frame in AppKit global desktop coordinates (origin at bottom-left of primary display).
        public let screenFrame: CGRect
        public let scaleFactor: CGFloat
        public let image: CGImage

        public init(screenFrame: CGRect, scaleFactor: CGFloat, image: CGImage) {
            self.screenFrame = screenFrame
            self.scaleFactor = max(1, scaleFactor)
            self.image = image
        }
    }

    public struct CompositeResult: Sendable {
        public let image: CGImage
        public let scaleFactor: CGFloat
        public let displayCount: Int
    }

    /// Composes the portion of each display intersecting `globalSelection` (AppKit bottom-left coordinates)
    /// into a single seamless high-resolution CGImage.
    public static func compose(
        displays: [DisplaySlice],
        globalSelection: CGRect
    ) throws -> CompositeResult {
        let selection = globalSelection.standardized
        guard selection.width >= 2, selection.height >= 2 else {
            throw CaptureError.unableToRender
        }

        let overlapping = displays.filter { slice in
            let inter = slice.screenFrame.intersection(selection)
            return !inter.isNull && inter.width >= 1 && inter.height >= 1
        }
        guard !overlapping.isEmpty else {
            throw CaptureError.displayUnavailable
        }

        let targetScale = overlapping.map(\.scaleFactor).max() ?? 2.0
        let outWidth = max(2, Int((selection.width * targetScale).rounded()))
        let outHeight = max(2, Int((selection.height * targetScale).rounded()))
        let cs = ImageDocument.compatibleColorSpace(for: overlapping[0].image)

        guard let ctx = CGContext(
            data: nil,
            width: outWidth,
            height: outHeight,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: cs,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            throw CaptureError.unableToRender
        }
        ctx.clear(CGRect(x: 0, y: 0, width: outWidth, height: outHeight))
        ctx.interpolationQuality = .high

        for slice in overlapping {
            let overlap = slice.screenFrame.intersection(selection)
            guard !overlap.isNull, overlap.width >= 0.5, overlap.height >= 0.5 else { continue }

            let pxPerPtX = CGFloat(slice.image.width) / max(1, slice.screenFrame.width)
            let pxPerPtY = CGFloat(slice.image.height) / max(1, slice.screenFrame.height)

            // CGImage.cropping(to:) uses top-left pixel origin; AppKit screenFrame uses bottom-left origin.
            let cropX = (overlap.minX - slice.screenFrame.minX) * pxPerPtX
            let cropY = (slice.screenFrame.maxY - overlap.maxY) * pxPerPtY
            let cropW = overlap.width * pxPerPtX
            let cropH = overlap.height * pxPerPtY
            let cropBounds = CGRect(x: 0, y: 0, width: slice.image.width, height: slice.image.height)
            let cropRect = CGRect(x: cropX, y: cropY, width: cropW, height: cropH).integral.intersection(cropBounds)
            guard cropRect.width >= 1, cropRect.height >= 1,
                  let patch = slice.image.cropping(to: cropRect) else { continue }

            // CGContext.draw uses bottom-left pixel origin — matches AppKit global coordinates directly!
            let dstX = (overlap.minX - selection.minX) * targetScale
            let dstY = (overlap.minY - selection.minY) * targetScale
            let dstW = overlap.width * targetScale
            let dstH = overlap.height * targetScale
            ctx.draw(patch, in: CGRect(x: dstX, y: dstY, width: dstW, height: dstH))
        }

        guard let result = ctx.makeImage() else {
            throw CaptureError.unableToRender
        }
        return CompositeResult(image: result, scaleFactor: targetScale, displayCount: overlapping.count)
    }
}
