import CoreGraphics
import Foundation

public struct DiffBaseline: @unchecked Sendable {
    public let id: UUID
    public let createdAt: Date
    public let displayUUID: String?
    public let scaleFactor: CGFloat
    public let regionInDisplayPoints: CGRect?
    public let sourceName: String?
    public let image: CGImage

    public init(
        id: UUID = UUID(),
        createdAt: Date = .now,
        displayUUID: String? = nil,
        scaleFactor: CGFloat = 2.0,
        regionInDisplayPoints: CGRect? = nil,
        sourceName: String? = nil,
        image: CGImage
    ) {
        self.id = id
        self.createdAt = createdAt
        self.displayUUID = displayUUID
        self.scaleFactor = scaleFactor
        self.regionInDisplayPoints = regionInDisplayPoints
        self.sourceName = sourceName
        self.image = image
    }
}

public enum DiffAlignmentMode: String, CaseIterable, Identifiable, Sendable {
    case cropOverlap
    case scaleToBaseline

    public var id: String { rawValue }
}

public struct DiffResult: @unchecked Sendable {
    public let highlightedImage: CGImage
    public let alignedBaselineImage: CGImage
    public let alignedCurrentImage: CGImage
    public let changedPixels: Int
    public let totalPixels: Int
    public let changedBounds: CGRect?
    public let sizeMismatch: Bool
    public let alignment: DiffAlignmentMode

    public var diffRatio: Double {
        guard totalPixels > 0 else { return 0 }
        return Double(changedPixels) / Double(totalPixels)
    }

    public var diffPercentString: String {
        String(format: "%.2f%%", diffRatio * 100)
    }
}

public enum ImageDiff {
    /// Compares two images in unified sRGB RGBA space and returns a highlighted diff map.
    /// `tolerance` filters per-channel anti-aliasing / subpixel noise (0 = exact match).
    /// `alignment` controls how mismatched dimensions are aligned (`.cropOverlap` vs `.scaleToBaseline`).
    public static func compare(
        baseline: CGImage,
        current: CGImage,
        tolerance: UInt8 = 3,
        alignment: DiffAlignmentMode = .cropOverlap
    ) throws -> DiffResult {
        let sizeMismatch = baseline.width != current.width || baseline.height != current.height
        let width: Int
        let height: Int
        switch alignment {
        case .cropOverlap:
            width = min(baseline.width, current.width)
            height = min(baseline.height, current.height)
        case .scaleToBaseline:
            width = baseline.width
            height = baseline.height
        }
        guard width > 0, height > 0 else { throw CaptureError.unableToRender }

        let (basePixels, alignedBase) = try rasterizeRGBA(
            of: baseline, width: width, height: height, scaleToFit: false
        )
        let (currPixels, alignedCurr) = try rasterizeRGBA(
            of: current, width: width, height: height, scaleToFit: alignment == .scaleToBaseline && sizeMismatch
        )
        var outPixels = [UInt8](repeating: 0, count: width * height * 4)

        let tol = Int(tolerance)
        var changed = 0
        var minX = width, minY = height, maxX = -1, maxY = -1

        basePixels.withUnsafeBufferPointer { baseBuf in
            currPixels.withUnsafeBufferPointer { currBuf in
                outPixels.withUnsafeMutableBufferPointer { outBuf in
                    guard let bp = baseBuf.baseAddress,
                          let cp = currBuf.baseAddress,
                          let op = outBuf.baseAddress else { return }
                    for y in 0..<height {
                        let rowOffset = y * width * 4
                        for x in 0..<width {
                            let i = rowOffset + x * 4
                            let br = Int(bp[i]); let cr = Int(cp[i])
                            let bg = Int(bp[i &+ 1]); let cg = Int(cp[i &+ 1])
                            let bb = Int(bp[i &+ 2]); let cb = Int(cp[i &+ 2])
                            let ba = Int(bp[i &+ 3]); let ca = Int(cp[i &+ 3])
                            let dr = br >= cr ? br - cr : cr - br
                            let dg = bg >= cg ? bg - cg : cg - bg
                            let db = bb >= cb ? bb - cb : cb - bb
                            let da = ba >= ca ? ba - ca : ca - ba

                            if max(max(dr, dg), max(db, da)) > tol {
                                changed &+= 1
                                if x < minX { minX = x }
                                if x > maxX { maxX = x }
                                if y < minY { minY = y }
                                if y > maxY { maxY = y }
                                // Vibrant magenta-red highlight blended over current pixel.
                                op[i] = UInt8(min(255, (cr &+ 510) / 3))
                                op[i &+ 1] = UInt8(cg / 3)
                                op[i &+ 2] = UInt8(min(255, (cb &+ 150) >> 1))
                                op[i &+ 3] = 255
                            } else {
                                // Dimmed neutral background so changed regions pop immediately.
                                let luma = (cr &* 54 &+ cg &* 183 &+ cb &* 19) >> 8
                                let muted = UInt8((luma &* 55) / 100)
                                op[i] = muted
                                op[i &+ 1] = muted
                                op[i &+ 2] = muted
                                op[i &+ 3] = 255
                            }
                        }
                    }
                }
            }
        }

        let cs = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        guard let provider = CGDataProvider(data: Data(outPixels) as CFData),
              let outImage = CGImage(
                width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                bytesPerRow: width * 4, space: cs,
                bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent
              ) else {
            throw CaptureError.unableToRender
        }

        let changedBounds = changed > 0
            ? CGRect(x: minX, y: minY, width: maxX - minX + 1, height: maxY - minY + 1)
            : nil

        return DiffResult(
            highlightedImage: outImage,
            alignedBaselineImage: alignedBase,
            alignedCurrentImage: alignedCurr,
            changedPixels: changed,
            totalPixels: width * height,
            changedBounds: changedBounds,
            sizeMismatch: sizeMismatch,
            alignment: alignment
        )
    }

    private static func rasterizeRGBA(
        of image: CGImage,
        width: Int,
        height: Int,
        scaleToFit: Bool
    ) throws -> ([UInt8], CGImage) {
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        let cs = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: &bytes, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
            space: cs, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue).rawValue
        ) else {
            throw CaptureError.unableToRender
        }
        ctx.interpolationQuality = scaleToFit ? .medium : .none
        if scaleToFit || (image.width == width && image.height == height) {
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        } else {
            let crop = image.cropping(to: CGRect(x: 0, y: 0, width: width, height: height)) ?? image
            ctx.draw(crop, in: CGRect(x: 0, y: 0, width: width, height: height))
        }
        guard let snapshot = ctx.makeImage() else {
            throw CaptureError.unableToRender
        }
        return (bytes, snapshot)
    }
}
