import AppKit
import CaptureAirCore

struct WhiteboardAnnotation {
    let tool: WhiteboardTool
    let color: AnnotationColor
    var points: [CGPoint]
    var text = ""

    var layer: AnnotationLayer? {
        guard let first = points.first, let last = points.last else { return nil }
        let shape: AnnotationLayer.Shape
        switch tool {
        case .pen: shape = .brush(points)
        case .highlighter: shape = .highlighter(points)
        case .arrow: shape = .arrow(start: first, tip: last)
        case .rectangle: shape = .rectangle(CGRect(spanning: first, last))
        case .ellipse: shape = .ellipse(CGRect(spanning: first, last))
        case .number: shape = .stepNumber(first)
        case .label: shape = .callout(content: text, origin: last, fontSize: 18)
        case .eraser, .laser: return nil
        }
        return AnnotationLayer(shape: shape, color: color, strokeWidth: 4)
    }

    @MainActor
    func draw(in context: CGContext, number: Int) {
        guard let layer else { return }
        if tool == .label, let anchor = points.first, let origin = points.last {
            let leader = AnnotationLayer(shape: .line(start: anchor, end: CGPoint(x: origin.x + 8, y: origin.y + 10)),
                                         color: color, strokeWidth: 2.5)
            ImageDocument.draw(layer: leader, stepIndex: 0, in: context, sourceImage: nil)
        }
        ImageDocument.draw(layer: layer, stepIndex: number, in: context, sourceImage: nil)
    }

    func hits(_ point: CGPoint) -> Bool {
        guard let layer else { return false }
        let path = CGMutablePath()
        switch layer.shape {
        case .rectangle(let rect): path.addRect(rect)
        case .ellipse(let rect): path.addEllipse(in: rect)
        case .arrow(let start, let tip):
            let angle = atan2(tip.y - start.y, tip.x - start.x)
            let length = min(18, hypot(tip.x - start.x, tip.y - start.y) * 0.48)
            let wings = [-0.55, 0.55].map { offset in
                CGPoint(x: tip.x - length * cos(angle + offset), y: tip.y - length * sin(angle + offset))
            }
            path.addLines(between: [start, tip])
            path.addLines(between: [wings[0], tip, wings[1]])
        case .brush(let points), .highlighter(let points): path.addLines(between: points)
        case .callout:
            if layer.hitTest(point, tolerance: 7) { return true }
            guard let anchor = points.first, let origin = points.last else { return false }
            path.addLines(between: [anchor, CGPoint(x: origin.x + 8, y: origin.y + 10)])
        default:
            return layer.hitTest(point, tolerance: 7)
        }
        return path.copy(strokingWithWidth: tool == .highlighter ? 32 : 20, lineCap: .round,
                         lineJoin: .round, miterLimit: 1).contains(point)
    }
}
