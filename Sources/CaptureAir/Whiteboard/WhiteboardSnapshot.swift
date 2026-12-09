import AppKit
import CaptureAirCore

@MainActor
enum WhiteboardSnapshot {
    static func drawAnnotations(_ strokes: [WhiteboardAnnotation], in context: CGContext) {
        var number = 0
        for stroke in strokes {
            if stroke.tool == .number { number += 1 }
            stroke.draw(in: context, number: number)
        }
    }

    static func composite(base: CGImage, strokes: [WhiteboardAnnotation], viewSize: CGSize) -> CGImage? {
        let cs = ImageDocument.compatibleColorSpace(for: base)
        guard let ctx = ImageDocument.bitmap(width: base.width, height: base.height, colorSpace: cs) else { return nil }
        ctx.draw(base, in: CGRect(x: 0, y: 0, width: base.width, height: base.height))
        let sx = CGFloat(base.width) / max(1, viewSize.width)
        let sy = CGFloat(base.height) / max(1, viewSize.height)
        ctx.translateBy(x: 0, y: CGFloat(base.height))
        ctx.scaleBy(x: sx, y: -sy)
        drawAnnotations(strokes, in: ctx)
        return ctx.makeImage()
    }
}
