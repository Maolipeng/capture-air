import AppKit
import CaptureAirCore
import SwiftUI

/// Smooth spring-gliding segmented pill control for macOS Studio toolbars & filters.
struct AirSegmentedControl<Option: Hashable & Identifiable>: View {
    let options: [Option]
    let selection: Option
    let title: (Option) -> String
    var helpText: ((Option) -> String)? = nil
    var height: CGFloat = 24
    let onSelect: (Option) -> Void

    @Namespace private var pillNS
    @Environment(\.colorScheme) private var scheme
    @State private var hoveredID: Option.ID?

    var body: some View {
        HStack(spacing: 2) {
            ForEach(options) { option in
                let active = option == selection
                let hovered = hoveredID == option.id
                Button {
                    withAnimation(AirTheme.quickSpring) {
                        onSelect(option)
                    }
                } label: {
                    Text(title(option))
                        .font(.system(size: 12, weight: active ? .semibold : .medium))
                        .foregroundStyle(active ? AirTheme.glacialBlue : (hovered ? .primary : .secondary))
                        .padding(.horizontal, 9)
                        .frame(height: height)
                        .background {
                            if active {
                                RoundedRectangle(cornerRadius: 6.5, style: .continuous)
                                    .fill(scheme == .dark ? AirTheme.glacialBlue.opacity(0.24) : Color.white)
                                    .shadow(color: Color.black.opacity(scheme == .dark ? 0.25 : 0.09), radius: 2.5, y: 1)
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 6.5, style: .continuous)
                                            .strokeBorder(AirTheme.glacialBlue.opacity(scheme == .dark ? 0.45 : 0.22), lineWidth: 0.75)
                                    )
                                    .matchedGeometryEffect(id: "air-seg-pill", in: pillNS)
                            } else if hovered {
                                RoundedRectangle(cornerRadius: 6.5, style: .continuous)
                                    .fill(Color.primary.opacity(scheme == .dark ? 0.08 : 0.05))
                            }
                        }
                }
                .buttonStyle(.plain)
                .onHover { isIn in
                    withAnimation(AirTheme.gentleEase) {
                        hoveredID = isIn ? option.id : (hoveredID == option.id ? nil : hoveredID)
                    }
                }
                .help(helpText?(option) ?? title(option))
            }
        }
        .padding(2.5)
        .modifier(AirSegmentedTrayStyle(scheme: scheme))
    }
}

private struct AirSegmentedTrayStyle: ViewModifier {
    let scheme: ColorScheme

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: 8.5, style: .continuous)
        if AirGlassRuntime.shared.isLiquidGlassActive, #available(macOS 26.0, *) {
            content
                .glassEffect(.regular, in: shape)
        } else {
            content
                .background(AirTheme.trayFill(scheme), in: shape)
                .overlay(
                    shape.strokeBorder(Color.primary.opacity(scheme == .dark ? 0.08 : 0.05), lineWidth: 0.5)
                )
        }
    }
}

/// Tactile macOS icon button with smooth hover tint, press micro-scale, and selected pill state.
struct AirIconButton: View {
    let icon: String
    let title: String
    var isSelected: Bool = false
    var isDisabled: Bool = false
    var size: CGSize = CGSize(width: 34, height: 34)
    var iconSize: CGFloat? = nil
    var tint: Color = AirTheme.glacialBlue
    let action: () -> Void

    @Environment(\.colorScheme) private var scheme
    @State private var isHovered = false

    private var resolvedIconSize: CGFloat {
        iconSize ?? max(13.5, min(16.5, (size.height * 0.46).rounded()))
    }

    private var cornerRadius: CGFloat {
        size.height >= 33 ? 9 : 7
    }

    var body: some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: resolvedIconSize, weight: isSelected ? .semibold : .medium))
                .foregroundStyle(foregroundColor)
                .frame(width: size.width, height: size.height)
                .background(backgroundShape)
                .overlay {
                    if isSelected {
                        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                            .strokeBorder(Color.white.opacity(scheme == .dark ? 0.30 : 0.18), lineWidth: 0.75)
                    }
                }
                .contentShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        }
        .buttonStyle(AirPressButtonStyle())
        .disabled(isDisabled)
        .opacity(isDisabled ? 0.34 : 1)
        .onHover { hovering in
            withAnimation(AirTheme.gentleEase) { isHovered = hovering }
        }
        .help(title)
        .accessibilityLabel(title)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private var foregroundColor: Color {
        if isSelected { return AirTheme.activePillInk(scheme) }
        return AirTheme.floatingAdaptiveInk(scheme, emphasized: isHovered)
    }

    @ViewBuilder
    private var backgroundShape: some View {
        let useGlass = AirGlassRuntime.shared.isLiquidGlassActive
        if isSelected {
            let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            shape
                .fill(AirTheme.activePillFill(scheme))
                .overlay {
                    if useGlass {
                        shape.strokeBorder(AirTheme.glassSelectedBorder(scheme), lineWidth: 0.85)
                    }
                }
                .shadow(color: Color.black.opacity(scheme == .dark ? 0.24 : 0.14), radius: 2, y: 1)
        } else if isHovered && !isDisabled {
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .fill(useGlass
                    ? Color.white.opacity(scheme == .dark ? 0.16 : 0.36)
                    : Color.primary.opacity(scheme == .dark ? 0.14 : 0.08))
        } else {
            Color.clear
        }
    }
}

/// Signature Capture Air primary CTA button (crisp ice-blue on dark, rich high-contrast cobalt on light).
struct AirPrimaryCTA: View {
    let title: String
    var icon: String? = nil
    var height: CGFloat = 32
    var compact: Bool = false
    var iconOnly = false
    let action: () -> Void

    @Environment(\.colorScheme) private var scheme
    @State private var isHovered = false

    var body: some View {
        let fontSize: CGFloat = height >= 33 ? 14 : 13
        let iconSize: CGFloat = height >= 33 ? 13.5 : 12.5
        let radius: CGFloat = height >= 33 ? 9.5 : 8
        let showsOnlyIcon = iconOnly && icon != nil
        let useGlass = AirGlassRuntime.shared.isLiquidGlassActive
        Button(action: action) {
            HStack(spacing: 5) {
                if let icon {
                    Image(systemName: icon)
                        .font(.system(size: iconSize, weight: .semibold))
                }
                if !showsOnlyIcon {
                    Text(title)
                        .font(.system(size: fontSize, weight: .semibold))
                }
            }
            .foregroundStyle(useGlass ? Color.white : AirTheme.selectedPillInk(scheme))
            .padding(.horizontal, showsOnlyIcon ? 0 : (compact ? 13 : 15))
            .frame(width: showsOnlyIcon ? height : nil, height: height)
            .modifier(AirPrimaryCTABacking(
                radius: radius,
                useGlass: useGlass,
                scheme: scheme,
                isHovered: isHovered,
                fillGradient: fillGradient
            ))
        }
        .buttonStyle(AirPressButtonStyle())
        .accessibilityLabel(title)
        .onHover { hovering in
            withAnimation(AirTheme.gentleEase) { isHovered = hovering }
        }
    }

    private var fillGradient: LinearGradient {
        if scheme == .dark {
            let top = isHovered ? Color(red: 0.84, green: 0.93, blue: 1.0) : Color(red: 0.78, green: 0.90, blue: 1.0)
            let bot = isHovered ? Color(red: 0.68, green: 0.84, blue: 1.0) : Color(red: 0.62, green: 0.80, blue: 0.99)
            return LinearGradient(colors: [top, bot], startPoint: .top, endPoint: .bottom)
        } else {
            let top = isHovered ? Color(red: 0.04, green: 0.30, blue: 0.78) : Color(red: 0.06, green: 0.35, blue: 0.85)
            let bot = isHovered ? Color(red: 0.03, green: 0.23, blue: 0.68) : Color(red: 0.04, green: 0.28, blue: 0.75)
            return LinearGradient(colors: [top, bot], startPoint: .top, endPoint: .bottom)
        }
    }
}

private struct AirPrimaryCTABacking: ViewModifier {
    let radius: CGFloat
    let useGlass: Bool
    let scheme: ColorScheme
    let isHovered: Bool
    let fillGradient: LinearGradient

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        if useGlass, #available(macOS 26.0, *) {
            content
                .glassEffect(
                    .regular.tint(Color(red: 0.08, green: 0.46, blue: 0.98).opacity(scheme == .dark ? 0.72 : 0.88)).interactive(),
                    in: shape
                )
        } else {
            content
                .background(
                    shape
                        .fill(fillGradient)
                        .shadow(color: Color.black.opacity(isHovered ? 0.24 : 0.14), radius: isHovered ? 4 : 2, y: 1)
                )
                .overlay(
                    shape.strokeBorder(
                        LinearGradient(
                            colors: [Color.white.opacity(scheme == .dark ? 0.45 : 0.24), Color.white.opacity(0.05)],
                            startPoint: .top, endPoint: .bottom
                        ),
                        lineWidth: 0.75
                    )
                )
        }
    }
}

struct AirPressButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.95 : 1.0)
            .animation(AirTheme.quickSpring, value: configuration.isPressed)
    }
}

/// Always-active AppKit behind-window vibrancy so borderless nonactivating NSPanels
/// never degrade to flat muddy gray in either Light or Dark appearance, while passing
/// hit-testing through so window background dragging continues to work.
struct AirVisualEffectBacking: NSViewRepresentable {
    var material: NSVisualEffectView.Material = .popover

    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = PassiveVibrancyView()
        view.material = material
        view.blendingMode = .behindWindow
        view.state = .active
        return view
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {
        nsView.material = material
        nsView.state = .active
    }

    private final class PassiveVibrancyView: NSVisualEffectView {
        override var mouseDownCanMoveWindow: Bool { true }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
}

/// Transparent AppKit drag region that initiates native window dragging via `performDrag(with:)`,
/// working reliably on borderless `.nonactivatingPanel` SwiftUI floating windows even on first click.
/// Optionally handles double-click (e.g. to collapse/expand a floating HUD).
struct AirWindowDragArea: NSViewRepresentable {
    var onDoubleClick: (() -> Void)? = nil

    func makeNSView(context: Context) -> WindowDragNSView {
        let view = WindowDragNSView()
        view.onDoubleClick = onDoubleClick
        return view
    }

    func updateNSView(_ nsView: WindowDragNSView, context: Context) {
        nsView.onDoubleClick = onDoubleClick
    }

    final class WindowDragNSView: NSView {
        var onDoubleClick: (() -> Void)?
        override var mouseDownCanMoveWindow: Bool { true }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func mouseDown(with event: NSEvent) {
            if event.clickCount == 2, let onDoubleClick {
                onDoubleClick()
                return
            }
            window?.performDrag(with: event)
        }
    }
}

/// Visual 3-bar drag grip paired with native `AirWindowDragArea` for borderless floating HUDs.
struct AirPanelDragGrip: View {
    var height: CGFloat = 30
    var onDoubleClick: (() -> Void)? = nil
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        ZStack {
            AirWindowDragArea(onDoubleClick: onDoubleClick)
            Image(systemName: "line.3.horizontal")
                .rotationEffect(.degrees(90))
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(AirTheme.floatingInk(scheme).opacity(0.45))
                .allowsHitTesting(false)
        }
        .frame(width: 20, height: height)
        .help(L10n.t("拖动移动控制条（双击折叠/展开）", "Drag to move bar (double-click to collapse/expand)"))
    }
}

/// Refined frosted floating container with high-contrast Light/Dark glass,
/// specular hairline edge, and layered ambient shadow.
struct AirFloatingChrome<Content: View>: View {
    var cornerRadius: CGFloat = 14
    var padding: CGFloat = 10
    @ViewBuilder let content: Content

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        content
            .padding(padding)
            .airGlassSurface(in: shape, variant: .regular, interactive: false, includeBehindWindowBacking: true, shadowRadius: 16, shadowY: 6)
    }
}

/// Clean elevated inspector section replacing flat boxes with crisp macOS Studio depth.
struct AirInspectorSection<Content: View>: View {
    let title: String
    var icon: String? = nil
    @ViewBuilder let content: Content

    @Environment(\.colorScheme) private var scheme

    var body: some View {
        VStack(alignment: .leading, spacing: 11) {
            HStack(spacing: 7) {
                if let icon {
                    Image(systemName: icon)
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(AirTheme.glacialBlue)
                        .frame(width: 22, height: 22)
                        .background(AirTheme.glacialBlue.opacity(scheme == .dark ? 0.18 : 0.11), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                }
                Text(title)
                    .font(AirType.sectionTitle)
                    .foregroundStyle(.primary.opacity(0.90))
            }
            content
        }
        .padding(13)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(AirTheme.cardFill(scheme))
                .shadow(color: Color.black.opacity(scheme == .dark ? 0.22 : 0.05), radius: 4, y: 1)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(AirTheme.cardBorder(scheme), lineWidth: 0.9)
        )
    }
}

/// Interactive visual color dot palette (replaces plain text color menus).
struct AirColorSwatchGrid: View {
    let selected: AnnotationColor
    var colors: [AnnotationColor] = AnnotationColor.allCases
    var dotSize: CGFloat = 18
    var spacing: CGFloat = 7
    let onSelect: (AnnotationColor) -> Void

    @State private var hovered: AnnotationColor?

    var body: some View {
        HStack(spacing: spacing) {
            ForEach(colors) { color in
                let active = selected == color
                let isHovered = hovered == color
                Button {
                    withAnimation(AirTheme.quickSpring) {
                        onSelect(color)
                    }
                } label: {
                    ZStack {
                        Circle()
                            .fill(Color(nsColor: color.nsColor))
                            .frame(width: dotSize, height: dotSize)
                            .overlay(
                                Circle()
                                    .strokeBorder(
                                        Color.primary.opacity(color == .white ? 0.30 : 0.14),
                                        lineWidth: 1
                                    )
                            )
                            .scaleEffect(isHovered && !active ? 1.12 : 1.0)
                        if active {
                            Circle()
                                .strokeBorder(AirTheme.glacialBlue, lineWidth: 2)
                                .frame(width: dotSize + 6, height: dotSize + 6)
                        }
                    }
                    .frame(width: dotSize + 6, height: dotSize + 6)
                    .contentShape(Circle())
                }
                .buttonStyle(AirPressButtonStyle())
                .onHover { isIn in
                    withAnimation(AirTheme.gentleEase) {
                        hovered = isIn ? color : (hovered == color ? nil : hovered)
                    }
                }
                .help(color.title)
                .accessibilityLabel(color.title)
                .accessibilityAddTraits(active ? .isSelected : [])
            }
        }
    }
}

/// Keyboard shortcut keycap badge (e.g. ⌥⇧A) styled with subtle tactile depth.
struct AirKeycap: View {
    let text: String
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        Text(text)
            .font(.system(size: 12, weight: .semibold, design: .rounded))
            .padding(.horizontal, 8)
            .padding(.vertical, 3.5)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(scheme == .dark ? Color.white.opacity(0.09) : Color.white)
                    .shadow(color: Color.black.opacity(scheme == .dark ? 0.35 : 0.10), radius: 1, y: 1)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .strokeBorder(Color.primary.opacity(scheme == .dark ? 0.18 : 0.14), lineWidth: 0.75)
            )
    }
}

/// Pulsing live indicator dot for active recording / mirror sessions.
struct AirLiveDot: View {
    let color: Color
    var size: CGFloat = 8
    var pulsing: Bool = true
    @State private var pulse = false

    var body: some View {
        let halo = max(size + 6, size * 1.75)
        ZStack {
            if pulsing {
                Circle()
                    .fill(color.opacity(0.38))
                    .frame(width: halo, height: halo)
                    .scaleEffect(pulse ? 1.35 : 0.75)
                    .opacity(pulse ? 0 : 0.8)
            }
            Circle()
                .fill(color)
                .frame(width: size, height: size)
        }
        .frame(width: halo, height: halo)
        .onAppear {
            guard pulsing else { return }
            withAnimation(.easeOut(duration: 1.1).repeatForever(autoreverses: false)) {
                pulse = true
            }
        }
    }
}
