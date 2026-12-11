import AppKit

/// Draws glass controls over a canvas in view points. The canvas keeps ownership of hit testing.
@MainActor
enum AirSelectionChrome {
    struct EdgeHighlight: Equatable {
        let center: CGPoint
        let opacity: CGFloat
        let dragging: Bool

        var radius: CGFloat { dragging ? 78 : 54 }

        var bounds: CGRect {
            let padding = radius + 2
            return CGRect(x: center.x - padding, y: center.y - padding,
                          width: padding * 2, height: padding * 2)
        }
    }

    private static let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
    private static let neutralRim = gradient([
        CGColor(gray: 1, alpha: 0.76),
        CGColor(gray: 0.91, alpha: 0.57),
        CGColor(gray: 1, alpha: 0.69)
    ])
    private static let cornerLight = gradient([
        CGColor(gray: 1, alpha: 0.68), CGColor(gray: 1, alpha: 0)
    ])
    private static let hoverLight = gradient([
        CGColor(gray: 1, alpha: 0.97), CGColor(gray: 1, alpha: 0)
    ])
    private static let dragLight = gradient([
        CGColor(srgbRed: 0.83, green: 0.96, blue: 0.99, alpha: 1),
        CGColor(srgbRed: 0.68, green: 0.88, blue: 0.93, alpha: 0)
    ])
    private static let handleFace = gradient([
        CGColor(gray: 1, alpha: 0.89),
        CGColor(gray: 0.78, alpha: 0.39),
        CGColor(gray: 0.18, alpha: 0.54),
        CGColor(gray: 0.85, alpha: 0.78)
    ])
    private static let activeHandleFace = gradient([
        CGColor(gray: 1, alpha: 1),
        CGColor(srgbRed: 0.73, green: 0.93, blue: 0.96, alpha: 0.81),
        CGColor(srgbRed: 0.28, green: 0.48, blue: 0.53, alpha: 0.65),
        CGColor(gray: 1, alpha: 0.91)
    ])

    static func highlight(near point: CGPoint?, on rect: CGRect, dragging: Bool = false) -> EdgeHighlight? {
        let trackingDistance: CGFloat = 22
        guard let point, !rect.isEmpty,
              dragging || rect.insetBy(dx: -trackingDistance, dy: -trackingDistance).contains(point) else { return nil }

        let x = min(rect.maxX, max(rect.minX, point.x))
        let y = min(rect.maxY, max(rect.minY, point.y))
        let edges = [
            CGPoint(x: x, y: rect.minY), CGPoint(x: x, y: rect.maxY),
            CGPoint(x: rect.minX, y: y), CGPoint(x: rect.maxX, y: y)
        ]
        guard let center = edges.min(by: {
            hypot($0.x - point.x, $0.y - point.y) < hypot($1.x - point.x, $1.y - point.y)
        }) else { return nil }
        let remaining = 1 - hypot(center.x - point.x, center.y - point.y) / trackingDistance
        guard dragging || remaining > 0 else { return nil }
        return EdgeHighlight(center: center, opacity: dragging ? 1 : remaining * (2 - remaining), dragging: dragging)
    }

    static func invalidateHover(on rect: CGRect, in view: NSView, from previous: CGPoint?, to current: CGPoint?) {
        let before = highlight(near: previous, on: rect)
        let after = highlight(near: current, on: rect)
        guard before != after else { return }
        if let before { view.setNeedsDisplay(before.bounds) }
        if let after { view.setNeedsDisplay(after.bounds) }
    }

    static func drawOutline(
        _ rect: CGRect, in context: CGContext, dashed: Bool = false, highlight: EdgeHighlight? = nil,
        isFlipped: Bool = true
    ) {
        guard !rect.isEmpty else { return }
        context.saveGState()
        defer { context.restoreGState() }

        let path = CGPath(rect: rect, transform: nil)
        let rim = dashed ? path.copy(dashingWithPhase: 0, lengths: [4, 3]) : path
        context.addPath(rim)
        context.setStrokeColor(CGColor(gray: 0.02, alpha: 0.70))
        context.setLineWidth(3)
        context.strokePath()

        context.saveGState()
        context.addPath(rim)
        context.setLineWidth(1.15)
        context.replacePathWithStrokedPath()
        context.clip()
        context.drawLinearGradient(
            neutralRim,
            start: CGPoint(x: rect.minX, y: isFlipped ? rect.minY : rect.maxY),
            end: CGPoint(x: rect.maxX, y: isFlipped ? rect.maxY : rect.minY),
            options: [.drawsBeforeStartLocation, .drawsAfterEndLocation]
        )
        context.restoreGState()

        context.addPath(rim)
        context.setLineWidth(highlight?.dragging == true ? 2.15 : 1.65)
        context.replacePathWithStrokedPath()
        context.clip()
        let cornerRadius = min(21, min(rect.width, rect.height) / 3)
        for x in [rect.minX, rect.maxX] {
            for y in [rect.minY, rect.maxY] {
                drawLight(cornerLight, at: CGPoint(x: x, y: y), radius: cornerRadius, in: context)
            }
        }
        if let highlight {
            context.setAlpha(highlight.opacity)
            drawLight(highlight.dragging ? dragLight : hoverLight, at: highlight.center,
                      radius: highlight.radius, in: context)
        }
    }

    static func drawHandle(at center: CGPoint, in context: CGContext, active: Bool = false) {
        let diameter: CGFloat = active ? 10 : 8
        let rect = CGRect(x: center.x - diameter / 2, y: center.y - diameter / 2,
                          width: diameter, height: diameter)
        context.saveGState()
        context.setShadow(offset: CGSize(width: 0, height: active ? 2 : 1), blur: active ? 3 : 2,
                          color: CGColor(gray: 0, alpha: 0.62))
        context.setStrokeColor(CGColor(gray: 0.05, alpha: 0.81))
        context.setLineWidth(1.75)
        context.strokeEllipse(in: rect)
        context.restoreGState()

        context.saveGState()
        context.addEllipse(in: rect)
        context.clip()
        context.drawLinearGradient(
            active ? activeHandleFace : handleFace,
            start: CGPoint(x: rect.minX, y: rect.minY),
            end: CGPoint(x: rect.maxX, y: rect.maxY), options: []
        )
        let glint = CGRect(x: rect.minX + diameter * 0.20, y: rect.minY + diameter * 0.19,
                           width: diameter * 0.37, height: diameter * 0.19)
        context.setFillColor(CGColor(gray: 1, alpha: active ? 0.96 : 0.78))
        context.fillEllipse(in: glint)
        context.restoreGState()
    }

    private static func drawLight(_ gradient: CGGradient, at point: CGPoint, radius: CGFloat, in context: CGContext) {
        context.drawRadialGradient(gradient, startCenter: point, startRadius: 0,
                                   endCenter: point, endRadius: radius, options: [])
    }

    private static func gradient(_ colors: [CGColor]) -> CGGradient {
        CGGradient(colorsSpace: colorSpace, colors: colors as CFArray, locations: nil)!
    }
}
