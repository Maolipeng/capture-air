import CoreGraphics
import Foundation

/// Presets for slicing tall scrolling screenshots into clean, shareable pages without bisecting text lines.
public enum LongImageSlicePreset: String, CaseIterable, Identifiable, Sendable {
    /// ~2.2× width height — stays well below WeChat / chat-app long-image compression thresholds.
    case wechatHD
    /// 3:4 portrait pages — ideal for Xiaohongshu, mobile cards, and social sharing.
    case vertical3x4
    /// 16:9 landscape pages — ideal for Keynote / PowerPoint slides.
    case slides16x9
    /// A4 portrait aspect ratio — ideal for multi-page PDF export.
    case documentA4

    public var id: String { rawValue }

    /// Target page height as a multiple of image width.
    public var heightToWidthRatio: Double {
        switch self {
        case .wechatHD: 2.2
        case .vertical3x4: 4.0 / 3.0
        case .slides16x9: 9.0 / 16.0
        case .documentA4: 1.4142
        }
    }

    public func targetPageHeight(forWidth width: Int) -> Int {
        max(120, Int((Double(width) * heightToWidthRatio).rounded()))
    }
}

/// Splits tall scrolling screenshots into multiple pages by locating low-texture horizontal
/// whitespace gaps near each target page boundary so text lines and icons are never cut in half.
public enum LongImageSlicer {
    /// Returns true if an image is tall enough to benefit from smart multi-page slicing.
    public static func isLongImage(width: Int, height: Int) -> Bool {
        width > 0 && height > Int(Double(width) * 1.65)
    }

    /// Computes non-overlapping top-left pixel rects covering `0..<image.height`, snapping each
    /// internal cut to the cleanest low-texture horizontal gap within ±18% of `targetPageHeight`.
    public static func computeSliceRects(for image: CGImage, targetPageHeight: Int) -> [CGRect] {
        let w = image.width
        let h = image.height
        guard w > 0, h > 0 else { return [] }
        let pageH = max(64, targetPageHeight)
        if h <= pageH + pageH / 6 {
            return [CGRect(x: 0, y: 0, width: w, height: h)]
        }

        let energy = rowEnergyProfile(for: image)
        let profileH = energy.count
        let scaleY = Double(h) / Double(max(1, profileH))

        var rects: [CGRect] = []
        var cursorY = 0

        while h - cursorY > pageH + pageH / 6 {
            let idealY = cursorY + pageH
            let remaining = h - cursorY
            let searchRadius = min(max(16, pageH * 18 / 100), remaining / 3)
            let minY = max(cursorY + max(32, pageH / 3), idealY - searchRadius)
            let maxY = min(h - max(32, pageH / 5), idealY + searchRadius)

            var bestY = idealY
            if minY < maxY && profileH > 0 {
                var bestScore = Double.greatestFiniteMagnitude
                for y in minY...maxY {
                    let py = min(profileH - 1, max(0, Int((Double(y) / scaleY).rounded())))
                    // Evaluate a 3-row neighborhood so we prefer genuine inter-line gaps over 1px holes.
                    let e0 = energy[max(0, py - 1)]
                    let e1 = energy[py]
                    let e2 = energy[min(profileH - 1, py + 1)]
                    let localEnergy = e1 * 0.5 + (e0 + e2) * 0.25
                    let distPenalty = Double(abs(y - idealY)) * 0.18
                    let score = localEnergy * 6.0 + distPenalty
                    if score < bestScore {
                        bestScore = score
                        bestY = y
                    }
                }
            }

            let sliceH = bestY - cursorY
            if sliceH > 0 {
                rects.append(CGRect(x: 0, y: cursorY, width: w, height: sliceH))
            }
            cursorY = bestY
        }

        if cursorY < h {
            rects.append(CGRect(x: 0, y: cursorY, width: w, height: h - cursorY))
        }
        return rects
    }

    /// Slices `image` into cropped page images using `preset`.
    public static func sliceImages(from image: CGImage, preset: LongImageSlicePreset) -> [CGImage] {
        let targetH = preset.targetPageHeight(forWidth: image.width)
        let rects = computeSliceRects(for: image, targetPageHeight: targetH)
        return rects.compactMap { image.cropping(to: $0) }
    }

    /// Encodes an array of page images into a crisp multi-page PDF document.
    public static func encodeMultiPagePDF(pages: [CGImage], scale: CGFloat = 2.0) -> Data? {
        guard !pages.isEmpty else { return nil }
        let safeScale = max(1.0, scale)
        let data = NSMutableData()
        guard let consumer = CGDataConsumer(data: data as CFMutableData) else { return nil }
        var firstBox = CGRect(
            x: 0, y: 0,
            width: CGFloat(pages[0].width) / safeScale,
            height: CGFloat(pages[0].height) / safeScale
        )
        guard let pdf = CGContext(consumer: consumer, mediaBox: &firstBox, nil) else { return nil }

        for page in pages {
            var box = CGRect(
                x: 0, y: 0,
                width: CGFloat(page.width) / safeScale,
                height: CGFloat(page.height) / safeScale
            )
            pdf.beginPage(mediaBox: &box)
            pdf.interpolationQuality = .high
            pdf.draw(page, in: box)
            pdf.endPage()
        }
        pdf.closePDF()
        return data as Data
    }

    /// Computes a fast 1D per-row visual energy profile (0 = flat blank row, higher = text/borders/imagery).
    private static func rowEnergyProfile(for image: CGImage) -> [Double] {
        let sampleW = min(image.width, 256)
        let sampleH = min(image.height, 4096)
        guard sampleW >= 4, sampleH >= 4 else { return [] }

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
        ) else { return [] }
        ctx.interpolationQuality = .low
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: sampleW, height: sampleH))

        var energy = [Double](repeating: 0, count: sampleH)
        // Ignore outermost 3% left/right borders so subtle window edges don't pollute whitespace detection.
        let xStart = max(1, sampleW * 3 / 100)
        let xEnd = min(sampleW - 1, sampleW - xStart)
        let span = max(1, xEnd - xStart)

        for y in 0..<sampleH {
            let rowBase = y * bytesPerRow
            let prevBase = max(0, y - 1) * bytesPerRow
            var hGradSum = 0
            var vGradSum = 0
            for x in xStart..<xEnd {
                let idx = rowBase + x * 4
                let left = rowBase + (x - 1) * 4
                let up = prevBase + x * 4
                hGradSum += abs(Int(rgba[idx]) - Int(rgba[left]))
                    + abs(Int(rgba[idx + 1]) - Int(rgba[left + 1]))
                    + abs(Int(rgba[idx + 2]) - Int(rgba[left + 2]))
                vGradSum += abs(Int(rgba[idx]) - Int(rgba[up]))
                    + abs(Int(rgba[idx + 1]) - Int(rgba[up + 1]))
                    + abs(Int(rgba[idx + 2]) - Int(rgba[up + 2]))
            }
            // Weight horizontal edge energy higher (text strokes have strong horizontal transitions).
            energy[y] = (Double(hGradSum) * 1.4 + Double(vGradSum) * 0.6) / Double(span)
        }
        return energy
    }
}
