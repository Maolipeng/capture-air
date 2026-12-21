import Foundation

public struct ScrollSignature: Sendable, Equatable {
    public let rows: Int
    public let columns: Int
    public let samples: [UInt8]
    public let texture: [UInt8]

    public init(rows: Int, columns: Int, samples: [UInt8], texture: [UInt8]) {
        self.rows = rows
        self.columns = columns
        self.samples = samples
        self.texture = texture
    }

    /// Returns true if two frames are effectively the same content, tolerating
    /// tiny localized animations (blinking cursors, small spinners, clocks).
    public func resembles(_ other: Self) -> Bool {
        guard rows == other.rows, columns == other.columns, rows > 0, columns > 0 else { return false }
        let rowStep = max(1, rows / 160)
        var differentSamples = 0
        var totalSamples = 0
        var changedRows = 0
        var sampledRows = 0

        samples.withUnsafeBufferPointer { aBuf in
            other.samples.withUnsafeBufferPointer { bBuf in
                guard let ap = aBuf.baseAddress, let bp = bBuf.baseAddress else { return }
                for y in stride(from: 0, to: rows, by: rowStep) {
                    var rowDiff = 0
                    let rowBase = y * columns
                    for x in 0..<columns {
                        let av = Int(ap[rowBase &+ x])
                        let bv = Int(bp[rowBase &+ x])
                        let diff = av >= bv ? av - bv : bv - av
                        if diff > 12 {
                            rowDiff &+= 1
                        }
                    }
                    differentSamples &+= rowDiff
                    totalSamples &+= columns
                    sampledRows &+= 1
                    if rowDiff * 10 >= columns {
                        changedRows &+= 1
                    }
                }
            }
        }
        // Strict global similarity, OR localized animation affecting <1.2% pixels and <6% of rows.
        if differentSamples * 500 <= totalSamples { return true }
        return differentSamples * 85 <= totalSamples && changedRows * 16 <= sampledRows
    }
}

public enum ScrollAlignment {
    public struct Join: Sendable, Equatable {
        public let shift: Int
        public let seam: Int
        public let seamRange: ClosedRange<Int>

        public init(shift: Int, seam: Int, seamRange: ClosedRange<Int>) {
            self.shift = shift
            self.seam = seam
            self.seamRange = seamRange
        }
    }

    public enum Match: Sendable, Equatable {
        case forward(Join)
        case reverse
        case uncertain
    }

    package enum DirectionalMatch {
        case forward(Join)
        case reverse(Join?)
        case uncertain
    }

    public struct StickyMargins: Sendable, Equatable {
        public let top: Int
        public let bottom: Int

        public init(top: Int, bottom: Int) {
            self.top = top
            self.bottom = bottom
        }
    }

    private struct Candidate {
        let shift: Int
        let error: Double
    }

    /// Detects contiguous stationary top/bottom chrome (sticky headers, navbars, footers)
    /// that did not move between two frames, capped so sufficient scrollable body remains.
    public static func detectStickyMargins(_ previous: ScrollSignature, _ current: ScrollSignature) -> StickyMargins {
        let height = current.rows
        guard height == previous.rows, current.columns == previous.columns, height >= 64 else {
            return StickyMargins(top: 0, bottom: 0)
        }
        let maxTop = height * 35 / 100
        let maxBottom = height * 25 / 100

        var top = 0
        var sawTexturedTop = false
        for y in 0..<maxTop {
            let dist = fullRowDistance(previous, y, current, y)
            if dist <= 3.0 {
                if current.texture[y] >= 16 { sawTexturedTop = true }
                top = y + 1
            } else {
                break
            }
        }
        // Only treat as sticky chrome if it actually contains visible textured UI (not just blank margin).
        if !sawTexturedTop { top = 0 }

        var bottom = 0
        var sawTexturedBottom = false
        for offset in 0..<maxBottom {
            let y = height - 1 - offset
            guard y > top + 48 else { break }
            let dist = fullRowDistance(previous, y, current, y)
            if dist <= 3.0 {
                if current.texture[y] >= 16 { sawTexturedBottom = true }
                bottom = offset + 1
            } else {
                break
            }
        }
        if !sawTexturedBottom { bottom = 0 }

        return StickyMargins(top: top, bottom: bottom)
    }

    public static func match(_ previous: ScrollSignature, _ current: ScrollSignature) -> Match {
        switch directionalMatch(previous, current) {
        case .forward(let join): return .forward(join)
        case .reverse: return .reverse
        case .uncertain: return .uncertain
        }
    }

    package static func directionalMatch(_ previous: ScrollSignature, _ current: ScrollSignature) -> DirectionalMatch {
        let height = current.rows
        guard height == previous.rows, current.columns == previous.columns else { return .uncertain }

        let sticky = detectStickyMargins(previous, current)
        let activeTop = sticky.top
        let activeBottom = height - sticky.bottom
        let activeHeight = activeBottom - activeTop
        guard activeHeight >= 48 else { return .uncertain }

        let minShift = max(4, activeHeight / 160)
        let maxShift = min(activeHeight * 84 / 100, activeHeight - 40)
        guard maxShift >= minShift else { return .uncertain }

        let activeColumns = detectActiveColumns(previous, current, activeTop: activeTop, activeBottom: activeBottom)
        let coarseStride = max(1, activeColumns.count / 16)
        var coarseColumns: [Int] = []
        coarseColumns.reserveCapacity((activeColumns.count + coarseStride - 1) / coarseStride)
        var colIdx = 0
        while colIdx < activeColumns.count {
            coarseColumns.append(activeColumns[colIdx])
            colIdx += coarseStride
        }

        let currentTexturedRows = (activeTop..<activeBottom).filter { current.texture[$0] >= 12 }

        // Stage 1: Fast 1px-resolution coarse pass guided by known textured rows and active
        // scrolling columns so sparse pages and fixed sidebars don't drop the true shift.
        var coarseCandidates: [Candidate] = []
        coarseCandidates.reserveCapacity((maxShift - minShift + 1) * 2)
        for direction in [1, -1] {
            for magnitude in minShift...maxShift {
                let shift = direction * magnitude
                if let error = score(
                    previous, current, shift: shift,
                    activeTop: activeTop, activeBottom: activeBottom,
                    texturedRows: currentTexturedRows,
                    sampleRows: 32, columns: coarseColumns
                ) {
                    coarseCandidates.append(Candidate(shift: shift, error: error))
                }
            }
        }
        guard !coarseCandidates.isEmpty else { return .uncertain }

        // Stage 2: Refine top candidates (plus ±1px neighbors of top hits) at full active width.
        let sortedCoarse = coarseCandidates.sorted(by: { $0.error < $1.error })
        var candidateShifts: [Int] = []
        var seenShifts = Set<Int>()
        candidateShifts.reserveCapacity(52)
        for (idx, candidate) in sortedCoarse.prefix(36).enumerated() {
            if seenShifts.insert(candidate.shift).inserted {
                candidateShifts.append(candidate.shift)
            }
            if idx < 8 {
                for delta in [-1, 1] {
                    let neighbor = candidate.shift + delta
                    let mag = abs(neighbor)
                    if mag >= minShift, mag <= maxShift, seenShifts.insert(neighbor).inserted {
                        candidateShifts.append(neighbor)
                    }
                }
            }
        }

        let refined = candidateShifts.compactMap { shift -> Candidate? in
            guard let error = score(
                previous, current, shift: shift,
                activeTop: activeTop, activeBottom: activeBottom,
                texturedRows: currentTexturedRows,
                sampleRows: 96, columns: activeColumns
            ) else {
                return nil
            }
            return Candidate(shift: shift, error: error)
        }.sorted { $0.error < $1.error }

        guard let best = refined.first else { return .uncertain }
        let bestOverlap = activeHeight - abs(best.shift)
        let isNarrowOverlap = bestOverlap * 4 < activeHeight
        let maxAllowedError = isNarrowOverlap ? 4.5 : 6.2
        guard best.error <= maxAllowedError else { return .uncertain }
        if let alternative = refined.first(where: { abs($0.shift - best.shift) > 3 }) {
            let requiredMargin = best.error <= 0.6
                ? max(0.45, best.error * 0.55)
                : max(0.75, best.error * 0.30)
            if alternative.error - best.error < requiredMargin {
                return .uncertain
            }
        }
        if best.shift < 0 {
            let shift = -best.shift
            let join = seam(
                current, previous, shift: shift,
                activeTop: activeTop, activeBottom: activeBottom,
                columns: activeColumns
            ).map { Join(shift: shift, seam: $0.start, seamRange: $0.range) }
            return .reverse(join)
        }
        guard let seam = seam(
            previous, current, shift: best.shift,
            activeTop: activeTop, activeBottom: activeBottom,
            columns: activeColumns
        ) else {
            return .uncertain
        }
        return .forward(Join(shift: best.shift, seam: seam.start, seamRange: seam.range))
    }

    /// Excludes textured stationary columns (fixed sidebars, right panels, vertical floating chrome)
    /// so row distances focus on the actually scrolling pane.
    private static func detectActiveColumns(
        _ previous: ScrollSignature, _ current: ScrollSignature,
        activeTop: Int, activeBottom: Int
    ) -> [Int] {
        let cols = current.columns
        let activeHeight = activeBottom - activeTop
        guard cols >= 16, activeHeight >= 32 else { return Array(0..<cols) }

        let rowStep = max(1, activeHeight / 72)
        var sampledRows = 0
        var prevSampledVal = [UInt8](repeating: 0, count: cols)
        var colTextured = [Int](repeating: 0, count: cols)
        var colStationaryTextured = [Int](repeating: 0, count: cols)

        previous.samples.withUnsafeBufferPointer { aBuf in
            current.samples.withUnsafeBufferPointer { bBuf in
                guard let ap = aBuf.baseAddress, let bp = bBuf.baseAddress else { return }
                var firstRow = true
                for y in stride(from: activeTop, to: activeBottom, by: rowStep) {
                    let rowBase = y * cols
                    if firstRow {
                        for x in 0..<cols { prevSampledVal[x] = bp[rowBase &+ x] }
                        firstRow = false
                        continue
                    }
                    sampledRows &+= 1
                    for x in 0..<cols {
                        let av = ap[rowBase &+ x]
                        let bv = bp[rowBase &+ x]
                        let prevV = prevSampledVal[x]
                        prevSampledVal[x] = bv
                        let vGrad = bv >= prevV ? Int(bv - prevV) : Int(prevV - bv)
                        if vGrad >= 10 {
                            colTextured[x] &+= 1
                            let diff = av >= bv ? Int(av - bv) : Int(bv - av)
                            if diff <= 4 {
                                colStationaryTextured[x] &+= 1
                            }
                        }
                    }
                }
            }
        }

        guard sampledRows >= 8 else { return Array(0..<cols) }
        let minTextured = max(4, sampledRows / 12)
        var active: [Int] = []
        active.reserveCapacity(cols)
        for x in 0..<cols {
            let isTexturedSidebar = colTextured[x] >= minTextured
                && colStationaryTextured[x] * 10 >= colTextured[x] * 8
            if !isTexturedSidebar {
                active.append(x)
            }
        }
        return active.count >= max(8, cols / 4) ? active : Array(0..<cols)
    }

    private static func score(
        _ previous: ScrollSignature, _ current: ScrollSignature,
        shift: Int, activeTop: Int, activeBottom: Int,
        texturedRows: [Int],
        sampleRows: Int, columns: [Int]
    ) -> Double? {
        let validLower = max(activeTop, activeTop - shift)
        let validUpper = min(activeBottom, activeBottom - shift)
        let overlap = validUpper - validLower
        guard overlap >= 24 else { return nil }

        let pad = min(overlap / 12, 24)
        let lower = validLower + pad
        let upper = validUpper - pad
        guard upper > lower else { return nil }

        let startIdx = lowerBound(texturedRows, target: lower)
        let endIdx = lowerBound(texturedRows, target: upper)
        let texturedCount = endIdx - startIdx
        let cols = previous.columns
        let colCount = columns.count
        guard colCount > 0 else { return nil }
        let invColCount = 1.0 / Double(colCount)

        return previous.samples.withUnsafeBufferPointer { aBuf in
            current.samples.withUnsafeBufferPointer { bBuf in
                columns.withUnsafeBufferPointer { cBuf -> Double? in
                    guard let ap = aBuf.baseAddress, let bp = bBuf.baseAddress, let cp = cBuf.baseAddress else { return nil }

                    @inline(__always)
                    func dist(_ ay: Int, _ by: Int) -> Double {
                        let aStart = ay * cols
                        let bStart = by * cols
                        var acc = 0
                        for i in 0..<colCount {
                            let x = cp[i]
                            let av = Int(ap[aStart &+ x])
                            let bv = Int(bp[bStart &+ x])
                            acc &+= av >= bv ? av - bv : bv - av
                        }
                        return Double(acc) * invColCount
                    }

                    var total = 0.0
                    var informative = 0
                    var inconsistent = 0

                    if texturedCount >= 3 {
                        let step = max(1, texturedCount / sampleRows)
                        var idx = startIdx
                        while idx < endIdx {
                            let row = texturedRows[idx]
                            let other = row + shift
                            let distance = dist(other, row)
                            // Skip rows that are stationary chrome inside the viewport (e.g., floating pill).
                            if distance > 9.0 && dist(row, row) <= 2.5 {
                                idx += step
                                continue
                            }
                            total += distance < 24.0 ? distance : 24.0
                            informative += 1
                            if distance > 9.0 { inconsistent += 1 }
                            idx += step
                        }
                    } else {
                        let step = max(1, (upper - lower) / sampleRows)
                        for row in stride(from: lower, to: upper, by: step) {
                            let other = row + shift
                            guard max(current.texture[row], previous.texture[other]) >= 12 else { continue }
                            let distance = dist(other, row)
                            if distance > 9.0 && dist(row, row) <= 2.5 {
                                continue
                            }
                            total += distance < 24.0 ? distance : 24.0
                            informative += 1
                            if distance > 9.0 { inconsistent += 1 }
                        }
                    }

                    let minInformative = overlap * 4 < (activeBottom - activeTop) ? 5 : 3
                    guard informative >= minInformative, inconsistent * 10 <= informative * 3 else { return nil }
                    return total / Double(informative)
                }
            }
        }
    }

    private static func lowerBound(_ sorted: [Int], target: Int) -> Int {
        var lo = 0
        var hi = sorted.count
        while lo < hi {
            let mid = (lo + hi) >> 1
            if sorted[mid] < target {
                lo = mid + 1
            } else {
                hi = mid
            }
        }
        return lo
    }

    private static func seam(
        _ previous: ScrollSignature, _ current: ScrollSignature,
        shift: Int, activeTop: Int, activeBottom: Int,
        columns: [Int]
    ) -> (start: Int, range: ClosedRange<Int>)? {
        let validLower = activeTop
        let validUpper = activeBottom - shift
        let overlap = validUpper - validLower
        guard overlap >= 16 else { return nil }

        let pad = min(overlap / 10, 20)
        let lower = max(validLower + 1, validLower + pad)
        let upper = min(validUpper - 1, validUpper - pad)
        guard upper > lower else { return nil }

        let midpoint = (lower + upper) / 2
        var best: (row: Int, cost: Double, moved: Double)?
        for row in lower...upper where current.texture[row] >= 12 {
            let moved = rowDistance(previous, row + shift, current, row, columns: columns)
            let stationary = rowDistance(previous, row, current, row, columns: columns)
            guard moved <= 6.5, stationary - moved >= 2.0 else { continue }
            let cost = Double(abs(row - midpoint)) + moved * 6.0
            if best.map({ cost < $0.cost }) ?? true { best = (row, cost, moved) }
        }

        // Fallback: if no textured row passed the strict stationary contrast check (e.g. clean
        // whitespace divider or repeating subtle layout), pick a near-exact row near midpoint.
        if best == nil {
            for row in lower...upper {
                let moved = rowDistance(previous, row + shift, current, row, columns: columns)
                guard moved <= 4.0 else { continue }
                let cost = Double(abs(row - midpoint)) + moved * 8.0
                if best.map({ cost < $0.cost }) ?? true { best = (row, cost, moved) }
            }
        }
        guard let best else { return nil }

        let rangeLimit = max(6.5, best.moved + 2.5)
        var low = best.row
        var high = best.row
        while low > lower, best.row - low < 48,
              rowDistance(previous, low - 1 + shift, current, low - 1, columns: columns) <= rangeLimit {
            low -= 1
        }
        while high < upper, high - best.row < 48,
              rowDistance(previous, high + 1 + shift, current, high + 1, columns: columns) <= rangeLimit {
            high += 1
        }

        // Prefer placing the final seam on a clean low-texture inter-line whitespace gap within the
        // verified overlap range so text glyphs and thin borders are never sliced in half.
        var preferredRow = best.row
        var preferredScore = Double.greatestFiniteMagnitude
        for row in low...high {
            let moved = rowDistance(previous, row + shift, current, row, columns: columns)
            guard moved <= rangeLimit else { continue }
            let tex = Double(max(current.texture[row], previous.texture[row + shift]))
            let score = tex * 2.5 + moved * 4.0 + Double(abs(row - midpoint)) * 0.35
            if score < preferredScore {
                preferredScore = score
                preferredRow = row
            }
        }
        return (preferredRow, low...high)
    }

    /// Returns true when `current` is at the exact same scroll position (`shift == 0`) as `previous`,
    /// but a localized region finished updating (e.g. a lazy-loaded image replacing a skeleton block).
    public static func isSamePositionRefresh(_ previous: ScrollSignature, _ current: ScrollSignature) -> Bool {
        let rows = current.rows
        guard rows == previous.rows, current.columns == previous.columns, rows >= 64 else { return false }
        let step = max(1, rows / 120)
        var sampled = 0
        var matchedTextured = 0
        var matchedTotal = 0
        var changedRows = 0
        var prevTexSum = 0
        var currTexSum = 0

        for y in stride(from: 0, to: rows, by: step) {
            sampled += 1
            let dist = fullRowDistance(previous, y, current, y)
            let pTex = Int(previous.texture[y])
            let cTex = Int(current.texture[y])
            prevTexSum += pTex
            currTexSum += cTex
            if dist <= 4.0 {
                matchedTotal += 1
                if max(pTex, cTex) >= 14 {
                    matchedTextured += 1
                }
            } else if dist >= 8.0 {
                changedRows += 1
            }
        }
        guard sampled >= 16, matchedTextured >= 4, changedRows >= 2 else { return false }
        // Majority of rows stayed locked at shift == 0, while a localized band changed and texture did not collapse.
        return matchedTotal * 100 >= sampled * 55
            && changedRows * 100 <= sampled * 45
            && currTexSum + sampled * 2 >= prevTexSum
    }

    private static func fullRowDistance(_ a: ScrollSignature, _ ay: Int, _ b: ScrollSignature, _ by: Int) -> Double {
        let cols = a.columns
        let aStart = ay * cols
        let bStart = by * cols
        let sum = a.samples.withUnsafeBufferPointer { aBuf in
            b.samples.withUnsafeBufferPointer { bBuf -> Int in
                guard let ap = aBuf.baseAddress, let bp = bBuf.baseAddress else { return 0 }
                var acc = 0
                for x in 0..<cols {
                    let av = Int(ap[aStart &+ x])
                    let bv = Int(bp[bStart &+ x])
                    acc &+= av >= bv ? av - bv : bv - av
                }
                return acc
            }
        }
        return Double(sum) / Double(max(1, cols))
    }

    private static func rowDistance(
        _ a: ScrollSignature, _ ay: Int, _ b: ScrollSignature, _ by: Int, columns: [Int]
    ) -> Double {
        let cols = a.columns
        let aStart = ay * cols
        let bStart = by * cols
        let count = columns.count
        guard count > 0 else { return 0 }
        let sum = a.samples.withUnsafeBufferPointer { aBuf in
            b.samples.withUnsafeBufferPointer { bBuf in
                columns.withUnsafeBufferPointer { cBuf -> Int in
                    guard let ap = aBuf.baseAddress, let bp = bBuf.baseAddress, let cp = cBuf.baseAddress else { return 0 }
                    var acc = 0
                    for i in 0..<count {
                        let x = cp[i]
                        let av = Int(ap[aStart &+ x])
                        let bv = Int(bp[bStart &+ x])
                        acc &+= av >= bv ? av - bv : bv - av
                    }
                    return acc
                }
            }
        }
        return Double(sum) / Double(count)
    }
}

/// Closed-loop step controller for auto-scrolling capture.
/// Adjusts synthetic pixel scroll distance from the actual stitched shift so
/// different apps (Safari, Electron, Xcode, Feishu) converge to a reliable
/// ~35%–52% viewport advance per step.
public struct ScrollAutoStepController: Sendable, Equatable {
    public private(set) var stepPixels: Double
    public let minStepPixels: Double
    public let maxStepPixels: Double

    public init(viewportPoints: Double) {
        let clampedViewport = max(60, viewportPoints)
        self.minStepPixels = max(16, clampedViewport * 0.08)
        self.maxStepPixels = min(480, max(120, clampedViewport * 0.65))
        self.stepPixels = min(max(clampedViewport * 0.32, self.minStepPixels), min(320, self.maxStepPixels))
    }

    public var currentStep: Int32 {
        Int32(stepPixels.rounded())
    }

    /// Updates `stepPixels` based on the actual stitched pixel advance vs. viewport pixel height.
    public mutating func recordAdvance(actualShiftPixels: Int, viewportPixels: Int) {
        guard actualShiftPixels > 0, viewportPixels > 0 else { return }
        let ratio = Double(actualShiftPixels) / Double(viewportPixels)
        let target = 0.42
        if ratio < 0.24 {
            let factor = min(1.65, target / max(ratio, 0.08))
            stepPixels = min(maxStepPixels, stepPixels * factor)
        } else if ratio > 0.56 {
            let factor = max(0.55, target / ratio)
            stepPixels = max(minStepPixels, stepPixels * factor)
        }
    }
}
