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
            let dist = rowDistance(previous, y, current, y)
            if dist <= 2 {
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
            let dist = rowDistance(previous, y, current, y)
            if dist <= 2 {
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
        let maxShift = min(activeHeight * 76 / 100, activeHeight - 36)
        guard maxShift >= minShift else { return .uncertain }

        // Stage 1: Fast 1px-resolution coarse pass using sparse rows & columns so sharp
        // 1px lines/code never fall between stride steps.
        let coarseColumnStride = max(2, current.columns / 10)
        var coarseCandidates: [Candidate] = []
        coarseCandidates.reserveCapacity((maxShift - minShift + 1) * 2)
        for direction in [1, -1] {
            for magnitude in minShift...maxShift {
                let shift = direction * magnitude
                if let error = score(previous, current, shift: shift, activeTop: activeTop,
                                     activeBottom: activeBottom, sampleRows: 18, columnStride: coarseColumnStride) {
                    coarseCandidates.append(Candidate(shift: shift, error: error))
                }
            }
        }
        guard !coarseCandidates.isEmpty else { return .uncertain }

        // Stage 2: Refine top candidates at full column width and dense row sampling.
        let refined = coarseCandidates.sorted(by: { $0.error < $1.error }).prefix(28).compactMap { candidate -> Candidate? in
            guard let error = score(previous, current, shift: candidate.shift, activeTop: activeTop,
                                    activeBottom: activeBottom, sampleRows: 80, columnStride: 1) else {
                return nil
            }
            return Candidate(shift: candidate.shift, error: error)
        }.sorted { $0.error < $1.error }

        guard let best = refined.first, best.error <= 6.2 else { return .uncertain }
        if let alternative = refined.first(where: { abs($0.shift - best.shift) > 3 }),
           alternative.error - best.error < max(0.65, best.error * 0.30) {
            return .uncertain
        }
        if best.shift < 0 {
            let shift = -best.shift
            let join = seam(current, previous, shift: shift, activeTop: activeTop, activeBottom: activeBottom)
                .map { Join(shift: shift, seam: $0.start, seamRange: $0.range) }
            return .reverse(join)
        }
        guard let seam = seam(previous, current, shift: best.shift, activeTop: activeTop, activeBottom: activeBottom) else {
            return .uncertain
        }
        return .forward(Join(shift: best.shift, seam: seam.start, seamRange: seam.range))
    }

    private static func score(
        _ previous: ScrollSignature, _ current: ScrollSignature,
        shift: Int, activeTop: Int, activeBottom: Int,
        sampleRows: Int, columnStride: Int
    ) -> Double? {
        let validLower = max(activeTop, activeTop - shift)
        let validUpper = min(activeBottom, activeBottom - shift)
        let overlap = validUpper - validLower
        guard overlap >= 24 else { return nil }

        let pad = overlap / 10
        let lower = validLower + pad
        let upper = validUpper - pad
        guard upper > lower else { return nil }

        let step = max(1, (upper - lower) / sampleRows)
        var total = 0
        var informative = 0
        var inconsistent = 0

        for row in stride(from: lower, to: upper, by: step) {
            let other = row + shift
            guard max(current.texture[row], previous.texture[other]) >= 16 else { continue }
            let distance = rowDistance(previous, other, current, row, strideBy: columnStride)
            // Skip rows that are completely stationary chrome inside the viewport (e.g., floating pill).
            if distance > 9 && rowDistance(previous, row, current, row, strideBy: columnStride) <= 1 {
                continue
            }
            total += min(distance, 24)
            informative += 1
            if distance > 9 { inconsistent += 1 }
        }

        guard informative >= 3, inconsistent * 4 <= informative else { return nil }
        return Double(total) / Double(informative)
    }

    private static func seam(
        _ previous: ScrollSignature, _ current: ScrollSignature,
        shift: Int, activeTop: Int, activeBottom: Int
    ) -> (start: Int, range: ClosedRange<Int>)? {
        let validLower = activeTop
        let validUpper = activeBottom - shift
        let overlap = validUpper - validLower
        guard overlap >= 16 else { return nil }

        let lower = max(validLower + 1, validLower + overlap / 8)
        let upper = min(validUpper - 1, validUpper - overlap / 8)
        guard upper > lower else { return nil }

        let midpoint = (lower + upper) / 2
        var best: (row: Int, cost: Int)?
        for row in lower...upper where current.texture[row] >= 16 {
            let moved = rowDistance(previous, row + shift, current, row)
            let stationary = rowDistance(previous, row, current, row)
            guard moved <= 6, stationary - moved >= 2 else { continue }
            let cost = abs(row - midpoint) + moved * 6
            if best.map({ cost < $0.cost }) ?? true { best = (row, cost) }
        }
        guard let best else { return nil }

        var low = best.row
        var high = best.row
        while low > lower, best.row - low < 48, rowDistance(previous, low - 1 + shift, current, low - 1) <= 6 {
            low -= 1
        }
        while high < upper, high - best.row < 48, rowDistance(previous, high + 1 + shift, current, high + 1) <= 6 {
            high += 1
        }
        return (best.row, low...high)
    }

    private static func rowDistance(
        _ a: ScrollSignature, _ ay: Int, _ b: ScrollSignature, _ by: Int, strideBy: Int = 1
    ) -> Int {
        let cols = a.columns
        let aStart = ay * cols
        let bStart = by * cols
        let sum = a.samples.withUnsafeBufferPointer { aBuf in
            b.samples.withUnsafeBufferPointer { bBuf -> Int in
                guard let ap = aBuf.baseAddress, let bp = bBuf.baseAddress else { return 0 }
                var acc = 0
                var x = 0
                while x < cols {
                    let av = Int(ap[aStart &+ x])
                    let bv = Int(bp[bStart &+ x])
                    acc &+= (av >= bv ? av - bv : bv - av)
                    x &+= strideBy
                }
                return acc
            }
        }
        return sum / ((cols + strideBy - 1) / strideBy)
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
