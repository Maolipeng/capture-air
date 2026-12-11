import AppKit

/// Draws glass controls over a canvas in view points. The canvas keeps ownership of hit testing.
@MainActor
enum AirSelectionChrome {
    private static let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
    private static let neutralRim = gradient([
        CGColor(gray: 1, alpha: 0.96),
        CGColor(gray: 0.91, alpha: 0.62),
        CGColor(gray: 1, alpha: 0.84)
    ])
    private static let activeRim = gradient([
        CGColor(gray: 1, alpha: 1),
        CGColor(srgbRed: 0.74, green: 0.92, blue: 0.96, alpha: 0.88),
        CGColor(gray: 1, alpha: 0.76)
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

    static func drawOutline(
        _ rect: CGRect, in context: CGContext, dashed: Bool = false, active: Bool = false,
        isFlipped: Bool = true
    ) {
        guard !rect.isEmpty else { return }
        context.saveGState()
        defer { context.restoreGState() }

        let path = CGPath(rect: rect, transform: nil)
        let rim = dashed ? path.copy(dashingWithPhase: 0, lengths: [4, 3]) : path
        context.addPath(rim)
        context.setStrokeColor(CGColor(gray: 0.02, alpha: 0.70))
        context.setLineWidth(active ? 3.5 : 3)
        context.strokePath()

        context.addPath(rim)
        context.setLineWidth(active ? 1.65 : 1.15)
        context.replacePathWithStrokedPath()
        context.clip()
        context.drawLinearGradient(
            active ? activeRim : neutralRim,
            start: CGPoint(x: rect.minX, y: isFlipped ? rect.minY : rect.maxY),
            end: CGPoint(x: rect.maxX, y: isFlipped ? rect.maxY : rect.minY),
            options: [.drawsBeforeStartLocation, .drawsAfterEndLocation]
        )
    }

    static func drawHandle(at center: CGPoint, in context: CGContext, active: Bool = false) {
        let diameter: CGFloat = active ? 10 : 8
        let rect = CGRect(x: center.x - diameter / 2, y: center.y - diameter / 2,
                          width: diameter, height: diameter)
        context.saveGState()
        context.setShadow(offset: CGSize(width: 0, height: 1), blur: 2,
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

    private static func gradient(_ colors: [CGColor]) -> CGGradient {
        CGGradient(colorsSpace: colorSpace, colors: colors as CFArray, locations: nil)!
    }
}
