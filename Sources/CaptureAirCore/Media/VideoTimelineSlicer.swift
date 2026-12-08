import Foundation

/// Pure timeline slicer supporting head/tail trim + multiple middle cut-out ranges,
/// plus timestamp remapping for click-driven auto-zoom.
public enum VideoTimelineSlicer {
    public static func keptSegments(
        trimStart: Double,
        trimEnd: Double,
        cutRanges: [VideoCutRange]
    ) -> [ClosedRange<Double>] {
        guard trimEnd > trimStart + 0.05 else { return [] }
        let clampedCuts = cutRanges
            .map { (max(trimStart, $0.startSeconds), min(trimEnd, $0.endSeconds)) }
            .filter { $0.1 - $0.0 >= 0.05 }
            .sorted { $0.0 < $1.0 }

        var mergedCuts: [(Double, Double)] = []
        for cut in clampedCuts {
            if let last = mergedCuts.last, cut.0 <= last.1 + 0.02 {
                mergedCuts[mergedCuts.count - 1].1 = max(last.1, cut.1)
            } else {
                mergedCuts.append(cut)
            }
        }

        var segments: [ClosedRange<Double>] = []
        var cursor = trimStart
        for (cutStart, cutEnd) in mergedCuts {
            if cutStart - cursor >= 0.05 {
                segments.append(cursor...cutStart)
            }
            cursor = max(cursor, cutEnd)
        }
        if trimEnd - cursor >= 0.05 {
            segments.append(cursor...trimEnd)
        }
        return segments
    }

    public static func remapClickEvents(
        _ clicks: [RecordedClickEvent],
        keptSegments: [ClosedRange<Double>]
    ) -> [RecordedClickEvent] {
        var result: [RecordedClickEvent] = []
        var accumulated = 0.0
        for seg in keptSegments {
            for click in clicks where click.isEnabled && click.timestamp >= seg.lowerBound && click.timestamp <= seg.upperBound {
                let mapped = accumulated + (click.timestamp - seg.lowerBound)
                result.append(RecordedClickEvent(
                    id: click.id,
                    timestamp: mapped,
                    normalizedX: click.normalizedX,
                    normalizedY: click.normalizedY,
                    isEnabled: true,
                    customScale: click.customScale,
                    holdDuration: click.holdDuration
                ))
            }
            accumulated += (seg.upperBound - seg.lowerBound)
        }
        return result.sorted { $0.timestamp < $1.timestamp }
    }
}
