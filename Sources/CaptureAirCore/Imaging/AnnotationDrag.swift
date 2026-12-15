import CoreGraphics

package enum AnnotationDrag {
    package static func shape(
        for tool: AnnotationTool, startPixel: CGPoint, endPixel: CGPoint,
        points: [CGPoint], shiftHeld: Bool, sourceScale: CGFloat
    ) -> AnnotationLayer.Shape? {
        let rectPixel: CGRect = {
            if shiftHeld && (tool == .rectangle || tool == .ellipse) {
                let dx = endPixel.x - startPixel.x
                let dy = endPixel.y - startPixel.y
                let side = max(abs(dx), abs(dy))
                let target = CGPoint(x: startPixel.x + (dx >= 0 ? side : -side), y: startPixel.y + (dy >= 0 ? side : -side))
                return CGRect(spanning: startPixel, target)
            }
            return CGRect(spanning: startPixel, endPixel)
        }()
        let snappedEnd: CGPoint = {
            guard shiftHeld && (tool == .line || tool == .arrow) else { return endPixel }
            let dx = endPixel.x - startPixel.x
            let dy = endPixel.y - startPixel.y
            let dist = hypot(dx, dy)
            let angle = (atan2(dy, dx) / (.pi / 4)).rounded() * (.pi / 4)
            return CGPoint(x: startPixel.x + cos(angle) * dist, y: startPixel.y + sin(angle) * dist)
        }()
        let shape: AnnotationLayer.Shape?
        switch tool {
        case .arrow:
            shape = hypot(snappedEnd.x - startPixel.x, snappedEnd.y - startPixel.y) >= 6 ? .arrow(start: startPixel, tip: snappedEnd) : nil
        case .line:
            shape = hypot(snappedEnd.x - startPixel.x, snappedEnd.y - startPixel.y) >= 6 ? .line(start: startPixel, end: snappedEnd) : nil
        case .rectangle:
            shape = rectPixel.width >= 4 && rectPixel.height >= 4 ? .rectangle(rectPixel) : nil
        case .ellipse:
            shape = rectPixel.width >= 4 && rectPixel.height >= 4 ? .ellipse(rectPixel) : nil
        case .spotlight:
            shape = rectPixel.width >= 8 && rectPixel.height >= 8 ? .spotlight(rectPixel) : nil
        case .loupe:
            let radius = hypot(endPixel.x - startPixel.x, endPixel.y - startPixel.y)
            shape = radius >= 18 * sourceScale
                ? .loupe(center: startPixel, radius: radius, magnification: 2.0) : nil
        case .solidRedact:
            shape = rectPixel.width >= 4 && rectPixel.height >= 4 ? .solidRedact(rectPixel) : nil
        case .backgroundErase:
            shape = rectPixel.width >= 4 && rectPixel.height >= 4 ? .backgroundErase(rectPixel) : nil
        case .blur:
            shape = rectPixel.width >= 4 && rectPixel.height >= 4
                ? .blur(rect: rectPixel, radius: max(10, 9 * sourceScale)) : nil
        case .mosaic:
            shape = rectPixel.width >= 4 && rectPixel.height >= 4
                ? .mosaic(rect: rectPixel, blockSize: max(12, 11 * sourceScale)) : nil
        case .brush:
            shape = points.count >= 2 ? .brush(points) : nil
        case .highlighter:
            shape = points.count >= 2 ? .highlighter(points) : nil
        case .move, .text, .callout, .stepNumber, .stamp:
            shape = nil
        }
        return shape
    }
}
