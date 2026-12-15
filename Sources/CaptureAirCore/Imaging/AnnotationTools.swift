import AppKit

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
    case move, arrow, line, rectangle, ellipse, brush, highlighter, text, callout, stepNumber, stamp, loupe, spotlight, blur, mosaic, solidRedact, backgroundErase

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
        case .backgroundErase: L10n.t("局部擦除（背景填充）", "Smart Erase (Background Fill)")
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
        case .backgroundErase: "eraser.fill"
        }
    }

    public static let primaryTools: [AnnotationTool] = [.move, .arrow, .line, .rectangle, .ellipse, .brush, .text, .callout, .stepNumber, .stamp]
    public static let secondaryTools: [AnnotationTool] = [.highlighter, .loupe, .spotlight, .blur, .mosaic, .solidRedact, .backgroundErase]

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
        case .move, .spotlight, .loupe, .blur, .mosaic, .backgroundErase: false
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
        case .backgroundErase: L10n.t("框选局部杂物（如悬浮箭头），自动采样周边背景色无缝擦除", "Drag over stray icons or arrows to seamlessly fill with surrounding background")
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
