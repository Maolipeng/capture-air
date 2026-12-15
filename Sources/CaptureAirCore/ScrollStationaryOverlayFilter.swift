import CoreGraphics
import Foundation

/// Detects localized stationary floating UI elements (e.g. scroll-to-bottom arrows,
/// floating help bubbles, fixed sidebar pills) across scrolling capture frames and
/// resolves unobstructed donor patches from neighboring frames.
public enum ScrollStationaryOverlayFilter {
    public struct DonorPatch: Equatable, Sendable {
        public let donorIndex: Int
        /// Top-left pixel rect in the donor frame containing the unobstructed content.
        public let donorSourceRect: CGRect
        /// Top-left pixel rect in the target frame to replace.
        public let targetViewportRect: CGRect
    }

    private struct Grid {
        let width: Int
        let height: Int
        let r: [UInt8]
        let g: [UInt8]
        let b: [UInt8]
        let contrast: [UInt8]
        let rowBgR: [UInt8]
        let rowBgG: [UInt8]
        let rowBgB: [UInt8]
    }

    /// Detects localized stationary overlay rectangles in `fullFrameSize` (top-left pixel coordinates).
    /// `frames` may be full-resolution frames or downscaled thumbnails matching `offsets`.
    public static func detectStationaryOverlays(
        frames: [CGImage],
        offsets: [Int],
        fullFrameSize: CGSize
    ) -> [CGRect] {
        guard frames.count >= 2, frames.count == offsets.count,
              fullFrameSize.width >= 48, fullFrameSize.height >= 64 else {
            return []
        }

        let gridW = min(96, max(24, Int((fullFrameSize.width / 12).rounded())))
        let gridH = min(160, max(32, Int((fullFrameSize.height / 12).rounded())))
        let grids = frames.compactMap { buildGrid(for: $0, gridW: gridW, gridH: gridH) }
        guard grids.count == frames.count else { return [] }

        var votes = [Int](repeating: 0, count: gridW * gridH)
        var validPairs = 0

        for i in 0..<(grids.count - 1) {
            let shift = abs(offsets[i + 1] - offsets[i])
            guard shift >= 24 else { continue }
            validPairs += 1

            let a = grids[i]
            let b = grids[i + 1]

            for gy in 0..<gridH {
                let rowBase = gy * gridW
                var changedCells = 0
                for gx in 0..<gridW {
                    let idx = rowBase + gx
                    let diff = abs(Int(a.r[idx]) - Int(b.r[idx]))
                        + abs(Int(a.g[idx]) - Int(b.g[idx]))
                        + abs(Int(a.b[idx]) - Int(b.b[idx]))
                    if diff > 24 {
                        changedCells += 1
                    }
                }
                // Skip rows that did not scroll (blank rows or full-width sticky header/footer).
                if changedCells * 10 < gridW {
                    continue
                }

                for gx in 0..<gridW {
                    let idx = rowBase + gx
                    let diff = abs(Int(a.r[idx]) - Int(b.r[idx]))
                        + abs(Int(a.g[idx]) - Int(b.g[idx]))
                        + abs(Int(a.b[idx]) - Int(b.b[idx]))
                    guard diff <= 18 else { continue }

                    // Ignore flat background margins: require either internal texture or color contrast vs row background.
                    let bgDiff = abs(Int(a.r[idx]) - Int(a.rowBgR[gy]))
                        + abs(Int(a.g[idx]) - Int(a.rowBgG[gy]))
                        + abs(Int(a.b[idx]) - Int(a.rowBgB[gy]))
                    let textured = Int(a.contrast[idx]) >= 14 || Int(b.contrast[idx]) >= 14 || bgDiff >= 36
                    if textured {
                        votes[idx] += 1
                    }
                }
            }
        }

        guard validPairs > 0 else { return [] }
        let threshold = max(1, Int(ceil(Double(validPairs) * 0.6)))
        var mask = [Bool](repeating: false, count: gridW * gridH)
        for i in 0..<mask.count where votes[i] >= threshold {
            mask[i] = true
        }

        // Connected components (4-connected) on the stationary mask.
        var visited = [Bool](repeating: false, count: gridW * gridH)
        var results: [CGRect] = []
        let cellW = fullFrameSize.width / CGFloat(gridW)
        let cellH = fullFrameSize.height / CGFloat(gridH)
        let fullBounds = CGRect(origin: .zero, size: fullFrameSize)

        for sy in 0..<gridH {
            for sx in 0..<gridW {
                let startIdx = sy * gridW + sx
                guard mask[startIdx], !visited[startIdx] else { continue }

                var stack: [(Int, Int)] = [(sx, sy)]
                visited[startIdx] = true
                var minX = sx, maxX = sx, minY = sy, maxY = sy
                var count = 0

                while let (cx, cy) = stack.popLast() {
                    count += 1
                    minX = min(minX, cx); maxX = max(maxX, cx)
                    minY = min(minY, cy); maxY = max(maxY, cy)

                    let neighbors = [(cx - 1, cy), (cx + 1, cy), (cx, cy - 1), (cx, cy + 1)]
                    for (nx, ny) in neighbors where nx >= 0 && nx < gridW && ny >= 0 && ny < gridH {
                        let nIdx = ny * gridW + nx
                        if mask[nIdx] && !visited[nIdx] {
                            visited[nIdx] = true
                            stack.append((nx, ny))
                        }
                    }
                }

                // Filter out single-cell noise or massive static panes.
                guard count >= 2 else { continue }
                let widthFraction = Double(maxX - minX + 1) / Double(gridW)
                let areaFraction = Double((maxX - minX + 1) * (maxY - minY + 1)) / Double(gridW * gridH)
                guard widthFraction <= 0.65, areaFraction <= 0.25 else { continue }

                let padX = max(4.0, cellW * 0.45)
                let padY = max(4.0, cellH * 0.45)
                let rect = CGRect(
                    x: CGFloat(minX) * cellW - padX,
                    y: CGFloat(minY) * cellH - padY,
                    width: CGFloat(maxX - minX + 1) * cellW + padX * 2,
                    height: CGFloat(maxY - minY + 1) * cellH + padY * 2
                ).integral.intersection(fullBounds)

                if rect.width >= 12, rect.height >= 12 {
                    results.append(rect)
                }
            }
        }

        return mergeOverlapping(results)
    }

    /// Finds a neighboring frame where the content hidden behind `overlayRect` inside `sliceRange`
    /// has scrolled clear of `overlayRect` and can be copied verbatim.
    public static func findDonorPatch(
        overlayRect: CGRect,
        sliceRange: Range<Int>,
        targetIndex: Int,
        offsets: [Int],
        frameHeight: Int
    ) -> DonorPatch? {
        guard targetIndex >= 0, targetIndex < offsets.count, frameHeight > 0 else { return nil }
        let sliceRect = CGRect(x: overlayRect.minX, y: CGFloat(sliceRange.lowerBound), width: overlayRect.width, height: CGFloat(sliceRange.count))
        let patch = overlayRect.intersection(sliceRect).integral
        guard !patch.isNull, patch.width >= 1, patch.height >= 1 else { return nil }

        let targetOffset = offsets[targetIndex]
        let worldY0 = targetOffset + Int(patch.minY)
        let worldY1 = targetOffset + Int(patch.maxY)
        let clearanceRect = overlayRect.insetBy(dx: 0, dy: -2)

        // Search outward from targetIndex, preferring the next frame first (content scrolled up past bottom overlays).
        let maxRadius = max(targetIndex, offsets.count - 1 - targetIndex)
        for radius in 1...max(1, maxRadius) {
            let candidates = [targetIndex + radius, targetIndex - radius]
            for donorIndex in candidates where donorIndex >= 0 && donorIndex < offsets.count {
                let donorY0 = worldY0 - offsets[donorIndex]
                let donorY1 = worldY1 - offsets[donorIndex]
                guard donorY0 >= 0, donorY1 <= frameHeight else { continue }
                let donorRect = CGRect(x: patch.minX, y: CGFloat(donorY0), width: patch.width, height: patch.height)
                if !donorRect.intersects(clearanceRect) {
                    return DonorPatch(
                        donorIndex: donorIndex,
                        donorSourceRect: donorRect,
                        targetViewportRect: patch
                    )
                }
            }
        }
        return nil
    }

    private static func buildGrid(for image: CGImage, gridW: Int, gridH: Int) -> Grid? {
        let sampleW = min(image.width, gridW * 2)
        let sampleH = min(image.height, gridH * 2)
        guard sampleW >= gridW, sampleH >= gridH else { return nil }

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
        ctx.interpolationQuality = .low
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: sampleW, height: sampleH))

        let cellCount = gridW * gridH
        var rOut = [UInt8](repeating: 0, count: cellCount)
        var gOut = [UInt8](repeating: 0, count: cellCount)
        var bOut = [UInt8](repeating: 0, count: cellCount)
        var contrastOut = [UInt8](repeating: 0, count: cellCount)
        var rowBgR = [UInt8](repeating: 0, count: gridH)
        var rowBgG = [UInt8](repeating: 0, count: gridH)
        var rowBgB = [UInt8](repeating: 0, count: gridH)

        var rowRs = [UInt8](repeating: 0, count: gridW)
        var rowGs = [UInt8](repeating: 0, count: gridW)
        var rowBs = [UInt8](repeating: 0, count: gridW)

        for gy in 0..<gridH {
            let y0 = gy * sampleH / gridH
            let y1 = max(y0 + 1, (gy + 1) * sampleH / gridH)
            for gx in 0..<gridW {
                let x0 = gx * sampleW / gridW
                let x1 = max(x0 + 1, (gx + 1) * sampleW / gridW)
                var sumR = 0, sumG = 0, sumB = 0, n = 0
                var minL = 255, maxL = 0
                for y in y0..<y1 {
                    let rowBase = y * bytesPerRow
                    for x in x0..<x1 {
                        let idx = rowBase + x * 4
                        let rv = Int(rgba[idx])
                        let gv = Int(rgba[idx + 1])
                        let bv = Int(rgba[idx + 2])
                        sumR += rv; sumG += gv; sumB += bv; n += 1
                        let luma = (rv * 54 + gv * 183 + bv * 19) >> 8
                        if luma < minL { minL = luma }
                        if luma > maxL { maxL = luma }
                    }
                }
                let cellIdx = gy * gridW + gx
                let mr = UInt8(sumR / max(1, n))
                let mg = UInt8(sumG / max(1, n))
                let mb = UInt8(sumB / max(1, n))
                rOut[cellIdx] = mr
                gOut[cellIdx] = mg
                bOut[cellIdx] = mb
                contrastOut[cellIdx] = UInt8(clamping: maxL - minL)
                rowRs[gx] = mr
                rowGs[gx] = mg
                rowBs[gx] = mb
            }
            rowRs.sort(); rowGs.sort(); rowBs.sort()
            rowBgR[gy] = rowRs[gridW / 2]
            rowBgG[gy] = rowGs[gridW / 2]
            rowBgB[gy] = rowBs[gridW / 2]
        }

        return Grid(
            width: gridW, height: gridH,
            r: rOut, g: gOut, b: bOut, contrast: contrastOut,
            rowBgR: rowBgR, rowBgG: rowBgG, rowBgB: rowBgB
        )
    }

    private static func mergeOverlapping(_ rects: [CGRect]) -> [CGRect] {
        var remaining = rects
        var merged: [CGRect] = []
        while !remaining.isEmpty {
            var current = remaining.removeFirst()
            var changed = true
            while changed {
                changed = false
                var i = 0
                while i < remaining.count {
                    if current.insetBy(dx: -4, dy: -4).intersects(remaining[i]) {
                        current = current.union(remaining.remove(at: i))
                        changed = true
                    } else {
                        i += 1
                    }
                }
            }
            merged.append(current)
        }
        return merged
    }
}
