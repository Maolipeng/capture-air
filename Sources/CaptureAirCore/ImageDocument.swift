import AppKit
import CoreImage
import ImageIO
import UniformTypeIdentifiers

public enum CaptureError: LocalizedError, Sendable {
    case displayUnavailable
    case windowUnavailable
    case unableToRender
    case unableToCopy
    case invalidImage

    public var errorDescription: String? {
        switch self {
        case .displayUnavailable: L10n.t("当前显示器不可用，请重新发起截图。", "Display is unavailable. Please start the capture again.")
        case .windowUnavailable: L10n.t("目标窗口已关闭或不可用，请重新选择窗口。", "Target window is closed or unavailable. Please choose another window.")
        case .unableToRender: L10n.t("无法生成截图，请重新选取区域。", "Unable to render capture. Please select a region again.")
        case .unableToCopy: L10n.t("无法写入剪贴板，可以改用保存。", "Unable to write to clipboard. Try saving instead.")
        case .invalidImage: L10n.t("无法读取该图片文件。", "Unable to read this image file.")
        }
    }
}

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

/// Core editable image document decoupled from AppKit views.
/// All coordinates are stored in source-image pixel space (top-left origin).
public struct ImageDocument: Sendable {
    public struct State: Codable, Equatable, Sendable {
        public var cropRect: CGRect
        public var quarterTurns: Int
        public var layers: [AnnotationLayer]
        public var beautify: BeautifyStyle
        public var watermark: WatermarkStyle
        public var retro: RetroStyle

        public init(
            cropRect: CGRect,
            quarterTurns: Int = 0,
            layers: [AnnotationLayer] = [],
            beautify: BeautifyStyle = BeautifyStyle(),
            watermark: WatermarkStyle = WatermarkStyle(),
            retro: RetroStyle = RetroStyle()
        ) {
            self.cropRect = cropRect
            self.quarterTurns = quarterTurns
            self.layers = layers
            self.beautify = beautify
            self.watermark = watermark
            self.retro = retro
        }
    }

    public let id: UUID
    public let sourceImage: CGImage
    public let sourceScale: CGFloat
    public let sourceAppName: String?
    public let sourceAppVersion: String?
    public private(set) var state: State
    public private(set) var version: Int = 1

    private var undoStack: [State] = []
    private var redoStack: [State] = []
    /// Shared thread-safe Core Image context reused across the entire app to avoid duplicate Metal pipelines.
    public static let sharedCIContext = CIContext(options: [.cacheIntermediates: false])
    private static var ciContext: CIContext { sharedCIContext }

    public init(
        id: UUID = UUID(),
        sourceImage: CGImage,
        sourceScale: CGFloat = 2.0,
        sourceAppName: String? = nil,
        sourceAppVersion: String? = nil,
        cropRect: CGRect? = nil,
        layers: [AnnotationLayer] = []
    ) {
        self.id = id
        self.sourceImage = sourceImage
        self.sourceScale = max(1, sourceScale)
        self.sourceAppName = sourceAppName
        self.sourceAppVersion = sourceAppVersion
        let full = CGRect(x: 0, y: 0, width: sourceImage.width, height: sourceImage.height)
        let initialCrop = (cropRect ?? full).intersection(full)
        self.state = State(cropRect: initialCrop.isEmpty ? full : initialCrop, layers: layers)
    }

    public init(
        id: UUID = UUID(),
        sourceImage: CGImage,
        sourceScale: CGFloat = 2.0,
        sourceAppName: String? = nil,
        sourceAppVersion: String? = nil,
        state: State
    ) {
        self.id = id
        self.sourceImage = sourceImage
        self.sourceScale = max(1, sourceScale)
        self.sourceAppName = sourceAppName
        self.sourceAppVersion = sourceAppVersion
        let full = CGRect(x: 0, y: 0, width: sourceImage.width, height: sourceImage.height)
        var sanitized = state
        let clampedCrop = sanitized.cropRect.intersection(full)
        sanitized.cropRect = clampedCrop.isEmpty ? full : clampedCrop
        self.state = sanitized
    }

    /// True when the document has annotations, redactions, beautify, watermark, retro, or rotation
    /// that would be baked into a flat export and therefore benefit from non-destructive sidecar persistence.
    public var hasNonDestructiveEdits: Bool {
        !state.layers.isEmpty
            || state.beautify.enabled
            || state.watermark.enabled
            || state.retro.enabled
            || state.quarterTurns != 0
    }

    /// Produces a compact copy cropped to `state.cropRect` with all annotation layers rebased to `(0, 0)`,
    /// avoiding storing full-display 5K backdrops when persisting a small region screenshot.
    public func compactedForPersistence() -> ImageDocument {
        let pixelCrop = state.cropRect.integral.intersection(fullBounds)
        guard !pixelCrop.isEmpty,
              pixelCrop != fullBounds,
              let cropped = sourceImage.cropping(to: pixelCrop) else {
            return self
        }
        var nextState = state
        nextState.cropRect = CGRect(x: 0, y: 0, width: cropped.width, height: cropped.height)
        nextState.layers = state.layers.map { $0.translated(dx: -pixelCrop.minX, dy: -pixelCrop.minY) }
        return ImageDocument(
            id: id,
            sourceImage: cropped,
            sourceScale: sourceScale,
            sourceAppName: sourceAppName,
            sourceAppVersion: sourceAppVersion,
            state: nextState
        )
    }

    public var canUndo: Bool { !undoStack.isEmpty }
    public var canRedo: Bool { !redoStack.isEmpty }
    public var fullBounds: CGRect { CGRect(x: 0, y: 0, width: sourceImage.width, height: sourceImage.height) }

    public func topmostLayer(at point: CGPoint, tolerance: CGFloat) -> AnnotationLayer? {
        state.layers.reversed().first { $0.hitTest(point, tolerance: tolerance) }
    }

    public mutating func mutate(_ body: (inout State) -> Void) {
        let previous = state
        var next = state
        body(&next)
        guard next != previous else { return }
        undoStack.append(previous)
        if undoStack.count > 80 { undoStack.removeFirst() }
        redoStack.removeAll()
        state = next
        version += 1
    }

    @discardableResult
    public mutating func undo() -> Bool {
        guard let previous = undoStack.popLast() else { return false }
        redoStack.append(state)
        state = previous
        version += 1
        return true
    }

    @discardableResult
    public mutating func redo() -> Bool {
        guard let next = redoStack.popLast() else { return false }
        undoStack.append(state)
        state = next
        version += 1
        return true
    }

    public mutating func appendLayer(_ layer: AnnotationLayer) {
        mutate { $0.layers.append(layer) }
    }

    public mutating func removeLayer(id: UUID) {
        mutate { $0.layers.removeAll { $0.id == id } }
    }

    public mutating func updateLayer(_ layer: AnnotationLayer) {
        mutate { s in
            if let idx = s.layers.firstIndex(where: { $0.id == layer.id }) {
                s.layers[idx] = layer
            }
        }
    }

    public mutating func rotateClockwise() {
        mutate { $0.quarterTurns = ($0.quarterTurns + 1) % 4 }
    }

    public mutating func setCropRect(_ rect: CGRect) {
        let clamped = rect.integral.intersection(fullBounds)
        guard clamped.width >= 4, clamped.height >= 4 else { return }
        mutate { $0.cropRect = clamped }
    }

    /// Trims the current image using a normalized rectangle in the rotated, top-left-origin preview.
    public mutating func trimDisplayedImage(to selection: CGRect) {
        let rect = selection.intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
        guard !rect.isEmpty else { return }
        let sourceRect: CGRect
        switch ((state.quarterTurns % 4) + 4) % 4 {
        case 1:
            sourceRect = CGRect(x: rect.minY, y: 1 - rect.maxX, width: rect.height, height: rect.width)
        case 2:
            sourceRect = CGRect(x: 1 - rect.maxX, y: 1 - rect.maxY, width: rect.width, height: rect.height)
        case 3:
            sourceRect = CGRect(x: 1 - rect.maxY, y: rect.minX, width: rect.height, height: rect.width)
        default:
            sourceRect = rect
        }
        let crop = state.cropRect.integral.intersection(fullBounds)
        let minX = (crop.minX + sourceRect.minX * crop.width).rounded()
        let maxX = (crop.minX + sourceRect.maxX * crop.width).rounded()
        let minY = (crop.minY + sourceRect.minY * crop.height).rounded()
        let maxY = (crop.minY + sourceRect.maxY * crop.height).rounded()
        setCropRect(CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY))
    }

    /// Renders cropped + redacted + rotated image without decorative padding/watermark for OCR/QR/AI/diff.
    @MainActor
    public func renderForAnalysis() throws -> CGImage {
        try renderComposite(scale: .original2x, includeDecorations: false)
    }

    /// Renders the final image at the requested export scale.
    @MainActor
    public func renderComposite(scale: ExportScale = .original2x, includeDecorations: Bool = true) throws -> CGImage {
        let pixelCrop = state.cropRect.integral.intersection(fullBounds)
        guard pixelCrop.width >= 1, pixelCrop.height >= 1,
              let cropped = sourceImage.cropping(to: pixelCrop) else {
            throw CaptureError.unableToRender
        }

        let width = cropped.width
        let height = cropped.height
        let colorSpace = Self.compatibleColorSpace(for: sourceImage)
        guard let context = Self.bitmap(width: width, height: height, colorSpace: colorSpace) else {
            throw CaptureError.unableToRender
        }

        context.draw(cropped, in: CGRect(x: 0, y: 0, width: width, height: height))

        // Flip coordinate system to top-left origin in source-pixel space.
        context.saveGState()
        context.translateBy(x: -pixelCrop.minX, y: pixelCrop.maxY)
        context.scaleBy(x: 1, y: -1)

        let spotlights = state.layers.compactMap { layer -> CGRect? in
            if case .spotlight(let rect) = layer.shape { return rect }
            return nil
        }
        if !spotlights.isEmpty {
            let mask = CGMutablePath()
            mask.addRect(pixelCrop)
            for rect in spotlights { mask.addRect(rect) }
            context.saveGState()
            context.addPath(mask)
            context.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.56))
            context.fillPath(using: .evenOdd)
            context.restoreGState()
        }

        var stepCounter = 0
        for layer in state.layers {
            if case .stepNumber = layer.shape {
                stepCounter += 1
            }
            Self.draw(layer: layer, stepIndex: stepCounter, in: context, sourceImage: sourceImage)
        }
        context.restoreGState()

        guard var result = context.makeImage() else { throw CaptureError.unableToRender }

        if state.quarterTurns != 0 {
            result = try Self.rotate(result, quarterTurns: state.quarterTurns, colorSpace: colorSpace)
        }

        if includeDecorations && state.retro.enabled {
            result = Self.applyRetro(result, intensity: state.retro.intensity) ?? result
        }

        if includeDecorations && state.watermark.enabled && !state.watermark.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            result = try Self.applyWatermark(result, style: state.watermark, colorSpace: colorSpace)
        }

        if includeDecorations && state.beautify.enabled {
            result = try Self.applyBeautify(result, style: state.beautify, scale: sourceScale, colorSpace: colorSpace)
        }

        if scale == .standard1x && sourceScale > 1.05 {
            let targetW = max(1, Int((CGFloat(result.width) / sourceScale).rounded()))
            let targetH = max(1, Int((CGFloat(result.height) / sourceScale).rounded()))
            result = try Self.resize(result, width: targetW, height: targetH, colorSpace: colorSpace)
        }

        return result
    }

    /// Samples a single pixel from sourceImage at source-pixel coordinates (top-left origin).
    public func samplePixel(at pixelPoint: CGPoint) -> SampledColor? {
        let x = Int(pixelPoint.x.rounded(.down))
        let y = Int(pixelPoint.y.rounded(.down))
        guard x >= 0, y >= 0, x < sourceImage.width, y < sourceImage.height,
              let cropped = sourceImage.cropping(to: CGRect(x: x, y: y, width: 1, height: 1)) else {
            return nil
        }
        var rgba = [UInt8](repeating: 0, count: 4)
        guard let cs = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(data: &rgba, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                  space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            return nil
        }
        ctx.draw(cropped, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        return SampledColor(r: rgba[0], g: rgba[1], b: rgba[2], a: rgba[3])
    }

    // MARK: - Drawing Primitives

    @MainActor
    public static func draw(layer: AnnotationLayer, stepIndex: Int, in context: CGContext, sourceImage: CGImage) {
        context.saveGState()
        defer { context.restoreGState() }
        context.setStrokeColor(layer.color.cgColor)
        context.setFillColor(layer.color.cgColor)
        context.setLineWidth(layer.strokeWidth)
        context.setLineCap(.round)
        context.setLineJoin(.round)

        switch layer.shape {
        case .arrow(let start, let tip):
            let angle = atan2(tip.y - start.y, tip.x - start.x)
            let headLength = min(max(layer.strokeWidth * 4.5, 16), hypot(tip.x - start.x, tip.y - start.y) * 0.48)
            let wing: (CGFloat) -> CGPoint = { offset in
                CGPoint(x: tip.x - headLength * cos(angle + offset), y: tip.y - headLength * sin(angle + offset))
            }
            context.addLines(between: [start, tip])
            context.addLines(between: [wing(-0.55), tip, wing(0.55)])
            context.strokePath()

        case .line(let start, let end):
            context.addLines(between: [start, end])
            context.strokePath()

        case .rectangle(let rect):
            context.stroke(rect)

        case .ellipse(let rect):
            context.strokeEllipse(in: rect)

        case .brush(let points):
            guard points.count >= 2 else { return }
            context.addLines(between: points)
            context.strokePath()

        case .highlighter(let points):
            guard points.count >= 2 else { return }
            let c = layer.color.rgba
            context.setStrokeColor(CGColor(srgbRed: c.r, green: c.g, blue: c.b, alpha: 0.36))
            context.setLineWidth(max(18, layer.strokeWidth * 4.5))
            context.setBlendMode(.normal)
            context.addLines(between: points)
            context.strokePath()

        case .spotlight(let rect):
            context.setStrokeColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.72))
            context.setLineWidth(max(2, layer.strokeWidth * 0.5))
            context.stroke(rect)

        case .loupe(let center, let radius, let magnification):
            let mag = max(1.2, magnification)
            let circleRect = CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)
            let sampleRadius = radius / mag
            let imgBounds = CGRect(x: 0, y: 0, width: sourceImage.width, height: sourceImage.height)
            let sampleW = min(imgBounds.width, sampleRadius * 2)
            let sampleH = min(imgBounds.height, sampleRadius * 2)
            let sampleOriginX = min(max(0, center.x - sampleW / 2), max(0, imgBounds.width - sampleW))
            let sampleOriginY = min(max(0, center.y - sampleH / 2), max(0, imgBounds.height - sampleH))
            let sampleRect = CGRect(x: sampleOriginX, y: sampleOriginY, width: sampleW, height: sampleH).integral

            // Subtle drop shadow under the magnifying lens.
            context.saveGState()
            context.setShadow(offset: CGSize(width: 0, height: 6), blur: 18,
                              color: CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.42))
            context.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 1))
            context.fillEllipse(in: circleRect)
            context.restoreGState()

            if sampleRect.width >= 1, sampleRect.height >= 1,
               let patch = sourceImage.cropping(to: sampleRect) {
                context.saveGState()
                context.addEllipse(in: circleRect)
                context.clip()
                context.interpolationQuality = .high
                context.translateBy(x: circleRect.minX, y: circleRect.maxY)
                context.scaleBy(x: 1, y: -1)
                context.draw(patch, in: CGRect(origin: .zero, size: circleRect.size))
                context.restoreGState()
            }

            // Crisp dual rim (colored outer ring + thin white inner bevel).
            let rimWidth = max(4, layer.strokeWidth)
            context.setStrokeColor(layer.color.cgColor)
            context.setLineWidth(rimWidth)
            context.strokeEllipse(in: circleRect)
            context.setStrokeColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.85))
            context.setLineWidth(max(1.5, rimWidth * 0.3))
            context.strokeEllipse(in: circleRect.insetBy(dx: rimWidth * 0.55, dy: rimWidth * 0.55))

        case .stepNumber(let center):
            let radius = max(18, layer.strokeWidth * 3.8)
            let circleRect = CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)
            context.setFillColor(layer.color.cgColor)
            context.fillEllipse(in: circleRect)
            context.setStrokeColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.92))
            context.setLineWidth(max(2, radius * 0.12))
            context.strokeEllipse(in: circleRect)

            let label = "\(max(1, stepIndex))" as NSString
            let font = NSFont.monospacedDigitSystemFont(ofSize: radius * 1.15, weight: .bold)
            let textColor: NSColor = (layer.color == .white || layer.color == .yellow) ? .black : .white
            let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: textColor]
            let size = label.size(withAttributes: attrs)
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
            label.draw(at: CGPoint(x: center.x - size.width / 2, y: center.y - size.height / 2), withAttributes: attrs)
            NSGraphicsContext.restoreGraphicsState()

        case .stamp(let kind, let center):
            let radius = max(22, layer.strokeWidth * 4.4)
            let circleRect = CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)
            context.saveGState()
            context.setShadow(offset: CGSize(width: 0, height: 3), blur: 10,
                              color: CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.28))
            context.setFillColor(layer.color.cgColor)
            context.fillEllipse(in: circleRect)
            context.restoreGState()
            context.setStrokeColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.92))
            context.setLineWidth(max(2.2, radius * 0.12))
            context.strokeEllipse(in: circleRect)

            let glyph = kind.glyph as NSString
            let font = NSFont.systemFont(ofSize: radius * 1.12, weight: .heavy)
            let textColor: NSColor = (layer.color == .white || layer.color == .yellow) ? NSColor(srgbRed: 0.08, green: 0.10, blue: 0.14, alpha: 1) : .white
            let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: textColor]
            let size = glyph.size(withAttributes: attrs)
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
            glyph.draw(at: CGPoint(x: center.x - size.width / 2, y: center.y - size.height / 2), withAttributes: attrs)
            NSGraphicsContext.restoreGraphicsState()

        case .solidRedact(let rect):
            context.setFillColor(layer.color.cgColor)
            context.fill(rect)

        case .blur(let rect, let radius):
            guard let blurred = makeBlurredPixels(from: sourceImage, rect: rect, radius: radius) else { return }
            context.interpolationQuality = .high
            context.translateBy(x: rect.minX, y: rect.maxY)
            context.scaleBy(x: 1, y: -1)
            context.draw(blurred, in: CGRect(origin: .zero, size: rect.size))

        case .mosaic(let rect, let blockSize):
            guard let pixels = makeMosaicPixels(from: sourceImage, rect: rect, blockSize: blockSize) else { return }
            context.interpolationQuality = .none
            context.translateBy(x: rect.minX, y: rect.maxY)
            context.scaleBy(x: 1, y: -1)
            context.draw(pixels, in: CGRect(origin: .zero, size: rect.size))

        case .text(let content, let origin, let fontSize):
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
            let attrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: fontSize, weight: .semibold),
                .foregroundColor: layer.color.nsColor
            ]
            (content as NSString).draw(at: origin, withAttributes: attrs)
            NSGraphicsContext.restoreGraphicsState()

        case .callout(let content, let origin, let fontSize):
            let font = NSFont.systemFont(ofSize: fontSize, weight: .semibold)
            let textColor: NSColor = (layer.color == .white || layer.color == .yellow) ? NSColor(srgbRed: 0.08, green: 0.10, blue: 0.14, alpha: 1) : .white
            let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: textColor]
            let textSize = (content as NSString).size(withAttributes: attrs)
            let padX = max(12, fontSize * 0.65)
            let padY = max(6, fontSize * 0.34)
            let pillRect = CGRect(x: origin.x, y: origin.y, width: textSize.width + padX * 2, height: textSize.height + padY * 2)
            let radius = min(pillRect.height * 0.42, max(10, fontSize * 0.45))

            context.saveGState()
            context.setShadow(offset: CGSize(width: 0, height: 4), blur: 12,
                              color: CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.28))
            let path = CGPath(roundedRect: pillRect, cornerWidth: radius, cornerHeight: radius, transform: nil)
            context.addPath(path)
            context.setFillColor(layer.color.cgColor)
            context.fillPath()
            context.restoreGState()

            let borderPath = CGPath(roundedRect: pillRect.insetBy(dx: 0.75, dy: 0.75), cornerWidth: radius, cornerHeight: radius, transform: nil)
            context.addPath(borderPath)
            context.setStrokeColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.35))
            context.setLineWidth(1.5)
            context.strokePath()

            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
            (content as NSString).draw(at: CGPoint(x: pillRect.minX + padX, y: pillRect.minY + padY), withAttributes: attrs)
            NSGraphicsContext.restoreGraphicsState()
        }
    }

    private final class PixelEffectCache: @unchecked Sendable {
        static let shared = PixelEffectCache()
        private let cache: NSCache<NSString, CGImage> = {
            let c = NSCache<NSString, CGImage>()
            c.countLimit = 48
            c.totalCostLimit = 32 * 1024 * 1024
            return c
        }()

        // Retain at most one source image: object identity cannot be reused while retained.
        // A source switch invalidates effects; concurrent renders of an old source cannot
        // populate the new source's cache.
        private let lock = NSLock()
        private var source: CGImage?

        func image(forKey key: String, source image: CGImage) -> CGImage? {
            lock.lock()
            defer { lock.unlock() }
            if source !== image {
                cache.removeAllObjects()
                source = image
            }
            return cache.object(forKey: key as NSString)
        }

        func store(_ image: CGImage, forKey key: String, source original: CGImage) {
            lock.lock()
            defer { lock.unlock() }
            guard source === original else { return }
            let cost = max(1, image.bytesPerRow * image.height)
            cache.setObject(image, forKey: key as NSString, cost: cost)
        }

        func removeAll() {
            lock.lock()
            defer { lock.unlock() }
            cache.removeAllObjects()
            source = nil
        }
    }

    public static func clearEffectCache() {
        PixelEffectCache.shared.removeAll()
    }

    public static func makeBlurredPixels(from image: CGImage, rect: CGRect, radius: CGFloat) -> CGImage? {
        let bounds = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        let clamped = rect.integral.intersection(bounds)
        guard clamped.width >= 2, clamped.height >= 2 else { return nil }
        let blurRadius = max(6, radius)
        let cacheKey = "b:\(Int(clamped.minX)),\(Int(clamped.minY)),\(Int(clamped.width)),\(Int(clamped.height)):\(Double(blurRadius).bitPattern)"
        if let cached = PixelEffectCache.shared.image(forKey: cacheKey, source: image) {
            return cached
        }
        guard let cropped = image.cropping(to: clamped) else { return nil }
        let ci = CIImage(cgImage: cropped)
        guard let filter = CIFilter(name: "CIGaussianBlur") else { return nil }
        filter.setValue(ci.clampedToExtent(), forKey: kCIInputImageKey)
        filter.setValue(blurRadius, forKey: kCIInputRadiusKey)
        guard let output = filter.outputImage?.cropped(to: ci.extent),
              let rendered = sharedCIContext.createCGImage(output, from: ci.extent) else { return nil }
        PixelEffectCache.shared.store(rendered, forKey: cacheKey, source: image)
        return rendered
    }

    public static func makeMosaicPixels(from image: CGImage, rect: CGRect, blockSize: CGFloat) -> CGImage? {
        let bounds = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        let clamped = rect.integral.intersection(bounds)
        guard clamped.width >= 1, clamped.height >= 1 else { return nil }
        let step = max(6, blockSize)
        let cacheKey = "m:\(Int(clamped.minX)),\(Int(clamped.minY)),\(Int(clamped.width)),\(Int(clamped.height)):\(Double(step).bitPattern)"
        if let cached = PixelEffectCache.shared.image(forKey: cacheKey, source: image) {
            return cached
        }
        guard let cropped = image.cropping(to: clamped) else { return nil }
        let w = max(1, Int((clamped.width / step).rounded()))
        let h = max(1, Int((clamped.height / step).rounded()))
        let cs = compatibleColorSpace(for: image)
        guard let ctx = bitmap(width: w, height: h, colorSpace: cs) else { return nil }
        ctx.interpolationQuality = .medium
        ctx.draw(cropped, in: CGRect(x: 0, y: 0, width: w, height: h))
        guard let rendered = ctx.makeImage() else { return nil }
        PixelEffectCache.shared.store(rendered, forKey: cacheKey, source: image)
        return rendered
    }

    // MARK: - Effects & Transforms

    private static func rotate(_ image: CGImage, quarterTurns: Int, colorSpace: CGColorSpace) throws -> CGImage {
        let turns = ((quarterTurns % 4) + 4) % 4
        guard turns != 0 else { return image }
        let swap = turns % 2 == 1
        let w = swap ? image.height : image.width
        let h = swap ? image.width : image.height
        guard let ctx = bitmap(width: w, height: h, colorSpace: colorSpace) else { throw CaptureError.unableToRender }
        ctx.translateBy(x: CGFloat(w) / 2, y: CGFloat(h) / 2)
        // Clockwise in screen coords = negative angle in CG bottom-left coords.
        ctx.rotate(by: -CGFloat(turns) * .pi / 2)
        ctx.draw(image, in: CGRect(x: -CGFloat(image.width) / 2, y: -CGFloat(image.height) / 2,
                                   width: CGFloat(image.width), height: CGFloat(image.height)))
        guard let out = ctx.makeImage() else { throw CaptureError.unableToRender }
        return out
    }

    /// Public single-step transforms for sequential Super Action pipelines.
    @MainActor
    public static func renderRetroTransform(_ image: CGImage, style: RetroStyle) -> CGImage {
        guard style.enabled else { return image }
        return applyRetro(image, intensity: style.intensity) ?? image
    }

    @MainActor
    public static func renderBeautifyTransform(_ image: CGImage, style: BeautifyStyle, scale: CGFloat) throws -> CGImage {
        guard style.enabled else { return image }
        let cs = compatibleColorSpace(for: image)
        return try applyBeautify(image, style: style, scale: scale, colorSpace: cs)
    }

    @MainActor
    public static func renderWatermarkTransform(_ image: CGImage, style: WatermarkStyle) throws -> CGImage {
        guard style.enabled, !style.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return image }
        let cs = compatibleColorSpace(for: image)
        return try applyWatermark(image, style: style, colorSpace: cs)
    }

    private static func applyRetro(_ image: CGImage, intensity: CGFloat) -> CGImage? {
        let clamped = min(max(intensity, 0.1), 1.0)
        var ci = CIImage(cgImage: image)
        if let sepia = CIFilter(name: "CISepiaTone") {
            sepia.setValue(ci, forKey: kCIInputImageKey)
            sepia.setValue(clamped * 0.45, forKey: kCIInputIntensityKey)
            if let out = sepia.outputImage { ci = out }
        }
        if let vignette = CIFilter(name: "CIVignette") {
            vignette.setValue(ci, forKey: kCIInputImageKey)
            vignette.setValue(clamped * 1.1, forKey: kCIInputIntensityKey)
            vignette.setValue(1.8, forKey: kCIInputRadiusKey)
            if let out = vignette.outputImage { ci = out }
        }
        if let noise = CIFilter(name: "CIRandomGenerator")?.outputImage?.cropped(to: ci.extent),
           let mono = CIFilter(name: "CIColorMonochrome", parameters: [
               kCIInputImageKey: noise,
               kCIInputColorKey: CIColor(red: 0.5, green: 0.5, blue: 0.5),
               kCIInputIntensityKey: 1.0
           ])?.outputImage,
           let alpha = CIFilter(name: "CIColorMatrix", parameters: [
               kCIInputImageKey: mono,
               "inputAVector": CIVector(x: 0, y: 0, z: 0, w: clamped * 0.08)
           ])?.outputImage {
            ci = alpha.composited(over: ci)
        }
        return ciContext.createCGImage(ci, from: ci.extent)
    }

    private static func averageLuminance(of image: CGImage) -> Double {
        let sampleSize = 16
        var bytes = [UInt8](repeating: 0, count: sampleSize * sampleSize * 4)
        let cs = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: &bytes, width: sampleSize, height: sampleSize, bitsPerComponent: 8, bytesPerRow: sampleSize * 4,
            space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return 0.5 }
        ctx.interpolationQuality = .low
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: sampleSize, height: sampleSize))
        var total = 0.0
        for i in stride(from: 0, to: bytes.count, by: 4) {
            total += (0.2126 * Double(bytes[i]) + 0.7152 * Double(bytes[i + 1]) + 0.0722 * Double(bytes[i + 2])) / 255.0
        }
        return total / Double(sampleSize * sampleSize)
    }

    @MainActor
    private static func applyWatermark(_ image: CGImage, style: WatermarkStyle, colorSpace: CGColorSpace) throws -> CGImage {
        let w = image.width
        let h = image.height
        guard let ctx = bitmap(width: w, height: h, colorSpace: colorSpace) else { throw CaptureError.unableToRender }
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))

        let useDarkInk: Bool
        switch style.colorMode {
        case .auto:
            useDarkInk = averageLuminance(of: image) > 0.52
        case .dark:
            useDarkInk = true
        case .light:
            useDarkInk = false
        }

        let clampedScale = min(max(style.scale, 0.5), 2.5)
        let baseFont = max(24, min(72, CGFloat(min(w, h)) * 0.042))
        let fontSize = (baseFont * clampedScale).rounded()
        let alpha = min(max(style.opacity, 0.08), 0.95)
        let fgColor = useDarkInk
            ? NSColor(srgbRed: 0.09, green: 0.12, blue: 0.18, alpha: alpha)
            : NSColor.white.withAlphaComponent(alpha)
        let haloColor = useDarkInk
            ? NSColor.white.withAlphaComponent(min(0.65, alpha * 0.85))
            : NSColor.black.withAlphaComponent(min(0.75, alpha * 0.95))

        let shadow = NSShadow()
        shadow.shadowColor = haloColor
        shadow.shadowBlurRadius = max(3, fontSize * 0.14)
        shadow.shadowOffset = NSSize(width: 0, height: -1)

        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: fontSize, weight: .semibold),
            .foregroundColor: fgColor,
            .shadow: shadow
        ]
        let text = style.text as NSString
        let size = text.size(withAttributes: attrs)

        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
        if style.tiled {
            ctx.saveGState()
            let stepX = max(size.width + fontSize * 3.0, 240)
            let stepY = max(size.height + fontSize * 2.8, 170)
            var row = 0
            var y: CGFloat = -CGFloat(h) * 0.25
            while y < CGFloat(h) * 1.25 {
                let rowShift = (row % 2 == 0) ? 0 : stepX * 0.5
                var x: CGFloat = -CGFloat(w) * 0.25 + rowShift
                while x < CGFloat(w) * 1.25 {
                    ctx.saveGState()
                    ctx.translateBy(x: x, y: y)
                    ctx.rotate(by: .pi / 9)
                    text.draw(at: .zero, withAttributes: attrs)
                    ctx.restoreGState()
                    x += stepX
                }
                y += stepY
                row += 1
            }
            ctx.restoreGState()
        } else {
            let margin = max(24, fontSize * 0.9)
            text.draw(at: CGPoint(x: max(margin, CGFloat(w) - size.width - margin), y: margin), withAttributes: attrs)
        }
        NSGraphicsContext.restoreGraphicsState()

        guard let out = ctx.makeImage() else { throw CaptureError.unableToRender }
        return out
    }

    private static func applyBeautify(
        _ image: CGImage, style: BeautifyStyle, scale: CGFloat, colorSpace: CGColorSpace
    ) throws -> CGImage {
        let pad = (style.padding * scale).rounded()
        let radius = style.cornerRadius * scale
        let shadowBlur = style.shadowRadius * scale
        let outW = image.width + Int(pad * 2)
        let outH = image.height + Int(pad * 2)
        guard let ctx = bitmap(width: outW, height: outH, colorSpace: colorSpace) else {
            throw CaptureError.unableToRender
        }

        let fullRect = CGRect(x: 0, y: 0, width: outW, height: outH)
        let colors = style.background.gradientColors
        if colors.count == 1 {
            ctx.setFillColor(colors[0])
            ctx.fill(fullRect)
        } else if colors.count >= 2,
                  let gradient = CGGradient(colorsSpace: colorSpace, colors: colors as CFArray, locations: [0, 1]) {
            ctx.drawLinearGradient(gradient, start: CGPoint(x: 0, y: CGFloat(outH)),
                                   end: CGPoint(x: CGFloat(outW), y: 0), options: [])
        }

        let imageRect = CGRect(x: pad, y: pad, width: CGFloat(image.width), height: CGFloat(image.height))
        let roundedPath = CGPath(roundedRect: imageRect, cornerWidth: radius, cornerHeight: radius, transform: nil)

        if shadowBlur > 0 {
            ctx.saveGState()
            ctx.setShadow(offset: CGSize(width: 0, height: -shadowBlur * 0.25),
                          blur: shadowBlur,
                          color: CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.42))
            ctx.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 1))
            ctx.addPath(roundedPath)
            ctx.fillPath()
            ctx.restoreGState()
        }

        ctx.saveGState()
        ctx.addPath(roundedPath)
        ctx.clip()
        ctx.draw(image, in: imageRect)
        ctx.restoreGState()

        guard let out = ctx.makeImage() else { throw CaptureError.unableToRender }
        return out
    }

    private static func resize(_ image: CGImage, width: Int, height: Int, colorSpace: CGColorSpace) throws -> CGImage {
        guard let ctx = bitmap(width: width, height: height, colorSpace: colorSpace) else {
            throw CaptureError.unableToRender
        }
        ctx.interpolationQuality = .high
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        guard let out = ctx.makeImage() else { throw CaptureError.unableToRender }
        return out
    }

    // MARK: - Encoding & File I/O

    public static func loadNormalizedImage(from url: URL) throws -> CGImage {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let cgImage = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            throw CaptureError.invalidImage
        }
        let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        let orientationRaw = (props?[kCGImagePropertyOrientation] as? UInt32) ?? 1
        guard orientationRaw != 1 else { return cgImage }
        let ci = CIImage(cgImage: cgImage).oriented(forExifOrientation: Int32(orientationRaw))
        guard let normalized = ciContext.createCGImage(ci, from: ci.extent) else { return cgImage }
        return normalized
    }

    public static func encode(
        _ image: CGImage,
        format: ExportFormat,
        jpegQuality: CGFloat = 0.88,
        jpegBackground: CGColor = CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1)
    ) throws -> Data {
        switch format {
        case .png:
            return try pngData(image)
        case .jpeg:
            let flattened = try flattenForJPEG(image, background: jpegBackground)
            let data = NSMutableData()
            guard let dest = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else {
                throw CaptureError.unableToRender
            }
            CGImageDestinationAddImage(dest, flattened, [kCGImageDestinationLossyCompressionQuality: jpegQuality] as CFDictionary)
            guard CGImageDestinationFinalize(dest) else { throw CaptureError.unableToRender }
            return data as Data
        case .pdf:
            return try pdfData(image)
        }
    }

    public static func pngData(_ image: CGImage) throws -> Data {
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else {
            throw CaptureError.unableToRender
        }
        CGImageDestinationAddImage(dest, image, nil)
        guard CGImageDestinationFinalize(dest) else { throw CaptureError.unableToRender }
        return data as Data
    }

    private static func flattenForJPEG(_ image: CGImage, background: CGColor) throws -> CGImage {
        let cs = compatibleColorSpace(for: image)
        guard let ctx = CGContext(
            data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0,
            space: cs, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ) else { throw CaptureError.unableToRender }
        let rect = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        ctx.setFillColor(background)
        ctx.fill(rect)
        ctx.draw(image, in: rect)
        guard let out = ctx.makeImage() else { throw CaptureError.unableToRender }
        return out
    }

    /// Exports image as PDF; automatically slices tall scrolling screenshots across pages.
    private static func pdfData(_ image: CGImage) throws -> Data {
        let data = NSMutableData()
        guard let consumer = CGDataConsumer(data: data as CFMutableData) else {
            throw CaptureError.unableToRender
        }
        let imgW = CGFloat(image.width)
        let imgH = CGFloat(image.height)
        let maxPageHeight = imgW * 1.414 // A4 aspect ratio tiling for tall captures
        let shouldPaginate = imgH > maxPageHeight * 1.4
        let pageHeight = shouldPaginate ? maxPageHeight : imgH
        var mediaBox = CGRect(x: 0, y: 0, width: imgW, height: pageHeight)
        guard let ctx = CGContext(consumer: consumer, mediaBox: &mediaBox, nil) else {
            throw CaptureError.unableToRender
        }

        if shouldPaginate {
            var yOffset: CGFloat = 0
            while yOffset < imgH {
                let sliceH = min(pageHeight, imgH - yOffset)
                let box = CGRect(x: 0, y: 0, width: imgW, height: sliceH)
                if let slice = image.cropping(to: CGRect(x: 0, y: yOffset, width: imgW, height: sliceH)) {
                    ctx.beginPDFPage([kCGPDFContextMediaBox: NSValue(rect: box)] as CFDictionary)
                    ctx.draw(slice, in: box)
                    ctx.endPDFPage()
                }
                yOffset += sliceH
            }
        } else {
            ctx.beginPDFPage(nil)
            ctx.draw(image, in: mediaBox)
            ctx.endPDFPage()
        }
        ctx.closePDF()
        return data as Data
    }

    public static func formatFilename(template: String, date: Date = .now, appName: String? = nil) -> String {
        let dateFmt = DateFormatter()
        dateFmt.locale = Locale(identifier: "en_US_POSIX")
        dateFmt.dateFormat = "yyyy-MM-dd"
        let timeFmt = DateFormatter()
        timeFmt.locale = Locale(identifier: "en_US_POSIX")
        timeFmt.dateFormat = "HHmmss"

        let cleanApp = (appName ?? "")
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)

        var name = template
            .replacingOccurrences(of: "{date}", with: dateFmt.string(from: date))
            .replacingOccurrences(of: "{time}", with: timeFmt.string(from: date))
            .replacingOccurrences(of: "{app}", with: cleanApp.isEmpty ? L10n.t("屏幕", "Screen") : cleanApp)
            .trimmingCharacters(in: .whitespacesAndNewlines)

        if name.isEmpty {
            name = "\(L10n.appName) \(dateFmt.string(from: date)) \(timeFmt.string(from: date))"
        }
        return name
    }

    public static func compatibleColorSpace(for image: CGImage) -> CGColorSpace {
        if let cs = image.colorSpace, cs.model == .rgb, cs.supportsOutput {
            return cs
        }
        return CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
    }

    public static func bitmap(width: Int, height: Int, colorSpace: CGColorSpace) -> CGContext? {
        if let ctx = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: colorSpace, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) {
            return ctx
        }
        guard let fallback = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        return CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: fallback, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )
    }
}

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
