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

    /// Snap each axis only to a nearby window edge that spans the pointer on the other axis.
    package static func snappedEndpoint(_ point: CGPoint, edges: [CGRect], tolerance: CGFloat = 6) -> CGPoint {
        let xCandidates = edges.filter { point.y >= $0.minY - tolerance && point.y <= $0.maxY + tolerance }
            .flatMap { [$0.minX, $0.maxX] }
        let yCandidates = edges.filter { point.x >= $0.minX - tolerance && point.x <= $0.maxX + tolerance }
            .flatMap { [$0.minY, $0.maxY] }
        return CGPoint(x: nearestEdge(to: point.x, in: xCandidates, tolerance: tolerance),
                       y: nearestEdge(to: point.y, in: yCandidates, tolerance: tolerance))
    }

    private static func nearestEdge(to coordinate: CGFloat, in candidates: [CGFloat], tolerance: CGFloat) -> CGFloat {
        guard let nearest = candidates.min(by: { abs($0 - coordinate) < abs($1 - coordinate) }),
              abs(nearest - coordinate) <= tolerance else { return coordinate }
        return nearest
    }

    package static func draggedRect(from anchor: CGPoint, to point: CGPoint, in bounds: CGRect, aspect: CGFloat?) -> CGRect {
        let anchor = bounds.clampedPoint(anchor)
        let end = bounds.clampedPoint(point)
        guard let aspect else { return CGRect(spanning: anchor, end) }
        let right = end.x >= anchor.x
        let down = end.y >= anchor.y
        let availableWidth = right ? bounds.maxX - anchor.x : anchor.x - bounds.minX
        let availableHeight = down ? bounds.maxY - anchor.y : anchor.y - bounds.minY
        let w = min(max(abs(end.x - anchor.x), abs(end.y - anchor.y) * aspect),
                    availableWidth, availableHeight * aspect)
        return CGRect(spanning: anchor, CGPoint(x: anchor.x + (right ? w : -w),
                                                 y: anchor.y + (down ? w : -w) / aspect))
    }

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

    package func resized(_ orig: CGRect, handle: HandleKind, to point: CGPoint, aspect: CGFloat? = nil) -> CGRect {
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
        let proposed = CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
        guard let aspect else { return proposed.intersection(sourceViewRect) }
        switch handle {
        case .topLeft, .topRight, .bottomLeft, .bottomRight:
            let right = handle == .topRight || handle == .bottomRight
            let bottom = handle == .bottomLeft || handle == .bottomRight
            let anchor = CGPoint(x: right ? orig.minX : orig.maxX, y: bottom ? orig.minY : orig.maxY)
            let moving = CGPoint(x: right ? maxX : minX, y: bottom ? maxY : minY)
            return Self.draggedRect(from: anchor, to: moving, in: sourceViewRect, aspect: aspect)
        case .left, .right:
            let availableHeight = 2 * min(orig.midY - sourceViewRect.minY, sourceViewRect.maxY - orig.midY)
            let availableWidth = handle == .left ? orig.maxX - sourceViewRect.minX : sourceViewRect.maxX - orig.minX
            let width = min(proposed.width, availableWidth, availableHeight * aspect)
            let height = width / aspect
            return CGRect(x: handle == .left ? orig.maxX - width : orig.minX,
                          y: orig.midY - height / 2, width: width, height: height)
        case .top, .bottom:
            let availableWidth = 2 * min(orig.midX - sourceViewRect.minX, sourceViewRect.maxX - orig.midX)
            let availableHeight = handle == .top ? orig.maxY - sourceViewRect.minY : sourceViewRect.maxY - orig.minY
            let height = min(proposed.height, availableHeight, availableWidth / aspect)
            let width = height * aspect
            return CGRect(x: orig.midX - width / 2, y: handle == .top ? orig.maxY - height : orig.minY,
                          width: width, height: height)
        }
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
