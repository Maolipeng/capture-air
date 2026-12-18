import AppKit
import CaptureAirCore
import Observation
import SwiftUI

/// User-selectable surface material style supporting macOS 14/15 fallback and macOS 26+ Liquid Glass.
enum VisualSurfaceStyle: String, CaseIterable, Identifiable {
    case auto
    case liquidGlass
    case classic

    var id: String { rawValue }

    var title: String {
        switch self {
        case .auto: L10n.t("自动", "Auto")
        case .liquidGlass: L10n.t("液态玻璃", "Liquid Glass")
        case .classic: L10n.t("经典磨砂", "Classic")
        }
    }
}

/// Live runtime policy that determines whether native macOS 26+ Liquid Glass is active,
/// respecting OS version, hardware tier, Reduce Transparency accessibility, and Low Power Mode.
@MainActor
@Observable
final class AirGlassRuntime {
    static let shared = AirGlassRuntime()

    var style: VisualSurfaceStyle = .auto
    private(set) var reduceTransparency: Bool
    private(set) var lowPowerMode: Bool

    @ObservationIgnored private var workspaceObserver: NSObjectProtocol?
    @ObservationIgnored private var powerObserver: NSObjectProtocol?

    static var isSystemSupported: Bool {
        if #available(macOS 26.0, *) {
            return true
        }
        return false
    }

    static var isHardwareRecommended: Bool {
        #if arch(arm64)
        return true
        #else
        return ProcessInfo.processInfo.physicalMemory >= 16 * 1024 * 1024 * 1024
        #endif
    }

    var isLiquidGlassActive: Bool {
        guard Self.isSystemSupported, !reduceTransparency else { return false }
        switch style {
        case .classic:
            return false
        case .liquidGlass:
            return true
        case .auto:
            return !lowPowerMode && Self.isHardwareRecommended
        }
    }

    /// AppKit hosts are not SwiftUI observers. Rebuild them only on effective material changes.
    func observeMaterial<Owner: AnyObject & Sendable>(
        of owner: Owner, onChange: @escaping @MainActor (Owner) -> Void
    ) {
        let current = isLiquidGlassActive
        withObservationTracking {
            _ = isLiquidGlassActive
        } onChange: { [weak owner] in
            Task { @MainActor [weak owner] in
                guard let owner else { return }
                let runtime = AirGlassRuntime.shared
                runtime.observeMaterial(of: owner, onChange: onChange)
                if current != runtime.isLiquidGlassActive { onChange(owner) }
            }
        }
    }

    var statusSummary: String {
        if !Self.isSystemSupported {
            return L10n.t(
                "当前生效：经典磨砂（液态玻璃需要 macOS 26 及以上系统）",
                "Active: Classic Frosted (Liquid Glass requires macOS 26 or later)"
            )
        }
        if reduceTransparency {
            return L10n.t(
                "当前生效：经典磨砂（系统已开启「降低透明度」辅助功能）",
                "Active: Classic Frosted (Reduce Transparency is enabled in System Settings)"
            )
        }
        switch style {
        case .classic:
            return L10n.t(
                "当前生效：经典磨砂（高对比度、低 GPU 占用）",
                "Active: Classic Frosted (high contrast, lower GPU overhead)"
            )
        case .liquidGlass:
            return L10n.t(
                "当前生效：原生液态玻璃（悬浮工具栏、浮窗与控件已启用光学折射）",
                "Active: Native Liquid Glass (floating HUDs, toolbars, and controls)"
            )
        case .auto:
            if lowPowerMode {
                return L10n.t(
                    "当前生效：经典磨砂（低电量模式已自动降级，退出后恢复液态玻璃）",
                    "Active: Classic Frosted (auto-reduced in Low Power Mode)"
                )
            }
            if !Self.isHardwareRecommended {
                return L10n.t(
                    "当前生效：经典磨砂（当前硬件默认优先流畅度，可手动切换为液态玻璃）",
                    "Active: Classic Frosted (prioritizing smoothness on this Mac; you can switch manually)"
                )
            }
            return L10n.t(
                "当前生效：原生液态玻璃（已根据系统版本与硬件自动启用）",
                "Active: Native Liquid Glass (enabled automatically for this Mac)"
            )
        }
    }

    private init() {
        reduceTransparency = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
        lowPowerMode = ProcessInfo.processInfo.isLowPowerModeEnabled
        workspaceObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.reduceTransparency = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
            }
        }
        powerObserver = NotificationCenter.default.addObserver(
            forName: .NSProcessInfoPowerStateDidChange,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.lowPowerMode = ProcessInfo.processInfo.isLowPowerModeEnabled
            }
        }
    }
}

enum AirGlassVariant {
    case regular
    case clear
}

/// Groups neighboring Liquid Glass surfaces on macOS 26+ so they can optically blend and morph;
/// passes content through unchanged on macOS 14/15 or Classic mode.
struct AirGlassContainer<Content: View>: View {
    var spacing: CGFloat = 10
    @ViewBuilder let content: Content

    var body: some View {
        let useGlass = AirGlassRuntime.shared.isLiquidGlassActive
        if useGlass, #available(macOS 26.0, *) {
            GlassEffectContainer(spacing: spacing) {
                content
            }
        } else {
            content
        }
    }
}

private struct AirGlassSurfaceModifier<S: InsettableShape>: ViewModifier {
    let shape: S
    let variant: AirGlassVariant
    let interactive: Bool
    let tint: Color?
    let includeBehindWindowBacking: Bool
    let shadowRadius: CGFloat
    let shadowY: CGFloat

    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast

    func body(content: Content) -> some View {
        let useGlass = AirGlassRuntime.shared.isLiquidGlassActive
        if useGlass, #available(macOS 26.0, *) {
            let base: Glass = variant == .clear
                ? (tint.map { .clear.tint($0) } ?? .clear)
                : (tint.map { .regular.tint($0) } ?? .regular)
            let resolved = interactive ? base.interactive() : base
            content
                .glassEffect(resolved, in: shape)
                .overlay {
                    if contrast == .increased {
                        shape.strokeBorder(AirTheme.floatingBorder(scheme), lineWidth: 0.75)
                            .allowsHitTesting(false)
                    }
                }
                .shadow(
                    color: shadowRadius > 0 ? Color.black.opacity(scheme == .dark ? 0.34 : 0.14) : .clear,
                    radius: shadowRadius * 0.75,
                    y: shadowY * 0.75
                )
        } else {
            content
                .background {
                    ZStack {
                        if includeBehindWindowBacking {
                            AirVisualEffectBacking(material: .popover)
                        }
                        shape.fill(AirTheme.floatingSurfaceFill(scheme))
                    }
                    .clipShape(shape)
                }
                .overlay(
                    shape
                        .strokeBorder(
                            LinearGradient(
                                colors: [
                                    Color.white.opacity(scheme == .dark ? 0.24 : 0.85),
                                    Color.primary.opacity(scheme == .dark ? 0.12 : 0.14)
                                ],
                                startPoint: .top, endPoint: .bottom
                            ),
                            lineWidth: 1
                        )
                )
                .shadow(
                    color: shadowRadius > 0 ? Color.black.opacity(scheme == .dark ? 0.48 : 0.18) : .clear,
                    radius: shadowRadius,
                    y: shadowY
                )
        }
    }
}

extension AirTheme {
    static let iceHighlight = Color(red: 0.87, green: 0.97, blue: 1)

    static func dockBacking(_ scheme: ColorScheme, increased: Bool, control: Bool = false) -> Color {
        if increased { return neutralGlassBacking(scheme).opacity(0.82) }
        let tint = scheme == .dark ? Color(red: 0.23, green: 0.29, blue: 0.35) : Color.white
        return tint.opacity(control ? 0.20 : 0.24)
    }

    static func dockInk(_ scheme: ColorScheme, selected: Bool) -> Color {
        guard selected else { return floatingInk(scheme) }
        return scheme == .dark ? iceHighlight : Color(red: 0.04, green: 0.22, blue: 0.42)
    }

    static func neutralGlassBacking(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? Color(red: 0.098, green: 0.141, blue: 0.18) : Color(red: 0.949, green: 0.969, blue: 0.98)
    }

    static func readableGlassBacking(_ scheme: ColorScheme, increased: Bool) -> Color {
        neutralGlassBacking(scheme).opacity(scheme == .dark ? (increased ? 0.89 : 0.74) : (increased ? 0.94 : 0.81))
    }

    /// Crisp foreground ink for unselected text/icons on floating toolbars.
    /// Avoids vibrancy wash-out on Liquid Glass by pairing solid high-contrast ink with adaptive surface appearance.
    @MainActor
    static func floatingAdaptiveInk(_ scheme: ColorScheme, emphasized: Bool = true) -> Color {
        emphasized ? floatingInk(scheme) : floatingInk(scheme).opacity(0.86)
    }

    static func glassRim(_ scheme: ColorScheme) -> LinearGradient {
        LinearGradient(
            stops: [
                .init(color: .white.opacity(scheme == .dark ? 0.44 : 0.72), location: 0),
                .init(color: .clear, location: 0.44),
                .init(color: .clear, location: 0.62),
                .init(color: (scheme == .dark ? Color.white : Color.black).opacity(0.18), location: 1)
            ],
            startPoint: .topLeading, endPoint: .bottomTrailing
        )
    }

    @MainActor
    static func activePillFill(_ scheme: ColorScheme) -> Color {
        AirGlassRuntime.shared.isLiquidGlassActive
            ? Color.primary.opacity(scheme == .dark ? 0.13 : 0.09)
            : selectedPillFill(scheme)
    }

    @MainActor
    static func activePillInk(_ scheme: ColorScheme) -> Color {
        AirGlassRuntime.shared.isLiquidGlassActive ? floatingInk(scheme) : selectedPillInk(scheme)
    }

    /// Adaptive tint for AppKit `NSGlassEffectView` overlays on top of arbitrary desktop wallpapers.
    @MainActor
    static func appKitGlassTint(for appearance: NSAppearance? = nil) -> NSColor {
        let match = (appearance ?? NSApp?.effectiveAppearance)?.bestMatch(from: [.darkAqua, .aqua])
        if match == .darkAqua {
            return NSColor(srgbRed: 0.10, green: 0.11, blue: 0.12, alpha: 0.12)
        }
        return NSColor(srgbRed: 0.96, green: 0.97, blue: 0.98, alpha: 0.12)
    }
}

extension View {
    @ViewBuilder
    func airToolGroup(_ scheme: ColorScheme, radius: CGFloat = 9) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        if AirGlassRuntime.shared.isLiquidGlassActive {
            background {
                shape.fill(LinearGradient(colors: [
                    AirTheme.iceHighlight.opacity(scheme == .dark ? 0.105 : 0.33),
                    AirTheme.glacialBlue.opacity(scheme == .dark ? 0.045 : 0.065)
                ], startPoint: .top, endPoint: .bottom))
                .overlay { shape.strokeBorder(AirTheme.glassRim(scheme), lineWidth: 0.8) }
                .shadow(color: .black.opacity(scheme == .dark ? 0.15 : 0.06), radius: 2, y: 1)
            }
        } else {
            background(AirTheme.trayFill(scheme), in: shape)
        }
    }

    /// Adds a clean translucent selection lens without nesting Liquid Glass inside Liquid Glass.
    @ViewBuilder
    func airSelectionLens<S: InsettableShape>(
        active: Bool, in shape: S, scheme: ColorScheme, fallback: Color? = nil,
        namespace: Namespace.ID? = nil
    ) -> some View {
        if active {
            if AirGlassRuntime.shared.isLiquidGlassActive, #available(macOS 26.0, *) {
                background {
                    let lens = shape
                        .fill(LinearGradient(
                            colors: [
                                AirTheme.iceHighlight.opacity(scheme == .dark ? 0.22 : 0.42),
                                AirTheme.glacialBlue.opacity(scheme == .dark ? 0.14 : 0.16)
                            ],
                            startPoint: .top, endPoint: .bottom
                        ))
                        .overlay {
                            shape.strokeBorder(
                                Color.white.opacity(scheme == .dark ? 0.22 : 0.65),
                                lineWidth: 0.75
                            )
                        }
                        .shadow(color: .black.opacity(scheme == .dark ? 0.18 : 0.07), radius: 2, y: 1)
                        .allowsHitTesting(false)
                    if let namespace {
                        lens.matchedGeometryEffect(id: "SelectionLens", in: namespace)
                    } else {
                        lens
                    }
                }
            } else {
                background(fallback ?? AirTheme.selectedPillFill(scheme), in: shape)
            }
        } else {
            self
        }
    }

    /// Applies native macOS 26+ Liquid Glass when active, falling back seamlessly to Capture Air's
    /// high-contrast frosted chrome on macOS 14/15 or Classic mode.
    func airGlassSurface<S: InsettableShape>(
        in shape: S,
        variant: AirGlassVariant = .regular,
        interactive: Bool = false,
        tint: Color? = nil,
        includeBehindWindowBacking: Bool = true,
        shadowRadius: CGFloat = 16,
        shadowY: CGFloat = 6
    ) -> some View {
        modifier(AirGlassSurfaceModifier(
            shape: shape,
            variant: variant,
            interactive: interactive,
            tint: tint,
            includeBehindWindowBacking: includeBehindWindowBacking,
            shadowRadius: shadowRadius,
            shadowY: shadowY
        ))
    }

    /// Applies a native bar material for fixed workspace headers, toolbars, and status bars,
    /// keeping Liquid Glass reserved for true floating controls and rails.
    func airGlassBar(fallback: Material = .bar) -> some View {
        background(fallback)
    }

    /// Associates a Liquid Glass element with a morphing ID inside an `AirGlassContainer` on macOS 26+.
    @ViewBuilder
    func airGlassID<ID: Hashable & Sendable>(_ id: ID, in namespace: Namespace.ID) -> some View {
        if AirGlassRuntime.shared.isLiquidGlassActive, #available(macOS 26.0, *) {
            glassEffectID(id, in: namespace)
        } else {
            self
        }
    }
}

extension AirTheme {
    /// Builds a floating AppKit container using native `NSGlassEffectView` on macOS 26+ (when Liquid Glass
    /// is active) or `NSVisualEffectView` on macOS 14/15 and Classic mode.
    @MainActor
    static func makeAppKitFloatingContainer(
        content: NSView,
        cornerRadius: CGFloat,
        material: NSVisualEffectView.Material = .hudWindow,
        blendingMode: NSVisualEffectView.BlendingMode = .withinWindow,
        appearance: NSAppearance? = nil
    ) -> NSView {
        if AirGlassRuntime.shared.isLiquidGlassActive, #available(macOS 26.0, *) {
            let glass = NSGlassEffectView()
            glass.cornerRadius = cornerRadius
            glass.style = .regular
            glass.tintColor = appKitGlassTint(for: appearance)
            if let appearance {
                glass.appearance = appearance
            }
            glass.contentView = content
            return glass
        }

        let bar = NSVisualEffectView()
        bar.material = material
        bar.blendingMode = blendingMode
        bar.state = .active
        if let appearance {
            bar.appearance = appearance
        }
        bar.wantsLayer = true
        bar.layer?.cornerRadius = cornerRadius
        bar.layer?.masksToBounds = true
        bar.layer?.borderWidth = 0.75
        bar.layer?.borderColor = NSColor.white.withAlphaComponent(0.22).cgColor
        content.translatesAutoresizingMaskIntoConstraints = false
        bar.addSubview(content)
        NSLayoutConstraint.activate([
            content.leadingAnchor.constraint(equalTo: bar.leadingAnchor),
            content.trailingAnchor.constraint(equalTo: bar.trailingAnchor),
            content.topAnchor.constraint(equalTo: bar.topAnchor),
            content.bottomAnchor.constraint(equalTo: bar.bottomAnchor)
        ])
        return bar
    }
}
