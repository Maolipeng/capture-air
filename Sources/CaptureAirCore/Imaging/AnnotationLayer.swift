import AppKit

/// Serializable annotation layer stored in source-image pixel coordinates (top-left origin).
public struct AnnotationLayer: Identifiable, Codable, Equatable, Sendable {
    public enum Shape: Codable, Equatable, Sendable {
        case arrow(start: CGPoint, tip: CGPoint)
        case line(start: CGPoint, end: CGPoint)
        case rectangle(CGRect)
        case ellipse(CGRect)
        case brush([CGPoint])
        case highlighter([CGPoint])
        case spotlight(CGRect)
        case loupe(center: CGPoint, radius: CGFloat, magnification: CGFloat)
        case stepNumber(CGPoint)
        case stamp(kind: StampKind, center: CGPoint)
        case solidRedact(CGRect)
        case backgroundErase(CGRect)
        case blur(rect: CGRect, radius: CGFloat)
        case mosaic(rect: CGRect, blockSize: CGFloat)
        case text(content: String, origin: CGPoint, fontSize: CGFloat)
        case callout(content: String, origin: CGPoint, fontSize: CGFloat)
    }

    public let id: UUID
    /// Flat group membership survives draft encoding and does not change stacking order.
    public var groupID: UUID?
    public var shape: Shape
    public var color: AnnotationColor
    public var strokeWidth: CGFloat

    public init(
        id: UUID = UUID(),
        shape: Shape,
        color: AnnotationColor,
        strokeWidth: CGFloat = 6
    ) {
        self.id = id
        self.shape = shape
        self.color = color
        self.strokeWidth = strokeWidth
    }

    public var isRedaction: Bool {
        switch shape {
        case .solidRedact, .backgroundErase, .mosaic, .blur: true
        default: false
        }
    }

    public var isSpotlight: Bool {
        if case .spotlight = shape { return true }
        return false
    }

    public var boundingBox: CGRect {
        switch shape {
        case .arrow(let s, let t), .line(let s, let t):
            return CGRect(spanning: s, t).insetBy(dx: -strokeWidth * 3, dy: -strokeWidth * 3)
        case .rectangle(let r), .ellipse(let r), .spotlight(let r), .solidRedact(let r), .backgroundErase(let r), .mosaic(let r, _), .blur(let r, _):
            return r.insetBy(dx: -strokeWidth, dy: -strokeWidth)
        case .brush(let pts), .highlighter(let pts):
            guard let first = pts.first else { return .zero }
            var minX = first.x, maxX = first.x, minY = first.y, maxY = first.y
            for p in pts {
                minX = min(minX, p.x); maxX = max(maxX, p.x)
                minY = min(minY, p.y); maxY = max(maxY, p.y)
            }
            let pad = strokeWidth * 2
            return CGRect(x: minX - pad, y: minY - pad, width: maxX - minX + pad * 2, height: maxY - minY + pad * 2)
        case .stepNumber(let center), .stamp(_, let center):
            let r = max(24, strokeWidth * 4.5)
            return CGRect(x: center.x - r, y: center.y - r, width: r * 2, height: r * 2)
        case .loupe(let center, let radius, _):
            let pad = strokeWidth + 4
            return CGRect(x: center.x - radius - pad, y: center.y - radius - pad,
                          width: (radius + pad) * 2, height: (radius + pad) * 2)
        case .text(let content, let origin, let fontSize):
            let estWidth = max(fontSize * 2, CGFloat(content.count) * fontSize * 0.85)
            return CGRect(x: origin.x, y: origin.y, width: estWidth, height: fontSize * 1.4)
        case .callout(let content, let origin, let fontSize):
            let estWidth = max(fontSize * 3, CGFloat(content.count) * fontSize * 0.92 + fontSize * 1.4)
            return CGRect(x: origin.x, y: origin.y, width: estWidth, height: fontSize * 1.9)
        }
    }

    public enum ControlHandle: Equatable, Sendable {
        case start
        case end
        case topLeft
        case topRight
        case bottomRight
        case bottomLeft
        case radius
    }

    public enum RedactionStyle: String, CaseIterable, Identifiable, Sendable {
        case blur
        case mosaic
        case solid
        case backgroundErase

        public var id: String { rawValue }
        public var title: String {
            switch self {
            case .blur: L10n.t("模糊", "Blur")
            case .mosaic: L10n.t("马赛克", "Pixelate")
            case .solid: L10n.t("遮盖", "Solid")
            case .backgroundErase: L10n.t("背景擦除", "Background Erase")
            }
        }
        public var symbol: String {
            switch self {
            case .blur: "aqi.medium"
            case .mosaic: "square.grid.3x3"
            case .solid: "rectangle.fill"
            case .backgroundErase: "eraser.fill"
            }
        }
    }

    public var redactionStyle: RedactionStyle? {
        switch shape {
        case .blur: .blur
        case .mosaic: .mosaic
        case .solidRedact: .solid
        case .backgroundErase: .backgroundErase
        default: nil
        }
    }

    /// Switches a redaction layer non-destructively between Gaussian blur, pixel mosaic, solid redaction,
    /// and background-fill erase while preserving its exact bounding rectangle.
    public func withRedactionStyle(_ style: RedactionStyle, sourceScale: CGFloat) -> AnnotationLayer {
        let rect: CGRect
        switch shape {
        case .blur(let r, _), .mosaic(let r, _), .solidRedact(let r), .backgroundErase(let r):
            rect = r
        default:
            return self
        }
        var copy = self
        switch style {
        case .blur:
            copy.shape = .blur(rect: rect, radius: max(10, 9 * sourceScale))
        case .mosaic:
            copy.shape = .mosaic(rect: rect, blockSize: max(12, 11 * sourceScale))
        case .solid:
            copy.shape = .solidRedact(rect)
            if copy.color == .white { copy.color = .black }
        case .backgroundErase:
            copy.shape = .backgroundErase(rect)
        }
        return copy
    }

    /// Interactive drag handles for resizing or re-aiming this annotation layer in source-pixel coordinates.
    public var controlHandles: [(handle: ControlHandle, point: CGPoint)] {
        switch shape {
        case .arrow(let s, let t), .line(let s, let t):
            return [(.start, s), (.end, t)]
        case .rectangle(let r), .ellipse(let r), .spotlight(let r), .blur(let r, _), .mosaic(let r, _), .solidRedact(let r), .backgroundErase(let r):
            return [
                (.topLeft, CGPoint(x: r.minX, y: r.minY)),
                (.topRight, CGPoint(x: r.maxX, y: r.minY)),
                (.bottomRight, CGPoint(x: r.maxX, y: r.maxY)),
                (.bottomLeft, CGPoint(x: r.minX, y: r.maxY))
            ]
        case .loupe(let center, let radius, _):
            return [(.radius, CGPoint(x: center.x + radius, y: center.y))]
        case .brush, .highlighter, .stepNumber, .stamp, .text, .callout:
            return []
        }
    }

    public func hitTestHandle(_ point: CGPoint, tolerance: CGFloat = 14) -> ControlHandle? {
        for item in controlHandles {
            if hypot(point.x - item.point.x, point.y - item.point.y) <= tolerance {
                return item.handle
            }
        }
        return nil
    }

    /// Returns a new layer with the specified control handle dragged to `target` in source-pixel coordinates.
    public func resized(handle: ControlHandle, to target: CGPoint, shiftSnap: Bool = false) -> AnnotationLayer {
        var copy = self
        let minSide: CGFloat = 10

        func snappedEndpoint(anchor: CGPoint, moving: CGPoint) -> CGPoint {
            guard shiftSnap else { return moving }
            let dx = moving.x - anchor.x
            let dy = moving.y - anchor.y
            let dist = hypot(dx, dy)
            let angle = (atan2(dy, dx) / (.pi / 4)).rounded() * (.pi / 4)
            return CGPoint(x: anchor.x + cos(angle) * dist, y: anchor.y + sin(angle) * dist)
        }

        func resizedRect(_ orig: CGRect, corner: ControlHandle, to pt: CGPoint) -> CGRect {
            let anchor: CGPoint
            switch corner {
            case .topLeft: anchor = CGPoint(x: orig.maxX, y: orig.maxY)
            case .topRight: anchor = CGPoint(x: orig.minX, y: orig.maxY)
            case .bottomRight: anchor = CGPoint(x: orig.minX, y: orig.minY)
            case .bottomLeft: anchor = CGPoint(x: orig.maxX, y: orig.minY)
            default: return orig
            }
            let adjusted: CGPoint
            if shiftSnap {
                let dx = pt.x - anchor.x
                let dy = pt.y - anchor.y
                let side = max(minSide, max(abs(dx), abs(dy)))
                adjusted = CGPoint(x: anchor.x + (dx >= 0 ? side : -side), y: anchor.y + (dy >= 0 ? side : -side))
            } else {
                let dx = abs(pt.x - anchor.x) < minSide ? (pt.x >= anchor.x ? minSide : -minSide) : (pt.x - anchor.x)
                let dy = abs(pt.y - anchor.y) < minSide ? (pt.y >= anchor.y ? minSide : -minSide) : (pt.y - anchor.y)
                adjusted = CGPoint(x: anchor.x + dx, y: anchor.y + dy)
            }
            return CGRect(spanning: anchor, adjusted)
        }

        switch shape {
        case .arrow(let s, let t):
            if handle == .start {
                copy.shape = .arrow(start: snappedEndpoint(anchor: t, moving: target), tip: t)
            } else if handle == .end {
                copy.shape = .arrow(start: s, tip: snappedEndpoint(anchor: s, moving: target))
            }
        case .line(let s, let e):
            if handle == .start {
                copy.shape = .line(start: snappedEndpoint(anchor: e, moving: target), end: e)
            } else if handle == .end {
                copy.shape = .line(start: s, end: snappedEndpoint(anchor: s, moving: target))
            }
        case .rectangle(let r):
            copy.shape = .rectangle(resizedRect(r, corner: handle, to: target))
        case .ellipse(let r):
            copy.shape = .ellipse(resizedRect(r, corner: handle, to: target))
        case .spotlight(let r):
            copy.shape = .spotlight(resizedRect(r, corner: handle, to: target))
        case .solidRedact(let r):
            copy.shape = .solidRedact(resizedRect(r, corner: handle, to: target))
        case .backgroundErase(let r):
            copy.shape = .backgroundErase(resizedRect(r, corner: handle, to: target))
        case .blur(let r, let radius):
            copy.shape = .blur(rect: resizedRect(r, corner: handle, to: target), radius: radius)
        case .mosaic(let r, let block):
            copy.shape = .mosaic(rect: resizedRect(r, corner: handle, to: target), blockSize: block)
        case .loupe(let center, _, let mag):
            if handle == .radius {
                let nextRadius = max(24, hypot(target.x - center.x, target.y - center.y))
                copy.shape = .loupe(center: center, radius: nextRadius, magnification: mag)
            }
        default:
            break
        }
        return copy
    }

    public func hitTest(_ point: CGPoint, tolerance: CGFloat = 12) -> Bool {
        if hitTestHandle(point, tolerance: tolerance) != nil { return true }
        return boundingBox.insetBy(dx: -tolerance, dy: -tolerance).contains(point)
    }

    public func translated(dx: CGFloat, dy: CGFloat) -> AnnotationLayer {
        var copy = self
        switch shape {
        case .arrow(let s, let t):
            copy.shape = .arrow(start: CGPoint(x: s.x + dx, y: s.y + dy), tip: CGPoint(x: t.x + dx, y: t.y + dy))
        case .line(let s, let e):
            copy.shape = .line(start: CGPoint(x: s.x + dx, y: s.y + dy), end: CGPoint(x: e.x + dx, y: e.y + dy))
        case .rectangle(let r):
            copy.shape = .rectangle(r.offsetBy(dx: dx, dy: dy))
        case .ellipse(let r):
            copy.shape = .ellipse(r.offsetBy(dx: dx, dy: dy))
        case .brush(let pts):
            copy.shape = .brush(pts.map { CGPoint(x: $0.x + dx, y: $0.y + dy) })
        case .highlighter(let pts):
            copy.shape = .highlighter(pts.map { CGPoint(x: $0.x + dx, y: $0.y + dy) })
        case .spotlight(let r):
            copy.shape = .spotlight(r.offsetBy(dx: dx, dy: dy))
        case .loupe(let center, let radius, let mag):
            copy.shape = .loupe(center: CGPoint(x: center.x + dx, y: center.y + dy), radius: radius, magnification: mag)
        case .stepNumber(let c):
            copy.shape = .stepNumber(CGPoint(x: c.x + dx, y: c.y + dy))
        case .stamp(let kind, let c):
            copy.shape = .stamp(kind: kind, center: CGPoint(x: c.x + dx, y: c.y + dy))
        case .solidRedact(let r):
            copy.shape = .solidRedact(r.offsetBy(dx: dx, dy: dy))
        case .backgroundErase(let r):
            copy.shape = .backgroundErase(r.offsetBy(dx: dx, dy: dy))
        case .blur(let r, let radius):
            copy.shape = .blur(rect: r.offsetBy(dx: dx, dy: dy), radius: radius)
        case .mosaic(let r, let block):
            copy.shape = .mosaic(rect: r.offsetBy(dx: dx, dy: dy), blockSize: block)
        case .text(let content, let origin, let fontSize):
            copy.shape = .text(content: content, origin: CGPoint(x: origin.x + dx, y: origin.y + dy), fontSize: fontSize)
        case .callout(let content, let origin, let fontSize):
            copy.shape = .callout(content: content, origin: CGPoint(x: origin.x + dx, y: origin.y + dy), fontSize: fontSize)
        }
        return copy
    }
}
