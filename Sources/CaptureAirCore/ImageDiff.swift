import CoreGraphics
import Foundation

public struct DiffBaseline: @unchecked Sendable {
    public let id: UUID
    public let createdAt: Date
    public let displayUUID: String?
    public let scaleFactor: CGFloat
    public let regionInDisplayPoints: CGRect?
    public let image: CGImage

    public init(
        id: UUID = UUID(),
        createdAt: Date = .now,
        displayUUID: String? = nil,
        scaleFactor: CGFloat = 2.0,
        regionInDisplayPoints: CGRect? = nil,
        image: CGImage
    ) {
        self.id = id
        self.createdAt = createdAt
        self.displayUUID = displayUUID
        self.scaleFactor = scaleFactor
        self.regionInDisplayPoints = regionInDisplayPoints
        self.image = image
    }
}

public struct DiffResult: @unchecked Sendable {
    public let highlightedImage: CGImage
    public let changedPixels: Int
    public let totalPixels: Int
    public let changedBounds: CGRect?
    public let sizeMismatch: Bool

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
    public static func compare(
        baseline: CGImage,
        current: CGImage,
        tolerance: UInt8 = 3
    ) throws -> DiffResult {
        let width = min(baseline.width, current.width)
        let height = min(baseline.height, current.height)
        guard width > 0, height > 0 else { throw CaptureError.unableToRender }
        let sizeMismatch = baseline.width != current.width || baseline.height != current.height

        let basePixels = try rgbaBytes(of: baseline, width: width, height: height)
        let currPixels = try rgbaBytes(of: current, width: width, height: height)
        var outPixels = [UInt8](repeating: 0, count: width * height * 4)

        let tol = Int(tolerance)
        var changed = 0
        var minX = width, minY = height, maxX = -1, maxY = -1

        for y in 0..<height {
            let rowOffset = y * width * 4
            for x in 0..<width {
                let i = rowOffset + x * 4
                let dr = abs(Int(basePixels[i]) - Int(currPixels[i]))
                let dg = abs(Int(basePixels[i + 1]) - Int(currPixels[i + 1]))
                let db = abs(Int(basePixels[i + 2]) - Int(currPixels[i + 2]))
                let da = abs(Int(basePixels[i + 3]) - Int(currPixels[i + 3]))

                if max(dr, dg, db, da) > tol {
                    changed += 1
                    if x < minX { minX = x }
                    if x > maxX { maxX = x }
                    if y < minY { minY = y }
                    if y > maxY { maxY = y }
                    // Vibrant magenta-red highlight blended over current pixel.
                    outPixels[i] = UInt8(min(255, (Int(currPixels[i]) + 255 * 2) / 3))
                    outPixels[i + 1] = UInt8(Int(currPixels[i + 1]) / 3)
                    outPixels[i + 2] = UInt8(min(255, (Int(currPixels[i + 2]) + 150) / 2))
                    outPixels[i + 3] = 255
                } else {
                    // Dimmed neutral background so changed regions pop immediately.
                    let luma = (Int(currPixels[i]) * 54 + Int(currPixels[i + 1]) * 183 + Int(currPixels[i + 2]) * 19) >> 8
                    let muted = UInt8(max(0, luma * 55 / 100))
                    outPixels[i] = muted
                    outPixels[i + 1] = muted
                    outPixels[i + 2] = muted
                    outPixels[i + 3] = 255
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
            changedPixels: changed,
            totalPixels: width * height,
            changedBounds: changedBounds,
            sizeMismatch: sizeMismatch
        )
    }

    private static func rgbaBytes(of image: CGImage, width: Int, height: Int) throws -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        let cs = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: &bytes, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
            space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            throw CaptureError.unableToRender
        }
        let crop = (image.width == width && image.height == height)
            ? image
            : (image.cropping(to: CGRect(x: 0, y: 0, width: width, height: height)) ?? image)
        ctx.draw(crop, in: CGRect(x: 0, y: 0, width: width, height: height))
        return bytes
    }
}
