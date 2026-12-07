import AppKit
import CaptureAirCore
import SwiftUI

/// Capture Air native macOS visual language:
/// Glacial alpine blue accents, native vibrancy materials, subtle specular hairlines,
/// and responsive hover/press micro-interactions across Light and Dark appearances.
enum AirTheme {
    /// Adaptive glacial blue: bright sky-ice (#6BB8FF) in Dark Mode, deep legible cobalt (#0D5CD9) in Light Mode.
    static let glacialBlue = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(srgbRed: 0.42, green: 0.72, blue: 1.0, alpha: 1.0)
            : NSColor(srgbRed: 0.05, green: 0.36, blue: 0.85, alpha: 1.0)
    })

    /// Adaptive amber/orange for click-through, pause, and warning pills across Light and Dark appearances.
    static let adaptiveAmber = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(srgbRed: 1.0, green: 0.66, blue: 0.22, alpha: 1.0)
            : NSColor(srgbRed: 0.76, green: 0.35, blue: 0.0, alpha: 1.0)
    })

    static let iceAction = Color(red: 0.55, green: 0.76, blue: 1.0)
    static let iceActionHover = Color(red: 0.67, green: 0.84, blue: 1.0)
    static let iceActionInk = Color(red: 0.06, green: 0.14, blue: 0.24)
    static let deepHudFill = NSColor(srgbRed: 0.08, green: 0.12, blue: 0.19, alpha: 0.92)
    static let selectionBlue = NSColor(srgbRed: 0.37, green: 0.65, blue: 1.0, alpha: 1.0)

    static let quickSpring = Animation.spring(response: 0.24, dampingFraction: 0.80)
    static let smoothSpring = Animation.spring(response: 0.30, dampingFraction: 0.82)
    static let gentleEase = Animation.easeOut(duration: 0.16)

    /// Elevated neutral surface for cards inside Studio windows (crisp separation in Light & Dark).
    static func cardFill(_ scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color.white.opacity(0.055)
            : Color.white.opacity(0.82)
    }

    static func cardBorder(_ scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color.white.opacity(0.10)
            : Color.black.opacity(0.08)
    }

    static func trayFill(_ scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color.white.opacity(0.07)
            : Color.black.opacity(0.048)
    }
}

/// Comfortable macOS CJK + Latin typography scale (never drops prose/metadata below 12pt).
enum AirType {
    static let windowTitle = Font.system(size: 16, weight: .semibold)
    static let panelTitle = Font.system(size: 14.5, weight: .semibold)
    static let sectionTitle = Font.system(size: 13, weight: .semibold)
    static let body = Font.system(size: 13.5, weight: .regular)
    static let rowTitle = Font.system(size: 13.5, weight: .medium)
    static let control = Font.system(size: 12.5, weight: .medium)
    static let caption = Font.system(size: 12, weight: .regular)
    static let captionMedium = Font.system(size: 12, weight: .medium)
    static let badge = Font.system(size: 11.5, weight: .semibold)
}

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
        .background(AirTheme.trayFill(scheme), in: RoundedRectangle(cornerRadius: 8.5, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 8.5, style: .continuous)
                .strokeBorder(Color.primary.opacity(scheme == .dark ? 0.08 : 0.05), lineWidth: 0.5)
        )
    }
}

extension AirTheme {

    static func gradient(for preset: BackgroundPreset) -> LinearGradient {
        let colors = preset.gradientColors.map { Color(cgColor: $0) }
        if colors.isEmpty {
            return LinearGradient(colors: [Color.primary.opacity(0.06), Color.primary.opacity(0.14)],
                                  startPoint: .topLeading, endPoint: .bottomTrailing)
        }
        if colors.count == 1 {
            return LinearGradient(colors: [colors[0], colors[0]], startPoint: .topLeading, endPoint: .bottomTrailing)
        }
        return LinearGradient(colors: colors, startPoint: .topLeading, endPoint: .bottomTrailing)
    }

    @MainActor
    static func styleWindow(_ window: NSWindow, unifiedToolbar: Bool = false) {
        window.titlebarAppearsTransparent = unifiedToolbar
        window.isMovableByWindowBackground = false
        window.backgroundColor = .windowBackgroundColor
        if unifiedToolbar {
            window.toolbarStyle = .unified
        }
    }

    @MainActor private static let timeOnlyFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm"
        return f
    }()

    @MainActor private static let monthDayTimeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "M/d HH:mm"
        return f
    }()

    @MainActor private static let fullDateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy/M/d"
        return f
    }()

    /// Zero-timer static compact timestamp (avoids SwiftUI `Text(_, style: .relative)` 1-second re-renders).
    @MainActor
    static func compactTimestamp(_ date: Date, reference: Date = Date()) -> String {
        let cal = Calendar.current
        if cal.isDate(date, inSameDayAs: reference) {
            return timeOnlyFormatter.string(from: date)
        }
        if let yesterday = cal.date(byAdding: .day, value: -1, to: reference),
           cal.isDate(date, inSameDayAs: yesterday) {
            return "昨天 " + timeOnlyFormatter.string(from: date)
        }
        if cal.component(.year, from: date) == cal.component(.year, from: reference) {
            return monthDayTimeFormatter.string(from: date)
        }
        return fullDateFormatter.string(from: date)
    }
}

/// Tactile macOS icon button with smooth hover tint, press micro-scale, and selected pill state.
struct AirIconButton: View {
    let icon: String
    let title: String
    var isSelected: Bool = false
    var isDisabled: Bool = false
    var size: CGSize = CGSize(width: 30, height: 30)
    var tint: Color = AirTheme.glacialBlue
    let action: () -> Void

    @Environment(\.colorScheme) private var scheme
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 13.5, weight: isSelected ? .semibold : .medium))
                .foregroundStyle(foregroundColor)
                .frame(width: size.width, height: size.height)
                .background(backgroundShape)
                .overlay {
                    if isSelected {
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .strokeBorder(tint.opacity(scheme == .dark ? 0.52 : 0.38), lineWidth: 1)
                    }
                }
                .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
        }
        .buttonStyle(AirPressButtonStyle())
        .disabled(isDisabled)
        .opacity(isDisabled ? 0.36 : 1)
        .onHover { hovering in
            withAnimation(AirTheme.gentleEase) { isHovered = hovering }
        }
        .help(title)
        .accessibilityLabel(title)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private var foregroundColor: Color {
        if isSelected { return tint }
        return isHovered ? .primary : .primary.opacity(0.88)
    }

    @ViewBuilder
    private var backgroundShape: some View {
        if isSelected {
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(tint.opacity(scheme == .dark ? 0.24 : 0.14))
        } else if isHovered && !isDisabled {
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(Color.primary.opacity(scheme == .dark ? 0.12 : 0.08))
        } else {
            Color.clear
        }
    }
}

/// Signature Capture Air primary CTA button (crisp ice-blue on dark, rich azure on light).
struct AirPrimaryCTA: View {
    let title: String
    var icon: String? = nil
    var height: CGFloat = 30
    var compact: Bool = false
    let action: () -> Void

    @Environment(\.colorScheme) private var scheme
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                if let icon {
                    Image(systemName: icon)
                        .font(.system(size: 12, weight: .semibold))
                }
                Text(title)
                    .font(.system(size: 13, weight: .semibold))
            }
            .foregroundStyle(scheme == .dark ? AirTheme.iceActionInk : .white)
            .padding(.horizontal, compact ? 11 : 14)
            .frame(height: height)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(fillGradient)
                    .shadow(color: AirTheme.glacialBlue.opacity(isHovered ? 0.40 : 0.22), radius: isHovered ? 7 : 3.5, y: isHovered ? 2 : 1)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(
                        LinearGradient(
                            colors: [Color.white.opacity(scheme == .dark ? 0.48 : 0.34), Color.white.opacity(0.06)],
                            startPoint: .top, endPoint: .bottom
                        ),
                        lineWidth: 0.8
                    )
            )
        }
        .buttonStyle(AirPressButtonStyle())
        .onHover { hovering in
            withAnimation(AirTheme.gentleEase) { isHovered = hovering }
        }
    }

    private var fillGradient: LinearGradient {
        if scheme == .dark {
            let top = isHovered ? Color(red: 0.72, green: 0.87, blue: 1.0) : Color(red: 0.62, green: 0.81, blue: 1.0)
            let bot = isHovered ? Color(red: 0.54, green: 0.77, blue: 1.0) : Color(red: 0.46, green: 0.70, blue: 0.98)
            return LinearGradient(colors: [top, bot], startPoint: .top, endPoint: .bottom)
        } else {
            let top = isHovered ? Color(red: 0.14, green: 0.49, blue: 0.98) : Color(red: 0.18, green: 0.53, blue: 0.99)
            let bot = isHovered ? Color(red: 0.06, green: 0.36, blue: 0.86) : Color(red: 0.09, green: 0.41, blue: 0.90)
            return LinearGradient(colors: [top, bot], startPoint: .top, endPoint: .bottom)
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

/// Refined frosted floating container with high-contrast Light/Dark glass,
/// specular hairline edge, and layered ambient shadow.
struct AirFloatingChrome<Content: View>: View {
    var cornerRadius: CGFloat = 14
    var padding: CGFloat = 10
    @ViewBuilder let content: Content

    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        content
            .padding(padding)
            .background {
                ZStack {
                    AirVisualEffectBacking(material: .popover)
                    shape.fill(
                        scheme == .dark
                            ? Color(red: 0.11, green: 0.13, blue: 0.17).opacity(0.84)
                            : Color(red: 0.98, green: 0.985, blue: 0.995).opacity(0.93)
                    )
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
            .shadow(color: Color.black.opacity(scheme == .dark ? 0.48 : 0.18), radius: 16, y: 6)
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
    var pulsing: Bool = true
    @State private var pulse = false

    var body: some View {
        ZStack {
            if pulsing {
                Circle()
                    .fill(color.opacity(0.38))
                    .frame(width: 14, height: 14)
                    .scaleEffect(pulse ? 1.35 : 0.75)
                    .opacity(pulse ? 0 : 0.8)
            }
            Circle()
                .fill(color)
                .frame(width: 8, height: 8)
        }
        .frame(width: 14, height: 14)
        .onAppear {
            guard pulsing else { return }
            withAnimation(.easeOut(duration: 1.1).repeatForever(autoreverses: false)) {
                pulse = true
            }
        }
    }
}
