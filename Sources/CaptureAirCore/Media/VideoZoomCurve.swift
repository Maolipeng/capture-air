import CoreGraphics
import Foundation

/// Smooth ease-in-out auto-zoom camera curve evaluated per video frame around recorded click points.
public enum VideoZoomCurve {
    public struct Sample: Equatable, Sendable {
        public let scale: CGFloat
        /// Normalized 0...1 focus center (top-left origin).
        public let centerX: CGFloat
        public let centerY: CGFloat
    }

    private static func easeInOut(_ t: Double) -> Double {
        let x = min(max(t, 0), 1)
        return x < 0.5 ? 4 * x * x * x : 1 - pow(-2 * x + 2, 3) / 2
    }

    public static func evaluate(
        at time: Double,
        clicks: [RecordedClickEvent],
        maxScale: CGFloat = 1.65
    ) -> Sample {
        Prepared(clicks: clicks).evaluate(at: time, maxScale: maxScale)
    }

    private static let zoomOut = 0.45

    struct Prepared: Sendable {
        private let clicks: [RecordedClickEvent]
        private let longestInfluence: Double

        init(clicks: [RecordedClickEvent]) {
            self.clicks = clicks.filter(\.isEnabled).sorted { $0.timestamp < $1.timestamp }
            longestInfluence = (self.clicks.map { max(0.3, $0.holdDuration) }.max() ?? 0) + VideoZoomCurve.zoomOut
        }

        var isEmpty: Bool { clicks.isEmpty }

        func evaluate(at time: Double, maxScale: CGFloat) -> Sample {
            var low = 0
            var high = clicks.count
            while low < high {
                let mid = low + (high - low) / 2
                if time - clicks[mid].timestamp > longestInfluence {
                    low = mid + 1
                } else {
                    high = mid
                }
            }
            return VideoZoomCurve.evaluate(at: time, nearbyClicks: clicks[low...], maxScale: maxScale)
        }
    }

    private static func evaluate(
        at time: Double, nearbyClicks: ArraySlice<RecordedClickEvent>, maxScale: CGFloat
    ) -> Sample {
        guard !nearbyClicks.isEmpty, maxScale > 1.02 else {
            return Sample(scale: 1.0, centerX: 0.5, centerY: 0.5)
        }
        let zoomIn = 0.35

        // Find active click window (either inside a click window or smoothly gliding between adjacent clicks)
        var bestWeight: Double = 0
        var weightedX: Double = 0
        var weightedY: Double = 0
        var weightedTargetScale: Double = 0
        var weightSum: Double = 0

        for click in nearbyClicks {
            let hold = max(0.3, click.holdDuration)
            let dt = time - click.timestamp
            if dt < -0.10 { break }
            let w: Double
            if dt > hold + zoomOut {
                w = 0
            } else if dt < zoomIn - 0.10 {
                w = easeInOut((dt + 0.10) / zoomIn)
            } else if dt <= hold {
                w = 1.0
            } else {
                w = 1.0 - easeInOut((dt - hold) / zoomOut)
            }
            if w > 0.001 {
                bestWeight = max(bestWeight, w)
                weightedX += Double(click.normalizedX) * w
                weightedY += Double(click.normalizedY) * w
                weightedTargetScale += Double(click.customScale ?? maxScale) * w
                weightSum += w
            }
        }

        guard bestWeight > 0.001, weightSum > 0 else {
            return Sample(scale: 1.0, centerX: 0.5, centerY: 0.5)
        }
        let cx = CGFloat(weightedX / weightSum)
        let cy = CGFloat(weightedY / weightSum)
        let targetScale = CGFloat(weightedTargetScale / weightSum)
        let scale = 1.0 + (targetScale - 1.0) * CGFloat(bestWeight)
        return Sample(scale: scale, centerX: cx, centerY: cy)
    }
}
