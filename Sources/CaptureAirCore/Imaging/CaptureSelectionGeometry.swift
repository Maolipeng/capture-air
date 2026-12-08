import CoreGraphics

/// Converts between top-left-origin view points and source pixels and constrains capture selections.
package struct CaptureSelectionGeometry {
    private let sourceViewRect: CGRect
    private let imageBounds: CGRect

    package init(sourceViewRect: CGRect, imageBounds: CGRect) {
        self.sourceViewRect = sourceViewRect
        self.imageBounds = imageBounds
    }

    package enum HandleKind: CaseIterable {
        case topLeft, top, topRight, right, bottomRight, bottom, bottomLeft, left
    }

    package var scaleX: CGFloat { imageBounds.width / max(1, sourceViewRect.width) }
    package var scaleY: CGFloat { imageBounds.height / max(1, sourceViewRect.height) }

    package func toPixel(_ viewPoint: CGPoint) -> CGPoint {
        CGPoint(
            x: (viewPoint.x - sourceViewRect.minX) * scaleX,
            y: (viewPoint.y - sourceViewRect.minY) * scaleY
        )
    }

    package func toPixel(_ viewRect: CGRect) -> CGRect {
        let bounded = viewRect.intersection(sourceViewRect)
        guard !bounded.isEmpty else { return .zero }
        let full = imageBounds
        return CGRect(
            x: (bounded.minX - sourceViewRect.minX) * scaleX,
            y: (bounded.minY - sourceViewRect.minY) * scaleY,
            width: bounded.width * scaleX,
            height: bounded.height * scaleY
        ).integral.intersection(full)
    }

    package func toView(_ pixelRect: CGRect) -> CGRect {
        CGRect(
            x: sourceViewRect.minX + pixelRect.minX / scaleX,
            y: sourceViewRect.minY + pixelRect.minY / scaleY,
            width: pixelRect.width / scaleX,
            height: pixelRect.height / scaleY
        )
    }

    package func moved(_ rect: CGRect, dx: CGFloat, dy: CGFloat) -> CGRect {
        CGRect(
            x: min(max(sourceViewRect.minX, rect.minX + dx), sourceViewRect.maxX - rect.width),
            y: min(max(sourceViewRect.minY, rect.minY + dy), sourceViewRect.maxY - rect.height),
            width: rect.width, height: rect.height
        )
    }

    package func resized(_ orig: CGRect, handle: HandleKind, to point: CGPoint) -> CGRect {
        let minSide: CGFloat = 8
        var minX = orig.minX, maxX = orig.maxX, minY = orig.minY, maxY = orig.maxY
        switch handle {
        case .topLeft:     minX = min(point.x, maxX - minSide); minY = min(point.y, maxY - minSide)
        case .top:         minY = min(point.y, maxY - minSide)
        case .topRight:    maxX = max(point.x, minX + minSide); minY = min(point.y, maxY - minSide)
        case .right:       maxX = max(point.x, minX + minSide)
        case .bottomRight: maxX = max(point.x, minX + minSide); maxY = max(point.y, minY + minSide)
        case .bottom:      maxY = max(point.y, minY + minSide)
        case .bottomLeft:  minX = min(point.x, maxX - minSide); maxY = max(point.y, minY + minSide)
        case .left:        minX = min(point.x, maxX - minSide)
        }
        return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY).intersection(sourceViewRect)
    }

    package func handlePoints(of rect: CGRect) -> [(HandleKind, CGPoint)] {
        [
            (.topLeft, CGPoint(x: rect.minX, y: rect.minY)),
            (.top, CGPoint(x: rect.midX, y: rect.minY)),
            (.topRight, CGPoint(x: rect.maxX, y: rect.minY)),
            (.right, CGPoint(x: rect.maxX, y: rect.midY)),
            (.bottomRight, CGPoint(x: rect.maxX, y: rect.maxY)),
            (.bottom, CGPoint(x: rect.midX, y: rect.maxY)),
            (.bottomLeft, CGPoint(x: rect.minX, y: rect.maxY)),
            (.left, CGPoint(x: rect.minX, y: rect.midY))
        ]
    }
}
