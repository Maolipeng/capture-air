import AppKit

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
