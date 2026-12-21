import CoreGraphics
import Foundation

/// How fixed, non-scrolling left/right sidebars should be handled during scrolling capture render.
public enum ScrollSidebarHandling: String, CaseIterable, Sendable, Equatable {
    /// Keep every stitched slice untouched (raw pixels).
    case keep
    /// Draw fixed sidebars once from the top frame and extend their background downward (no repetition).
    case freeze
    /// Crop away fixed sidebars horizontally to output only the scrolling main pane.
    case crop
}

/// User-configurable cleanup options applied when stitching a scrolling capture.
public struct ScrollCleanupOptions: Equatable, Sendable {
    public var removeScrollbars: Bool
    public var suppressStationaryOverlays: Bool
    public var sidebarHandling: ScrollSidebarHandling
    public var trimStickyFooter: Bool

    public init(
        removeScrollbars: Bool = true,
        suppressStationaryOverlays: Bool = false,
        sidebarHandling: ScrollSidebarHandling = .freeze,
        trimStickyFooter: Bool = false
    ) {
        self.removeScrollbars = removeScrollbars
        self.suppressStationaryOverlays = suppressStationaryOverlays
        self.sidebarHandling = sidebarHandling
        self.trimStickyFooter = trimStickyFooter
    }

    public static let raw = ScrollCleanupOptions(
        removeScrollbars: false,
        suppressStationaryOverlays: false,
        sidebarHandling: .keep,
        trimStickyFooter: false
    )

    public var isAnyEnabled: Bool {
        removeScrollbars || suppressStationaryOverlays || sidebarHandling != .keep || trimStickyFooter
    }
}

/// Detected stationary textured sidebars on the left and/or right edges of a scrolling capture.
public struct DetectedFixedSidebars: Equatable, Sendable {
    public let leftWidth: Int
    public let rightWidth: Int
    public let fullWidth: Int

    public init(leftWidth: Int, rightWidth: Int, fullWidth: Int) {
        self.leftWidth = max(0, leftWidth)
        self.rightWidth = max(0, rightWidth)
        self.fullWidth = max(0, fullWidth)
    }

    public var hasAny: Bool { leftWidth > 0 || rightWidth > 0 }

    public var scrollableXRange: Range<Int> {
        let lower = min(leftWidth, fullWidth)
        let upper = max(lower, fullWidth - rightWidth)
        return lower..<upper
    }
}

/// Detected vertical scrollbar track and per-frame thumb vertical extents (in top-left full-res pixels).
public struct DetectedScrollbar: Equatable, Sendable {
    /// Horizontal pixel range of the scrollbar thumb/track in full-resolution frame coordinates.
    public let trackXRange: Range<Int>
    /// Per-frame vertical pixel range of the visible scrollbar thumb (`nil` if absent in that frame).
    public let thumbYRanges: [Range<Int>?]

    public init(trackXRange: Range<Int>, thumbYRanges: [Range<Int>?]) {
        self.trackXRange = trackXRange
        self.thumbYRanges = thumbYRanges
    }
}

/// Detects and removes scrolling-capture visual artifacts that break long-screenshot aesthetics:
/// 1. Moving scrollbar thumbs along pane or window edges (both overlay and classic track scrollbars).
/// 2. Fixed left/right sidebars that would otherwise repeat on every stitched segment.
public enum ScrollCaptureCleaner {
    // MARK: - 1. Fixed Sidebar Detection

    /// Detects contiguous stationary textured sidebars on the left and/or right edges across frames.
    /// Pure blank/flat margins (e.g. centered articles) are intentionally NOT classified as sidebars.
    public static func detectFixedSidebars(
        frames: [CGImage],
        offsets: [Int],
        fullFrameSize: CGSize
    ) -> DetectedFixedSidebars {
        let fullW = Int(fullFrameSize.width.rounded())
        let fullH = Int(fullFrameSize.height.rounded())
        guard frames.count >= 2, frames.count == offsets.count,
              fullW >= 120, fullH >= 64 else {
            return DetectedFixedSidebars(leftWidth: 0, rightWidth: 0, fullWidth: fullW)
        }

        let sampleW = min(fullW, 320)
        let sampleH = min(fullH, 240)
        let grids = frames.compactMap { rgbaBuffer(for: $0, width: sampleW, height: sampleH) }
        guard grids.count == frames.count else {
            return DetectedFixedSidebars(leftWidth: 0, rightWidth: 0, fullWidth: fullW)
        }

        var colChanged = [Int](repeating: 0, count: sampleW)
        var colTextured = [Int](repeating: 0, count: sampleW)
        var colStationaryTextured = [Int](repeating: 0, count: sampleW)
        var activeRowTotal = 0

        for i in 0..<(grids.count - 1) {
            let shift = abs(offsets[i + 1] - offsets[i])
            guard shift >= 24 else { continue }
            let a = grids[i]
            let b = grids[i + 1]

            for y in 1..<sampleH {
                let rowBase = y * sampleW * 4
                let prevRowBase = (y - 1) * sampleW * 4
                var rowChangedCols = 0
                for x in 0..<sampleW {
                    let idx = rowBase + x * 4
                    let diff = abs(Int(a[idx]) - Int(b[idx]))
                        + abs(Int(a[idx + 1]) - Int(b[idx + 1]))
                        + abs(Int(a[idx + 2]) - Int(b[idx + 2]))
                    if diff > 24 { rowChangedCols += 1 }
                }
                // Skip sticky header/footer rows or completely blank rows.
                if rowChangedCols * 12 < sampleW { continue }
                activeRowTotal += 1

                for x in 0..<sampleW {
                    let idx = rowBase + x * 4
                    let upIdx = prevRowBase + x * 4
                    let diff = abs(Int(a[idx]) - Int(b[idx]))
                        + abs(Int(a[idx + 1]) - Int(b[idx + 1]))
                        + abs(Int(a[idx + 2]) - Int(b[idx + 2]))
                    if diff > 24 {
                        colChanged[x] += 1
                    }
                    let vGradA = abs(Int(a[idx]) - Int(a[upIdx]))
                        + abs(Int(a[idx + 1]) - Int(a[upIdx + 1]))
                        + abs(Int(a[idx + 2]) - Int(a[upIdx + 2]))
                    let vGradB = abs(Int(b[idx]) - Int(b[upIdx]))
                        + abs(Int(b[idx + 1]) - Int(b[upIdx + 1]))
                        + abs(Int(b[idx + 2]) - Int(b[upIdx + 2]))
                    if max(vGradA, vGradB) >= 24 {
                        colTextured[x] += 1
                        if diff <= 16 {
                            colStationaryTextured[x] += 1
                        }
                    }
                }
            }
        }

        guard activeRowTotal >= 12 else {
            return DetectedFixedSidebars(leftWidth: 0, rightWidth: 0, fullWidth: fullW)
        }

        // Classify each column: scrolling vs stationary-textured vs flat/blank.
        var isScrolling = [Bool](repeating: false, count: sampleW)
        var isStationaryTextured = [Bool](repeating: false, count: sampleW)
        let minChangedRows = max(3, activeRowTotal / 10)
        let minTexturedRows = max(3, activeRowTotal / 20)

        for x in 0..<sampleW {
            if colChanged[x] >= minChangedRows {
                isScrolling[x] = true
            } else if colTextured[x] >= minTexturedRows,
                      colStationaryTextured[x] * 10 >= colTextured[x] * 8 {
                isStationaryTextured[x] = true
            }
        }

        // Ignore isolated 1-column scrolling blips (e.g. thin edge scrollbar inside a sidebar).
        func isSustainedScrolling(_ x: Int) -> Bool {
            guard isScrolling[x] else { return false }
            let leftNeighbor = x > 0 && isScrolling[x - 1]
            let rightNeighbor = x + 1 < sampleW && isScrolling[x + 1]
            return leftNeighbor || rightNeighbor
        }

        let maxSidebarCols = sampleW * 45 / 100
        let minSidebarCols = max(6, sampleW * 5 / 100)

        // Scan inward from left edge.
        var leftCols = 0
        var leftTexturedCount = 0
        var lastLeftTextured = -1
        for x in 0..<maxSidebarCols {
            if isSustainedScrolling(x) { break }
            if isStationaryTextured[x] {
                leftTexturedCount += 1
                lastLeftTextured = x
            }
            leftCols = x + 1
        }
        // Require genuine stationary textured UI so blank margins are never misclassified.
        if leftCols < minSidebarCols || leftTexturedCount < max(3, leftCols / 6) {
            leftCols = 0
        } else if lastLeftTextured >= 0 {
            // Trim trailing blank padding that belongs to the scrolling pane's left margin,
            // while keeping a modest padding/divider belonging to the sidebar.
            let maxPad = max(4, sampleW / 32)
            leftCols = min(leftCols, lastLeftTextured + 1 + maxPad)
        }

        // Scan inward from right edge.
        var rightCols = 0
        var rightTexturedCount = 0
        var firstRightTextured = sampleW
        for offset in 0..<maxSidebarCols {
            let x = sampleW - 1 - offset
            if x <= leftCols + sampleW * 35 / 100 { break }
            if isSustainedScrolling(x) { break }
            if isStationaryTextured[x] {
                rightTexturedCount += 1
                firstRightTextured = x
            }
            rightCols = offset + 1
        }
        if rightCols < minSidebarCols || rightTexturedCount < max(3, rightCols / 6) {
            rightCols = 0
        } else if firstRightTextured < sampleW {
            let maxPad = max(4, sampleW / 32)
            let spanFromTextured = sampleW - firstRightTextured + maxPad
            rightCols = min(rightCols, spanFromTextured)
        }

        // Ensure at least 40% of the frame remains as the main scrollable area.
        if leftCols + rightCols > sampleW * 60 / 100 {
            if leftCols >= rightCols { rightCols = 0 } else { leftCols = 0 }
        }

        let scaleX = Double(fullW) / Double(sampleW)
        let leftPx = leftCols > 0 ? Int((Double(leftCols) * scaleX).rounded()) : 0
        let rightPx = rightCols > 0 ? Int((Double(rightCols) * scaleX).rounded()) : 0

        return DetectedFixedSidebars(
            leftWidth: min(leftPx, fullW / 2),
            rightWidth: min(rightPx, fullW / 2),
            fullWidth: fullW
        )
    }

    /// Builds a 1px-tall horizontal strip representing a frozen sidebar's clean background color
    /// (preserving any subtle vertical inner divider line) for seamless downward extension.
    public static func sampleSidebarExtensionStrip(
        from firstImage: CGImage,
        sidebarXRange: Range<Int>,
        innerEdgeIsLeft: Bool
    ) -> CGImage? {
        let clampedLower = max(0, sidebarXRange.lowerBound)
        let clampedUpper = min(firstImage.width, sidebarXRange.upperBound)
        let stripW = clampedUpper - clampedLower
        guard stripW >= 1, firstImage.height >= 16 else { return nil }

        let cropRect = CGRect(x: clampedLower, y: 0, width: stripW, height: firstImage.height)
        guard let sidebarImg = firstImage.cropping(to: cropRect) else { return nil }

        let sampleH = min(firstImage.height, 256)
        guard let rgba = rgbaBuffer(for: sidebarImg, width: stripW, height: sampleH) else { return nil }

        // Compute robust background color from the lower half of the sidebar (ignoring top headers).
        let yStart = sampleH / 3
        let stepX = max(1, stripW / 48)
        let stepY = max(1, (sampleH - yStart) / 48)
        var bgRs: [UInt8] = [], bgGs: [UInt8] = [], bgBs: [UInt8] = []
        bgRs.reserveCapacity(512); bgGs.reserveCapacity(512); bgBs.reserveCapacity(512)

        for y in stride(from: yStart, to: sampleH, by: stepY) {
            let rowBase = y * stripW * 4
            for x in stride(from: 0, to: stripW, by: stepX) {
                let idx = rowBase + x * 4
                bgRs.append(rgba[idx])
                bgGs.append(rgba[idx + 1])
                bgBs.append(rgba[idx + 2])
            }
        }
        guard !bgRs.isEmpty else { return nil }
        let bgR = medianUInt8(bgRs)
        let bgG = medianUInt8(bgGs)
        let bgB = medianUInt8(bgBs)

        var rowPixels = [UInt8](repeating: 255, count: stripW * 4)
        for x in 0..<stripW {
            let idx = x * 4
            rowPixels[idx] = bgR
            rowPixels[idx + 1] = bgG
            rowPixels[idx + 2] = bgB
            rowPixels[idx + 3] = 255
        }

        // Preserve any 1–3px vertical divider line along the inner boundary of the sidebar.
        let borderCols = min(3, stripW)
        for offset in 0..<borderCols {
            let x = innerEdgeIsLeft ? offset : (stripW - 1 - offset)
            var colR: [UInt8] = [], colG: [UInt8] = [], colB: [UInt8] = []
            colR.reserveCapacity(sampleH)
            colG.reserveCapacity(sampleH)
            colB.reserveCapacity(sampleH)
            for y in 0..<sampleH {
                let idx = (y * stripW + x) * 4
                colR.append(rgba[idx])
                colG.append(rgba[idx + 1])
                colB.append(rgba[idx + 2])
            }
            let idx = x * 4
            rowPixels[idx] = medianUInt8(colR)
            rowPixels[idx + 1] = medianUInt8(colG)
            rowPixels[idx + 2] = medianUInt8(colB)
            rowPixels[idx + 3] = 255
        }

        let cs = firstImage.colorSpace ?? CGColorSpaceCreateDeviceRGB()
        guard let provider = CGDataProvider(data: Data(rowPixels) as CFData) else { return nil }
        return CGImage(
            width: stripW,
            height: 1,
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: stripW * 4,
            space: cs,
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue),
            provider: provider,
            decode: nil,
            shouldInterpolate: false,
            intent: .defaultIntent
        )
    }

    // MARK: - 2. Scrollbar Detection & Removal

    /// Default candidate horizontal strip ranges to inspect for scrollbars (right edge of scrollable pane,
    /// outer right edge when a right sidebar is retained, and left edge of scrollable pane).
    public static func defaultScrollbarCandidateZones(
        fullWidth: Int,
        sidebars: DetectedFixedSidebars,
        includeOuterSidebarEdges: Bool
    ) -> [Range<Int>] {
        guard fullWidth >= 64 else { return [] }
        let stripW = min(44, max(24, fullWidth / 24))
        var zones: [Range<Int>] = []

        func appendZone(_ range: Range<Int>) {
            let lo = max(0, range.lowerBound)
            let hi = min(fullWidth, range.upperBound)
            guard hi - lo >= 12 else { return }
            let clamped = lo..<hi
            if !zones.contains(where: { $0.overlaps(clamped) }) {
                zones.append(clamped)
            }
        }

        let scroll = sidebars.scrollableXRange
        if scroll.count >= 48 {
            // Primary: right inner edge of the scrollable pane.
            appendZone(max(scroll.lowerBound, scroll.upperBound - stripW)..<scroll.upperBound)
            // Secondary: left inner edge (RTL / left-side scrollbars).
            appendZone(scroll.lowerBound..<min(scroll.upperBound, scroll.lowerBound + stripW))
        }
        if includeOuterSidebarEdges {
            // Outer right edge of the full capture (e.g. window scrollbar or sidebar scrollbar).
            appendZone(max(0, fullWidth - stripW)..<fullWidth)
        }
        return zones
    }

    /// Detects moving scrollbar thumbs inside the specified candidate vertical strips.
    /// Uses a callback so callers can crop narrow strips on-demand without keeping all full-res frames in memory.
    public static func detectScrollbars(
        frameCount: Int,
        frameSize: CGSize,
        offsets: [Int],
        candidateZones: [Range<Int>],
        sampleStrip: (_ frameIndex: Int, _ stripRect: CGRect) -> CGImage?
    ) -> [DetectedScrollbar] {
        let fullW = Int(frameSize.width.rounded())
        let fullH = Int(frameSize.height.rounded())
        guard frameCount >= 2, offsets.count == frameCount, fullW >= 64, fullH >= 64 else {
            return []
        }

        var results: [DetectedScrollbar] = []
        for zone in candidateZones {
            let lo = max(0, zone.lowerBound)
            let hi = min(fullW, zone.upperBound)
            let stripW = hi - lo
            guard stripW >= 8 else { continue }

            let stripRect = CGRect(x: lo, y: 0, width: stripW, height: fullH)
            if let detected = detectScrollbarInStrip(
                frameCount: frameCount,
                stripOriginX: lo,
                stripWidth: stripW,
                fullHeight: fullH,
                offsets: offsets,
                loadStrip: { idx in sampleStrip(idx, stripRect) }
            ) {
                results.append(detected)
            }
        }
        return results
    }

    private static func detectScrollbarInStrip(
        frameCount: Int,
        stripOriginX: Int,
        stripWidth: Int,
        fullHeight: Int,
        offsets: [Int],
        loadStrip: (Int) -> CGImage?
    ) -> DetectedScrollbar? {
        // Keep full horizontal resolution (critical for 6–14px scrollbars) while capping vertical
        // analysis height to <= 360 rows for speed.
        let sampleH = min(fullHeight, 360)
        let scaleY = Double(fullHeight) / Double(sampleH)

        var buffers: [[UInt8]] = []
        buffers.reserveCapacity(frameCount)
        for i in 0..<frameCount {
            guard let img = loadStrip(i),
                  let buf = rgbaBuffer(for: img, width: stripWidth, height: sampleH) else {
                return nil
            }
            buffers.append(buf)
        }

        // Compute per-pixel temporal median reference across frames (clean track/background).
        let pixelCount = stripWidth * sampleH
        var refR = [UInt8](repeating: 0, count: pixelCount)
        var refG = [UInt8](repeating: 0, count: pixelCount)
        var refB = [UInt8](repeating: 0, count: pixelCount)

        if frameCount >= 3 {
            var tmpR = [UInt8](repeating: 0, count: frameCount)
            var tmpG = [UInt8](repeating: 0, count: frameCount)
            var tmpB = [UInt8](repeating: 0, count: frameCount)
            for p in 0..<pixelCount {
                let idx = p * 4
                for f in 0..<frameCount {
                    tmpR[f] = buffers[f][idx]
                    tmpG[f] = buffers[f][idx + 1]
                    tmpB[f] = buffers[f][idx + 2]
                }
                tmpR.sort(); tmpG.sort(); tmpB.sort()
                refR[p] = tmpR[frameCount / 2]
                refG[p] = tmpG[frameCount / 2]
                refB[p] = tmpB[frameCount / 2]
            }
        } else {
            // For 2 frames, use each column's vertical median across both frames as clean track baseline.
            var colR = [UInt8](repeating: 0, count: sampleH * 2)
            var colG = [UInt8](repeating: 0, count: sampleH * 2)
            var colB = [UInt8](repeating: 0, count: sampleH * 2)
            for x in 0..<stripWidth {
                var k = 0
                for f in 0..<2 {
                    for y in 0..<sampleH {
                        let idx = (y * stripWidth + x) * 4
                        colR[k] = buffers[f][idx]
                        colG[k] = buffers[f][idx + 1]
                        colB[k] = buffers[f][idx + 2]
                        k += 1
                    }
                }
                colR.sort(); colG.sort(); colB.sort()
                let mr = colR[sampleH], mg = colG[sampleH], mb = colB[sampleH]
                for y in 0..<sampleH {
                    let p = y * stripWidth + x
                    refR[p] = mr; refG[p] = mg; refB[p] = mb
                }
            }
        }

        // For every frame and every pixel in the strip, mark pixels that:
        // 1. Differ from the temporal clean reference (not static track/background), AND
        // 2. Do NOT match the world-aligned adjacent frame (not scrolling content).
        var colAnomalyScore = [Int](repeating: 0, count: stripWidth)
        var frameMask = Array(repeating: [Bool](repeating: false, count: pixelCount), count: frameCount)

        for f in 0..<frameCount {
            let neighbor = f + 1 < frameCount ? f + 1 : f - 1
            let altNeighbor: Int? = (f > 0 && f + 1 < frameCount) ? f - 1 : nil
            let shiftPrimary = Int((Double(offsets[f] - offsets[neighbor]) / scaleY).rounded())
            let shiftAlt = altNeighbor.map { Int((Double(offsets[f] - offsets[$0]) / scaleY).rounded()) }

            let cur = buffers[f]
            let nb = buffers[neighbor]
            let alt = altNeighbor.map { buffers[$0] }

            for y in 0..<sampleH {
                let rowBase = y * stripWidth
                let nyPrimary = y + shiftPrimary
                let hasPrimary = nyPrimary >= 0 && nyPrimary < sampleH
                let nyAlt = shiftAlt.map { y + $0 }
                let hasAlt = nyAlt.map { $0 >= 0 && $0 < sampleH } ?? false

                for x in 0..<stripWidth {
                    let p = rowBase + x
                    let idx = p * 4
                    let r = Int(cur[idx]), g = Int(cur[idx + 1]), b = Int(cur[idx + 2])

                    let tempDiff = abs(r - Int(refR[p])) + abs(g - Int(refG[p])) + abs(b - Int(refB[p]))
                    guard tempDiff >= 18 else { continue }

                    // Check world-aligned match against available neighbor(s).
                    var matchesScrollingContent = false
                    if hasPrimary {
                        let nIdx = (nyPrimary * stripWidth + x) * 4
                        let wDiff = abs(r - Int(nb[nIdx])) + abs(g - Int(nb[nIdx + 1])) + abs(b - Int(nb[nIdx + 2]))
                        if wDiff <= 18 { matchesScrollingContent = true }
                    }
                    if !matchesScrollingContent, hasAlt, let alt, let nyAlt {
                        let nIdx = (nyAlt * stripWidth + x) * 4
                        let wDiff = abs(r - Int(alt[nIdx])) + abs(g - Int(alt[nIdx + 1])) + abs(b - Int(alt[nIdx + 2]))
                        if wDiff <= 18 { matchesScrollingContent = true }
                    }

                    if !matchesScrollingContent {
                        frameMask[f][p] = true
                        colAnomalyScore[x] += 1
                    }
                }
            }
        }

        // Find the sharpest contiguous narrow column band [barX0, barX1) corresponding to the scrollbar thumb.
        guard let maxColScore = colAnomalyScore.max(), maxColScore >= max(6, sampleH / 20) else {
            return nil
        }
        let colThreshold = max(4, maxColScore * 35 / 100)

        var bestBand: Range<Int>?
        var bestBandSum = 0
        var x = 0
        while x < stripWidth {
            guard colAnomalyScore[x] >= colThreshold else {
                x += 1
                continue
            }
            let start = x
            var sum = 0
            while x < stripWidth && colAnomalyScore[x] >= colThreshold {
                sum += colAnomalyScore[x]
                x += 1
            }
            let bandW = x - start
            // A real scrollbar thumb is narrow (2..26px in full-res strip coordinates).
            if bandW >= 2 && bandW <= 26 && sum > bestBandSum {
                bestBandSum = sum
                bestBand = start..<x
            }
        }
        guard let band = bestBand else { return nil }

        // Extract the primary contiguous vertical thumb segment [y0, y1) in each frame.
        var thumbYRanges: [Range<Int>?] = Array(repeating: nil, count: frameCount)
        var centers: [(frame: Int, centerY: Double)] = []
        let bandW = band.count
        let minActiveCols = max(1, (bandW + 1) / 2)

        for f in 0..<frameCount {
            var activeRow = [Bool](repeating: false, count: sampleH)
            for y in 0..<sampleH {
                let rowBase = y * stripWidth
                var hits = 0
                for bx in band where frameMask[f][rowBase + bx] {
                    hits += 1
                }
                if hits >= minActiveCols {
                    activeRow[y] = true
                }
            }

            // Bridge 1–2 row anti-aliasing gaps inside the thumb.
            if sampleH >= 4 {
                for y in 1..<(sampleH - 1) where !activeRow[y] && activeRow[y - 1] && activeRow[y + 1] {
                    activeRow[y] = true
                }
            }

            // Pick the longest contiguous vertical run as the seed for frame `f`'s thumb.
            var bestRun: Range<Int>?
            var y = 0
            while y < sampleH {
                guard activeRow[y] else { y += 1; continue }
                let start = y
                while y < sampleH && activeRow[y] { y += 1 }
                if (y - start) > (bestRun?.count ?? 0) {
                    bestRun = start..<y
                }
            }

            // Expand the seed run contiguously across rows that match the thumb's color and differ
            // from the strip's clean background (handles tall thumbs whose middle overlaps across all frames).
            if var run = bestRun, run.count >= max(3, sampleH / 45) {
                let cur = buffers[f]
                var thumbRs: [UInt8] = [], thumbGs: [UInt8] = [], thumbBs: [UInt8] = []
                thumbRs.reserveCapacity(run.count * bandW)
                thumbGs.reserveCapacity(run.count * bandW)
                thumbBs.reserveCapacity(run.count * bandW)
                for ry in run {
                    let rowBase = ry * stripWidth
                    for bx in band {
                        let idx = (rowBase + bx) * 4
                        thumbRs.append(cur[idx]); thumbGs.append(cur[idx + 1]); thumbBs.append(cur[idx + 2])
                    }
                }
                let tr = Int(medianUInt8(thumbRs))
                let tg = Int(medianUInt8(thumbGs))
                let tb = Int(medianUInt8(thumbBs))

                func rowMatchesThumb(_ ry: Int) -> Bool {
                    let rowBase = ry * stripWidth
                    var matched = 0
                    for bx in band {
                        let idx = (rowBase + bx) * 4
                        let d = abs(Int(cur[idx]) - tr) + abs(Int(cur[idx + 1]) - tg) + abs(Int(cur[idx + 2]) - tb)
                        if d <= 22 { matched += 1 }
                    }
                    return matched >= minActiveCols
                }

                var lo = run.lowerBound
                while lo > 0 && rowMatchesThumb(lo - 1) { lo -= 1 }
                var hi = run.upperBound
                while hi < sampleH && rowMatchesThumb(hi) { hi += 1 }
                run = lo..<hi

                if run.count <= sampleH * 85 / 100 {
                    let padY = max(2, Int(ceil(scaleY * 1.5)))
                    let fullY0 = max(0, Int(floor(Double(run.lowerBound) * scaleY)) - padY)
                    let fullY1 = min(fullHeight, Int(ceil(Double(run.upperBound) * scaleY)) + padY)
                    if fullY1 > fullY0 {
                        thumbYRanges[f] = fullY0..<fullY1
                        centers.append((f, Double(fullY0 + fullY1) * 0.5))
                    }
                }
            }
        }

        // Require the thumb to be detected in at least 2 frames AND actually move vertically
        // in the scroll direction (rules out stationary sidebar icons or random edge flicker).
        guard centers.count >= 2 else { return nil }
        var concordantMoves = 0
        var totalMoves = 0
        for i in 0..<(centers.count - 1) {
            let f0 = centers[i].frame
            let f1 = centers[i + 1].frame
            let dOffset = offsets[f1] - offsets[f0]
            let dThumb = centers[i + 1].centerY - centers[i].centerY
            guard abs(dOffset) >= 20 else { continue }
            totalMoves += 1
            if (dOffset > 0 && dThumb >= 1.5) || (dOffset < 0 && dThumb <= -1.5) {
                concordantMoves += 1
            }
        }
        guard totalMoves > 0, concordantMoves * 2 >= totalMoves else { return nil }

        // Pad X slightly (±2px) to cover anti-aliased rounded pill edges.
        let padX = 2
        let fullX0 = max(stripOriginX, stripOriginX + band.lowerBound - padX)
        let fullX1 = min(stripOriginX + stripWidth, stripOriginX + band.upperBound + padX)
        guard fullX1 > fullX0 else { return nil }

        return DetectedScrollbar(
            trackXRange: fullX0..<fullX1,
            thumbYRanges: thumbYRanges
        )
    }

    /// Finds an unobstructed donor patch from a neighboring frame where the world content behind
    /// frame `targetIndex`'s scrollbar thumb has scrolled clear of that neighbor's scrollbar thumb.
    public static func findScrollbarDonorPatch(
        scrollbar: DetectedScrollbar,
        sliceRange: Range<Int>,
        targetIndex: Int,
        offsets: [Int],
        frameHeight: Int
    ) -> ScrollStationaryOverlayFilter.DonorPatch? {
        guard targetIndex >= 0, targetIndex < offsets.count,
              targetIndex < scrollbar.thumbYRanges.count,
              let thumbY = scrollbar.thumbYRanges[targetIndex],
              frameHeight > 0 else {
            return nil
        }
        let overlapY0 = max(sliceRange.lowerBound, thumbY.lowerBound)
        let overlapY1 = min(sliceRange.upperBound, thumbY.upperBound)
        guard overlapY1 > overlapY0 else { return nil }

        let targetOffset = offsets[targetIndex]
        let worldY0 = targetOffset + overlapY0
        let worldY1 = targetOffset + overlapY1
        let trackX = scrollbar.trackXRange

        let maxRadius = max(targetIndex, offsets.count - 1 - targetIndex)
        for radius in 1...max(1, maxRadius) {
            for donorIndex in [targetIndex + radius, targetIndex - radius]
            where donorIndex >= 0 && donorIndex < offsets.count {
                let donorY0 = worldY0 - offsets[donorIndex]
                let donorY1 = worldY1 - offsets[donorIndex]
                guard donorY0 >= 0, donorY1 <= frameHeight else { continue }
                if let donorThumb = scrollbar.thumbYRanges[donorIndex] {
                    let paddedThumb = (donorThumb.lowerBound - 2)..<(donorThumb.upperBound + 2)
                    if donorY0 < paddedThumb.upperBound && donorY1 > paddedThumb.lowerBound {
                        continue
                    }
                }
                return ScrollStationaryOverlayFilter.DonorPatch(
                    donorIndex: donorIndex,
                    donorSourceRect: CGRect(x: trackX.lowerBound, y: donorY0, width: trackX.count, height: donorY1 - donorY0),
                    targetViewportRect: CGRect(x: trackX.lowerBound, y: overlapY0, width: trackX.count, height: overlapY1 - overlapY0)
                )
            }
        }
        return nil
    }

    /// Builds a full-height clean track image for `scrollbar` by taking the per-pixel temporal median
    /// across all frames where that row is NOT covered by the scrollbar thumb. Used as a seamless
    /// fallback when no world-aligned donor frame exists (e.g. top of frame 0 or bottom of last frame).
    public static func buildCleanTrackStrip(
        scrollbar: DetectedScrollbar,
        frameCount: Int,
        frameHeight: Int,
        colorSpace: CGColorSpace?,
        sampleTrack: (_ frameIndex: Int, _ trackRect: CGRect) -> CGImage?
    ) -> CGImage? {
        let trackW = scrollbar.trackXRange.count
        guard frameCount >= 2, trackW >= 1, frameHeight >= 1 else { return nil }
        let trackRect = CGRect(x: scrollbar.trackXRange.lowerBound, y: 0, width: trackW, height: frameHeight)

        var buffers: [[UInt8]] = []
        buffers.reserveCapacity(frameCount)
        for i in 0..<frameCount {
            guard let img = sampleTrack(i, trackRect),
                  let buf = rgbaBuffer(for: img, width: trackW, height: frameHeight) else {
                return nil
            }
            buffers.append(buf)
        }

        var out = [UInt8](repeating: 255, count: trackW * frameHeight * 4)
        var rs: [UInt8] = [], gs: [UInt8] = [], bs: [UInt8] = []
        rs.reserveCapacity(frameCount); gs.reserveCapacity(frameCount); bs.reserveCapacity(frameCount)

        for y in 0..<frameHeight {
            let rowBase = y * trackW * 4
            for x in 0..<trackW {
                let idx = rowBase + x * 4
                rs.removeAll(keepingCapacity: true)
                gs.removeAll(keepingCapacity: true)
                bs.removeAll(keepingCapacity: true)

                for f in 0..<frameCount {
                    if let thumb = scrollbar.thumbYRanges[f], thumb.contains(y) {
                        continue
                    }
                    rs.append(buffers[f][idx])
                    gs.append(buffers[f][idx + 1])
                    bs.append(buffers[f][idx + 2])
                }
                if rs.isEmpty {
                    // All frames covered this row: fall back to all frames median.
                    for f in 0..<frameCount {
                        rs.append(buffers[f][idx])
                        gs.append(buffers[f][idx + 1])
                        bs.append(buffers[f][idx + 2])
                    }
                }
                out[idx] = medianUInt8(rs)
                out[idx + 1] = medianUInt8(gs)
                out[idx + 2] = medianUInt8(bs)
                out[idx + 3] = 255
            }
        }

        let cs = colorSpace ?? CGColorSpaceCreateDeviceRGB()
        guard let provider = CGDataProvider(data: Data(out) as CFData) else { return nil }
        return CGImage(
            width: trackW,
            height: frameHeight,
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: trackW * 4,
            space: cs,
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue),
            provider: provider,
            decode: nil,
            shouldInterpolate: false,
            intent: .defaultIntent
        )
    }

    // MARK: - 3. Consistent Sticky Footer Detection

    /// Detects a consistent stationary bottom bar (e.g. chat input box or fixed footer) across
    /// scrolling frame pairs. Returns the conservative minimum height in pixels, or 0 if none.
    public static func detectConsistentStickyFooterHeight(
        signatures: [ScrollSignature],
        offsets: [Int]
    ) -> Int {
        guard signatures.count >= 2, signatures.count == offsets.count else { return 0 }
        var bottoms: [Int] = []
        var scrollingPairs = 0
        for i in 0..<(signatures.count - 1) {
            guard abs(offsets[i + 1] - offsets[i]) >= 24 else { continue }
            scrollingPairs += 1
            let margins = ScrollAlignment.detectStickyMargins(signatures[i], signatures[i + 1])
            if margins.bottom >= 24 {
                bottoms.append(margins.bottom)
            }
        }
        guard scrollingPairs > 0, bottoms.count * 10 >= scrollingPairs * 8,
              let minBottom = bottoms.min() else {
            return 0
        }
        return minBottom
    }

    // MARK: - Helpers

    private static func rgbaBuffer(for image: CGImage, width: Int, height: Int) -> [UInt8]? {
        guard width > 0, height > 0 else { return nil }
        let bytesPerRow = width * 4
        var rgba = [UInt8](repeating: 0, count: bytesPerRow * height)
        let cs = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: &rgba,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: bytesPerRow,
            space: cs,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        ) else { return nil }
        ctx.interpolationQuality = .low
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return rgba
    }

    private static func medianUInt8(_ values: [UInt8]) -> UInt8 {
        guard !values.isEmpty else { return 0 }
        let sorted = values.sorted()
        return sorted[sorted.count / 2]
    }
}
