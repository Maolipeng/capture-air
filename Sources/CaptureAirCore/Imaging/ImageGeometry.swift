import CoreGraphics
import Foundation

public extension CGRect {
    init(spanning first: CGPoint, _ second: CGPoint) {
        self.init(
            x: min(first.x, second.x),
            y: min(first.y, second.y),
            width: abs(first.x - second.x),
            height: abs(first.y - second.y)
        )
    }

    func clampedPoint(_ point: CGPoint) -> CGPoint {
        CGPoint(
            x: min(max(minX, point.x), maxX),
            y: min(max(minY, point.y), maxY)
        )
    }
}

public enum PreviewZoomMode: Equatable, Sendable {
    case fitWindow
    case fitWidth
    case custom(Double)
}

public enum PreviewZoomCalculator {
    public static let minZoom: Double = 0.10
    public static let maxZoom: Double = 4.0
    public static let defaultMargin: CGFloat = 32

    public static func clamp(_ zoom: Double) -> Double {
        min(max(zoom, minZoom), maxZoom)
    }

    /// Selects the ideal initial preview mode:
    /// - Very tall scrolling captures default to `.fitWidth` so text remains crisp with zero horizontal overflow.
    /// - Regular screenshots & moderately tall captures default to `.fitWindow` so the entire frame is visible at once.
    public static func recommendedInitialMode(
        imagePixelSize: CGSize,
        sourceScale: CGFloat,
        viewportSize: CGSize,
        margin: CGFloat = defaultMargin
    ) -> PreviewZoomMode {
        let scale = max(1, sourceScale)
        let logicalW = max(1, imagePixelSize.width / scale)
        let logicalH = max(1, imagePixelSize.height / scale)
        let availH = max(80, viewportSize.height - margin * 2)
        let aspect = logicalH / logicalW
        let fitH = Double(availH / logicalH)
        if aspect >= 1.65 && fitH < 0.48 {
            return .fitWidth
        }
        return .fitWindow
    }

    /// Computes the effective zoom factor (1.0 == Retina 1:1 logical size) for a given mode and viewport.
    public static func resolvedZoom(
        mode: PreviewZoomMode,
        imagePixelSize: CGSize,
        sourceScale: CGFloat,
        viewportSize: CGSize,
        margin: CGFloat = defaultMargin
    ) -> Double {
        let scale = max(1, sourceScale)
        let logicalW = max(1, imagePixelSize.width / scale)
        let logicalH = max(1, imagePixelSize.height / scale)
        let availW = max(80, viewportSize.width - margin * 2)
        let availH = max(80, viewportSize.height - margin * 2)

        switch mode {
        case .fitWindow:
            let fit = min(Double(availW / logicalW), Double(availH / logicalH), 1.0)
            return clamp(fit)
        case .fitWidth:
            let fit = min(Double(availW / logicalW), 1.0)
            return clamp(fit)
        case .custom(let value):
            return clamp(value)
        }
    }

    /// Discrete step zoom in/out aligned to clean perceptual stops.
    public static let zoomStops: [Double] = [0.10, 0.15, 0.25, 0.33, 0.50, 0.67, 0.75, 1.0, 1.25, 1.5, 2.0, 3.0, 4.0]

    public static func steppedZoom(from current: Double, zoomingIn: Bool) -> Double {
        if zoomingIn {
            return zoomStops.first(where: { $0 > current + 0.015 }) ?? maxZoom
        } else {
            return zoomStops.last(where: { $0 < current - 0.015 }) ?? minZoom
        }
    }
}
