import AppKit
import CoreImage
import ImageIO
import UniformTypeIdentifiers

public enum StampKind: String, CaseIterable, Codable, Sendable, Identifiable {
    case check
    case cross
    case star
    case question

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .check: L10n.t("通过 ✓", "Approve ✓")
        case .cross: L10n.t("驳回 ✗", "Reject ✗")
        case .star: L10n.t("重点 ★", "Highlight ★")
        case .question: L10n.t("疑问 ?", "Question ?")
        }
    }

    public var glyph: String {
        switch self {
        case .check: "✓"
        case .cross: "✕"
        case .star: "★"
        case .question: "?"
        }
    }
}

public enum AnnotationTool: String, CaseIterable, Codable, Sendable, Identifiable {
    case move, arrow, line, rectangle, ellipse, brush, highlighter, text, callout, stepNumber, stamp, loupe, spotlight, blur, mosaic, solidRedact

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .move: L10n.t("移动 / 选择", "Select / Move")
        case .arrow: L10n.t("箭头", "Arrow")
        case .line: L10n.t("直线", "Line")
        case .rectangle: L10n.t("矩形", "Rectangle")
        case .ellipse: L10n.t("椭圆 / 圆圈", "Ellipse / Circle")
        case .brush: L10n.t("画笔", "Freehand")
        case .highlighter: L10n.t("荧光高亮", "Highlighter")
        case .text: L10n.t("文字", "Text")
        case .callout: L10n.t("批注标签", "Callout")
        case .stepNumber: L10n.t("自动序号", "Counter")
        case .stamp: L10n.t("评审印章", "Stamp")
        case .loupe: L10n.t("2× 放大镜", "2× Loupe")
        case .spotlight: L10n.t("聚光灯", "Spotlight")
        case .blur: L10n.t("高斯模糊", "Blur")
        case .mosaic: L10n.t("马赛克", "Pixelate")
        case .solidRedact: L10n.t("实色遮盖", "Solid Redact")
        }
    }

    public var symbol: String {
        switch self {
        case .move: "cursorarrow"
        case .arrow: "arrow.up.right"
        case .line: "line.diagonal"
        case .rectangle: "rectangle"
        case .ellipse: "circle"
        case .brush: "scribble"
        case .highlighter: "highlighter"
        case .text: "textformat"
        case .callout: "text.bubble.fill"
        case .stepNumber: "1.circle"
        case .stamp: "checkmark.seal.fill"
        case .loupe: "plus.magnifyingglass"
        case .spotlight: "light.max"
        case .blur: "aqi.medium"
        case .mosaic: "square.grid.3x3"
        case .solidRedact: "rectangle.fill"
        }
    }

    public static let primaryTools: [AnnotationTool] = [.move, .arrow, .line, .rectangle, .ellipse, .brush, .text, .callout, .stepNumber, .stamp]
    public static let secondaryTools: [AnnotationTool] = [.highlighter, .loupe, .spotlight, .blur, .mosaic, .solidRedact]

    /// Semantic default color per tool (e.g. yellow highlighter, black solid redaction, blue brush/callout, green stamp, red arrow).
    public var defaultColor: AnnotationColor {
        switch self {
        case .highlighter: .yellow
        case .solidRedact: .black
        case .brush: .blue
        case .callout: .blue
        case .stamp: .green
        default: .red
        }
    }

    public var supportsColor: Bool {
        switch self {
        case .arrow, .line, .rectangle, .ellipse, .brush, .highlighter, .text, .callout, .stepNumber, .stamp, .solidRedact: true
        case .move, .spotlight, .loupe, .blur, .mosaic: false
        }
    }

    public var supportsStroke: Bool {
        switch self {
        case .arrow, .line, .rectangle, .ellipse, .brush, .highlighter, .stepNumber: true
        default: false
        }
    }

    public var supportsFontSize: Bool {
        self == .text || self == .callout
    }

    public var isTextBased: Bool {
        self == .text || self == .callout
    }

    public var quickHint: String {
        switch self {
        case .move: L10n.t("点选标注可拖动或按 Delete 删除，拖空白移动选区", "Drag layers or press Delete; drag empty area to move selection")
        case .line: L10n.t("按住 Shift 可吸附水平 / 垂直 / 45°", "Hold Shift to snap 0° / 45° / 90°")
        case .ellipse: L10n.t("按住 Shift 可绘制正圆", "Hold Shift for a perfect circle")
        case .stamp: L10n.t("点击画面一键盖章（支持 ✓ / ✕ / ★ / ?）", "Click to place a stamp (✓ / ✕ / ★ / ?)")
        case .loupe: L10n.t("拖动拉出 2× 圆形局部放大镜", "Drag to place a 2× magnifying loupe")
        case .spotlight: L10n.t("框选聚焦区域，其余自动压暗", "Highlight a region and dim the rest")
        case .blur: L10n.t("拖动绘制平滑高斯模糊打码", "Drag to apply smooth Gaussian blur")
        case .mosaic: L10n.t("拖动绘制像素马赛克打码", "Drag to pixelate sensitive areas")
        case .callout: L10n.t("点击画面输入带底色的清晰批注标签", "Click to add a badge-style callout")
        default: title
        }
    }
}

public enum AnnotationColor: String, CaseIterable, Codable, Sendable, Identifiable {
    case red, orange, yellow, green, blue, purple, black, white

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .red: L10n.t("红色", "Red")
        case .orange: L10n.t("橙色", "Orange")
        case .yellow: L10n.t("黄色", "Yellow")
        case .green: L10n.t("绿色", "Green")
        case .blue: L10n.t("蓝色", "Blue")
        case .purple: L10n.t("紫色", "Purple")
        case .black: L10n.t("黑色", "Black")
        case .white: L10n.t("白色", "White")
        }
    }

    public var rgba: (r: CGFloat, g: CGFloat, b: CGFloat, a: CGFloat) {
        switch self {
        case .red: (1.0, 0.30, 0.28, 1.0)
        case .orange: (1.0, 0.58, 0.16, 1.0)
        case .yellow: (1.0, 0.80, 0.22, 1.0)
        case .green: (0.24, 0.82, 0.54, 1.0)
        case .blue: (0.24, 0.54, 1.0, 1.0)
        case .purple: (0.68, 0.42, 1.0, 1.0)
        case .black: (0.10, 0.12, 0.16, 1.0)
        case .white: (1.0, 1.0, 1.0, 1.0)
        }
    }

    public var nsColor: NSColor {
        let c = rgba
        return NSColor(srgbRed: c.r, green: c.g, blue: c.b, alpha: c.a)
    }

    public var cgColor: CGColor {
        let c = rgba
        return CGColor(srgbRed: c.r, green: c.g, blue: c.b, alpha: c.a)
    }
}

public enum StrokePreset: String, CaseIterable, Codable, Sendable, Identifiable {
    case thin, medium, thick

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .thin: L10n.t("细", "Thin")
        case .medium: L10n.t("中", "Medium")
        case .thick: L10n.t("粗", "Thick")
        }
    }

    /// Universal dot diameter for language-agnostic toolbar controls.
    public var dotDiameter: CGFloat {
        switch self {
        case .thin: 4.5
        case .medium: 7.5
        case .thick: 11.0
        }
    }

    /// Logical point width (multiplied by sourceScale to obtain pixel width).
    public var points: CGFloat {
        switch self {
        case .thin: 2
        case .medium: 3.5
        case .thick: 6
        }
    }
}

public enum FontSizePreset: String, CaseIterable, Codable, Sendable, Identifiable {
    case small, medium, large

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .small: L10n.t("小", "Small")
        case .medium: L10n.t("中", "Medium")
        case .large: L10n.t("大", "Large")
        }
    }

    /// Universal compact code (`S / M / L`) for language-agnostic toolbar controls.
    public var shortCode: String {
        switch self {
        case .small: "S"
        case .medium: "M"
        case .large: "L"
        }
    }

    public var points: CGFloat {
        switch self {
        case .small: 15
        case .medium: 20
        case .large: 28
        }
    }
}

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
        case blur(rect: CGRect, radius: CGFloat)
        case mosaic(rect: CGRect, blockSize: CGFloat)
        case text(content: String, origin: CGPoint, fontSize: CGFloat)
        case callout(content: String, origin: CGPoint, fontSize: CGFloat)
    }

    public let id: UUID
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
        case .solidRedact, .mosaic, .blur: true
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
        case .rectangle(let r), .ellipse(let r), .spotlight(let r), .solidRedact(let r), .mosaic(let r, _), .blur(let r, _):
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

        public var id: String { rawValue }
        public var title: String {
            switch self {
            case .blur: L10n.t("模糊", "Blur")
            case .mosaic: L10n.t("马赛克", "Pixelate")
            case .solid: L10n.t("遮盖", "Solid")
            }
        }
        public var symbol: String {
            switch self {
            case .blur: "aqi.medium"
            case .mosaic: "square.grid.3x3"
            case .solid: "rectangle.fill"
            }
        }
    }

    public var redactionStyle: RedactionStyle? {
        switch shape {
        case .blur: .blur
        case .mosaic: .mosaic
        case .solidRedact: .solid
        default: nil
        }
    }

    /// Switches a redaction layer non-destructively between Gaussian blur, pixel mosaic, and solid redaction
    /// while preserving its exact bounding rectangle.
    public func withRedactionStyle(_ style: RedactionStyle, sourceScale: CGFloat) -> AnnotationLayer {
        let rect: CGRect
        switch shape {
        case .blur(let r, _), .mosaic(let r, _), .solidRedact(let r):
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
        }
        return copy
    }

    /// Interactive drag handles for resizing or re-aiming this annotation layer in source-pixel coordinates.
    public var controlHandles: [(handle: ControlHandle, point: CGPoint)] {
        switch shape {
        case .arrow(let s, let t), .line(let s, let t):
            return [(.start, s), (.end, t)]
        case .rectangle(let r), .ellipse(let r), .spotlight(let r), .blur(let r, _), .mosaic(let r, _), .solidRedact(let r):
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

public enum BackgroundPreset: String, CaseIterable, Codable, Sendable, Identifiable {
    case ocean, twilight, mint, sunset, slate, solidWhite, solidDark, transparent

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .ocean: L10n.t("深海蓝", "Ocean")
        case .twilight: L10n.t("暮色紫", "Twilight")
        case .mint: L10n.t("薄荷青", "Mint")
        case .sunset: L10n.t("落日橙", "Sunset")
        case .slate: L10n.t("极简灰", "Slate")
        case .solidWhite: L10n.t("纯白", "White")
        case .solidDark: L10n.t("纯黑", "Dark")
        case .transparent: L10n.t("透明", "Clear")
        }
    }

    public var gradientColors: [CGColor] {
        switch self {
        case .ocean:
            [CGColor(srgbRed: 0.08, green: 0.16, blue: 0.34, alpha: 1),
             CGColor(srgbRed: 0.15, green: 0.36, blue: 0.58, alpha: 1)]
        case .twilight:
            [CGColor(srgbRed: 0.17, green: 0.14, blue: 0.34, alpha: 1),
             CGColor(srgbRed: 0.44, green: 0.24, blue: 0.52, alpha: 1)]
        case .mint:
            [CGColor(srgbRed: 0.10, green: 0.36, blue: 0.38, alpha: 1),
             CGColor(srgbRed: 0.22, green: 0.62, blue: 0.56, alpha: 1)]
        case .sunset:
            [CGColor(srgbRed: 0.78, green: 0.28, blue: 0.32, alpha: 1),
             CGColor(srgbRed: 0.96, green: 0.62, blue: 0.30, alpha: 1)]
        case .slate:
            [CGColor(srgbRed: 0.86, green: 0.88, blue: 0.92, alpha: 1),
             CGColor(srgbRed: 0.74, green: 0.78, blue: 0.85, alpha: 1)]
        case .solidWhite:
            [CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1)]
        case .solidDark:
            [CGColor(srgbRed: 0.08, green: 0.09, blue: 0.12, alpha: 1)]
        case .transparent:
            []
        }
    }
}

public struct BeautifyStyle: Codable, Equatable, Sendable {
    public var enabled: Bool
    public var padding: CGFloat
    public var cornerRadius: CGFloat
    public var shadowRadius: CGFloat
    public var background: BackgroundPreset

    public init(
        enabled: Bool = false,
        padding: CGFloat = 48,
        cornerRadius: CGFloat = 14,
        shadowRadius: CGFloat = 26,
        background: BackgroundPreset = .ocean
    ) {
        self.enabled = enabled
        self.padding = padding
        self.cornerRadius = cornerRadius
        self.shadowRadius = shadowRadius
        self.background = background
    }
}

public enum WatermarkColorMode: String, CaseIterable, Codable, Sendable, Identifiable {
    case auto
    case dark
    case light

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .auto: L10n.t("自动对比", "Auto Contrast")
        case .dark: L10n.t("深色", "Dark")
        case .light: L10n.t("浅色", "Light")
        }
    }
}

public struct WatermarkStyle: Codable, Equatable, Sendable {
    public var enabled: Bool
    public var text: String
    public var opacity: CGFloat
    public var tiled: Bool
    public var colorMode: WatermarkColorMode
    public var scale: CGFloat

    public init(
        enabled: Bool = false,
        text: String = "拾屏 Capture Air",
        opacity: CGFloat = 0.36,
        tiled: Bool = false,
        colorMode: WatermarkColorMode = .auto,
        scale: CGFloat = 1.0
    ) {
        self.enabled = enabled
        self.text = text
        self.opacity = opacity
        self.tiled = tiled
        self.colorMode = colorMode
        self.scale = scale
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? false
        text = try c.decodeIfPresent(String.self, forKey: .text) ?? "拾屏 Capture Air"
        opacity = try c.decodeIfPresent(CGFloat.self, forKey: .opacity) ?? 0.36
        tiled = try c.decodeIfPresent(Bool.self, forKey: .tiled) ?? false
        colorMode = try c.decodeIfPresent(WatermarkColorMode.self, forKey: .colorMode) ?? .auto
        scale = try c.decodeIfPresent(CGFloat.self, forKey: .scale) ?? 1.0
    }
}

public struct RetroStyle: Codable, Equatable, Sendable {
    public var enabled: Bool
    public var intensity: CGFloat

    public init(enabled: Bool = false, intensity: CGFloat = 0.55) {
        self.enabled = enabled
        self.intensity = intensity
    }
}

public enum ExportFormat: String, CaseIterable, Codable, Sendable, Identifiable {
    case png, jpeg, pdf

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .png: "PNG"
        case .jpeg: "JPEG"
        case .pdf: "PDF"
        }
    }

    public var fileExtension: String { rawValue }

    public var contentType: UTType {
        switch self {
        case .png: .png
        case .jpeg: .jpeg
        case .pdf: .pdf
        }
    }
}

public enum ExportScale: String, CaseIterable, Codable, Sendable, Identifiable {
    case original2x
    case standard1x

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .original2x: L10n.t("原始 (2x)", "Original (2x)")
        case .standard1x: L10n.t("标准 (1x)", "Standard (1x)")
        }
    }
}

public struct SampledColor: Sendable, Equatable {
    public let r: UInt8
    public let g: UInt8
    public let b: UInt8
    public let a: UInt8

    public init(r: UInt8, g: UInt8, b: UInt8, a: UInt8 = 255) {
        self.r = r; self.g = g; self.b = b; self.a = a
    }

    public var hexString: String {
        String(format: "#%02X%02X%02X", r, g, b)
    }

    public var rgbString: String {
        "rgb(\(r), \(g), \(b))"
    }

    public var nsColor: NSColor {
        NSColor(srgbRed: CGFloat(r) / 255, green: CGFloat(g) / 255, blue: CGFloat(b) / 255, alpha: CGFloat(a) / 255)
    }
}
