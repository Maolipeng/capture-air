import CoreGraphics
import Foundation

/// Samples the immediate perimeter around a target rectangle in a `CGImage` and renders
/// a seamless solid or bilinear-interpolated background fill (used by both the editor's
/// one-click background-erase tool and scrolling capture's optional stationary-overlay cleanup).
public enum BackgroundFillRenderer {
    public struct SampledRGBA: Equatable, Sendable {
        public let r: Double
        public let g: Double
        public let b: Double
        public let a: Double

        public init(r: Double, g: Double, b: Double, a: Double = 255) {
            self.r = r
            self.g = g
            self.b = b
            self.a = a
        }

        public var cgColor: CGColor {
            CGColor(srgbRed: r / 255.0, green: g / 255.0, blue: b / 255.0, alpha: a / 255.0)
        }
    }

    public struct BorderProfile: Equatable, Sendable {
        public let top: SampledRGBA?
        public let bottom: SampledRGBA?
        public let left: SampledRGBA?
        public let right: SampledRGBA?
        public let fallback: SampledRGBA

        public var isUniform: Bool {
            let edges = [top, bottom, left, right].compactMap { $0 }
            guard edges.count >= 2 else { return true }
            var minR = 255.0, maxR = 0.0
            var minG = 255.0, maxG = 0.0
            var minB = 255.0, maxB = 0.0
            for e in edges {
                minR = min(minR, e.r); maxR = max(maxR, e.r)
                minG = min(minG, e.g); maxG = max(maxG, e.g)
                minB = min(minB, e.b); maxB = max(maxB, e.b)
            }
            return (maxR - minR) <= 6.5 && (maxG - minG) <= 6.5 && (maxB - minB) <= 6.5
        }
    }

    /// Draws a seamless background fill for `rect` (in top-left image pixel coordinates)
    /// into a flipped (`top-left origin`) `CGContext`.
    public static func draw(
        rect: CGRect,
        in context: CGContext,
        sourceImage: CGImage,
        isFlippedContext: Bool = true
    ) {
        let imageBounds = CGRect(x: 0, y: 0, width: sourceImage.width, height: sourceImage.height)
        let clipped = rect.integral.intersection(imageBounds)
        guard !clipped.isNull, clipped.width >= 1, clipped.height >= 1 else { return }

        guard let profile = sampleBorderProfile(around: clipped, in: sourceImage) else { return }

        let targetRect: CGRect
        if isFlippedContext {
            targetRect = clipped
        } else {
            targetRect = CGRect(
                x: clipped.minX,
                y: CGFloat(sourceImage.height) - clipped.maxY,
                width: clipped.width,
                height: clipped.height
            )
        }

        context.saveGState()
        defer { context.restoreGState() }

        if profile.isUniform {
            context.setFillColor(profile.fallback.cgColor)
            context.fill(targetRect)
            return
        }

        if let patch = makeInterpolatedPatch(size: clipped.size, profile: profile, colorSpace: sourceImage.colorSpace) {
            if isFlippedContext {
                context.translateBy(x: targetRect.minX, y: targetRect.maxY)
                context.scaleBy(x: 1, y: -1)
                context.draw(patch, in: CGRect(origin: .zero, size: targetRect.size))
            } else {
                context.draw(patch, in: targetRect)
            }
        } else {
            context.setFillColor(profile.fallback.cgColor)
            context.fill(targetRect)
        }
    }

    /// Samples robust median RGBA colors along the 4 outer borders of `rect` (top-left coordinates).
    public static func sampleBorderProfile(around rect: CGRect, in sourceImage: CGImage) -> BorderProfile? {
        let imgW = sourceImage.width
        let imgH = sourceImage.height
        guard imgW > 0, imgH > 0 else { return nil }

        let ring = 4
        let sampleX0 = max(0, Int(rect.minX) - ring)
        let sampleY0 = max(0, Int(rect.minY) - ring)
        let sampleX1 = min(imgW, Int(rect.maxX) + ring)
        let sampleY1 = min(imgH, Int(rect.maxY) + ring)
        let sampleW = sampleX1 - sampleX0
        let sampleH = sampleY1 - sampleY0
        guard sampleW > 0, sampleH > 0 else { return nil }

        let cropRect = CGRect(x: sampleX0, y: sampleY0, width: sampleW, height: sampleH)
        guard let cropped = sourceImage.cropping(to: cropRect) else { return nil }

        let bytesPerRow = sampleW * 4
        var rgba = [UInt8](repeating: 0, count: bytesPerRow * sampleH)
        let cs = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: &rgba,
            width: sampleW,
            height: sampleH,
            bitsPerComponent: 8,
            bytesPerRow: bytesPerRow,
            space: cs,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        ) else { return nil }
        ctx.draw(cropped, in: CGRect(x: 0, y: 0, width: sampleW, height: sampleH))

        let innerX0 = Int(rect.minX) - sampleX0
        let innerY0 = Int(rect.minY) - sampleY0
        let innerX1 = Int(rect.maxX) - sampleX0
        let innerY1 = Int(rect.maxY) - sampleY0

        func collect(xRange: Range<Int>, yRange: Range<Int>) -> SampledRGBA? {
            guard !xRange.isEmpty, !yRange.isEmpty else { return nil }
            let countX = xRange.count
            let countY = yRange.count
            let stepX = max(1, countX / 48)
            let stepY = max(1, countY / 48)
            var rs: [UInt8] = []
            var gs: [UInt8] = []
            var bs: [UInt8] = []
            var asArr: [UInt8] = []
            rs.reserveCapacity(128)
            gs.reserveCapacity(128)
            bs.reserveCapacity(128)
            asArr.reserveCapacity(128)

            for y in stride(from: yRange.lowerBound, to: yRange.upperBound, by: stepY) {
                let rowBase = y * bytesPerRow
                for x in stride(from: xRange.lowerBound, to: xRange.upperBound, by: stepX) {
                    let idx = rowBase + x * 4
                    rs.append(rgba[idx])
                    gs.append(rgba[idx + 1])
                    bs.append(rgba[idx + 2])
                    asArr.append(rgba[idx + 3])
                }
            }
            guard !rs.isEmpty else { return nil }
            return SampledRGBA(
                r: trimmedMedian(rs),
                g: trimmedMedian(gs),
                b: trimmedMedian(bs),
                a: trimmedMedian(asArr)
            )
        }

        let top = collect(xRange: innerX0..<innerX1, yRange: 0..<innerY0)
        let bottom = collect(xRange: innerX0..<innerX1, yRange: innerY1..<sampleH)
        let left = collect(xRange: 0..<innerX0, yRange: innerY0..<innerY1)
        let right = collect(xRange: innerX1..<sampleW, yRange: innerY0..<innerY1)

        let available = [top, bottom, left, right].compactMap { $0 }
        let fallback: SampledRGBA
        if !available.isEmpty {
            let count = Double(available.count)
            fallback = SampledRGBA(
                r: available.reduce(0) { $0 + $1.r } / count,
                g: available.reduce(0) { $0 + $1.g } / count,
                b: available.reduce(0) { $0 + $1.b } / count,
                a: available.reduce(0) { $0 + $1.a } / count
            )
        } else {
            // Rect covers the entire image: fall back to center pixel.
            let mid = (sampleH / 2) * bytesPerRow + (sampleW / 2) * 4
            fallback = SampledRGBA(r: Double(rgba[mid]), g: Double(rgba[mid + 1]), b: Double(rgba[mid + 2]), a: Double(rgba[mid + 3]))
        }

        return BorderProfile(top: top, bottom: bottom, left: left, right: right, fallback: fallback)
    }

    private static func trimmedMedian(_ values: [UInt8]) -> Double {
        let sorted = values.sorted()
        let n = sorted.count
        guard n > 0 else { return 0 }
        if n <= 4 {
            return Double(sorted[n / 2])
        }
        // Interquartile mean (25%..75%) rejects outlier text strokes touching the border.
        let lo = n / 4
        let hi = max(lo + 1, n - n / 4)
        var sum = 0
        for i in lo..<hi { sum += Int(sorted[i]) }
        return Double(sum) / Double(hi - lo)
    }

    private static func makeInterpolatedPatch(
        size: CGSize,
        profile: BorderProfile,
        colorSpace: CGColorSpace?
    ) -> CGImage? {
        let width = max(1, Int(size.width.rounded()))
        let height = max(1, Int(size.height.rounded()))
        // Downsample large gradient patches slightly for speed; CoreGraphics bilinearly upscales cleanly.
        let w = min(width, 128)
        let h = min(height, 128)
        let bytesPerRow = w * 4
        var pixels = [UInt8](repeating: 0, count: bytesPerRow * h)

        let top = profile.top ?? profile.fallback
        let bottom = profile.bottom ?? profile.fallback
        let left = profile.left ?? profile.fallback
        let right = profile.right ?? profile.fallback

        let hasVertical = profile.top != nil || profile.bottom != nil
        let hasHorizontal = profile.left != nil || profile.right != nil

        for y in 0..<h {
            let v = h > 1 ? Double(y) / Double(h - 1) : 0.5
            let invV = 1.0 - v
            let vR = top.r * invV + bottom.r * v
            let vG = top.g * invV + bottom.g * v
            let vB = top.b * invV + bottom.b * v
            let vA = top.a * invV + bottom.a * v

            let rowBase = y * bytesPerRow
            for x in 0..<w {
                let u = w > 1 ? Double(x) / Double(w - 1) : 0.5
                let invU = 1.0 - u
                let hR = left.r * invU + right.r * u
                let hG = left.g * invU + right.g * u
                let hB = left.b * invU + right.b * u
                let hA = left.a * invU + right.a * u

                let r: Double
                let g: Double
                let b: Double
                let a: Double
                if hasVertical && hasHorizontal {
                    // Weight closer edges higher (smooth Coons-like distance blend).
                    let distV = min(v, invV) + 0.05
                    let distH = min(u, invU) + 0.05
                    let wV = 1.0 / distV
                    let wH = 1.0 / distH
                    let total = wV + wH
                    r = (vR * wV + hR * wH) / total
                    g = (vG * wV + hG * wH) / total
                    b = (vB * wV + hB * wH) / total
                    a = (vA * wV + hA * wH) / total
                } else if hasVertical {
                    r = vR; g = vG; b = vB; a = vA
                } else {
                    r = hR; g = hG; b = hB; a = hA
                }

                let idx = rowBase + x * 4
                pixels[idx] = UInt8(clamping: Int(r.rounded()))
                pixels[idx + 1] = UInt8(clamping: Int(g.rounded()))
                pixels[idx + 2] = UInt8(clamping: Int(b.rounded()))
                pixels[idx + 3] = UInt8(clamping: Int(a.rounded()))
            }
        }

        let cs = colorSpace ?? CGColorSpaceCreateDeviceRGB()
        guard let provider = CGDataProvider(data: Data(pixels) as CFData) else { return nil }
        return CGImage(
            width: w,
            height: h,
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: bytesPerRow,
            space: cs,
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue),
            provider: provider,
            decode: nil,
            shouldInterpolate: true,
            intent: .defaultIntent
        )
    }
}
