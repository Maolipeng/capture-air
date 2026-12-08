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

    static let iceAction = Color(red: 0.78, green: 0.90, blue: 1.0)
    static let iceActionHover = Color(red: 0.85, green: 0.94, blue: 1.0)
    static let iceActionInk = Color(red: 0.04, green: 0.10, blue: 0.22)

    /// High-contrast solid fill for active toolbar tabs & selected tool buttons (> 7:1 in Light, > 13:1 in Dark).
    static func selectedPillFill(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? iceAction : Color(red: 0.05, green: 0.33, blue: 0.82)
    }

    /// High-contrast ink paired with `selectedPillFill`.
    static func selectedPillInk(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? iceActionInk : .white
    }

    /// Crisp near-black / near-white primary ink for floating toolbars & HUDs.
    static func floatingInk(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? Color(red: 0.95, green: 0.97, blue: 1.0) : Color(red: 0.08, green: 0.10, blue: 0.14)
    }

    /// High-opacity frosted glass tint so floating toolbars never turn muddy gray over dark or bright screens.
    static func floatingSurfaceFill(_ scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color(red: 0.10, green: 0.12, blue: 0.16).opacity(0.94)
            : Color(red: 0.985, green: 0.99, blue: 1.0).opacity(0.95)
    }

    /// Crisp adaptive border for floating toolbars & HUD pills.
    static func floatingBorder(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? Color.white.opacity(0.20) : Color.black.opacity(0.14)
    }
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

    /// Unified macOS window Z-order hierarchy so Capture Air windows, popups, HUDs,
    /// and system file/alert dialogs stay cleanly above other apps and never occlude each other.
    enum WindowPriority {
        /// Tool / workspace windows (Studio Image Editor, Recording Studio, Library, Super Actions, Pins, Live Mirror).
        static let workspace = NSWindow.Level.floating
        /// Instant utility popups (OCR & Translate, AI Assistant, Settings, Recording Setup, Clipboard HUD & Orb).
        static let popup = NSWindow.Level.modalPanel
        /// Floating HUDs & drag cards (Quick Overlay, Toast, Countdown, Scroll/Recording controls).
        static let hud = NSWindow.Level.statusBar
        /// System file pickers (NSOpenPanel / NSSavePanel) and NSAlert modals — strictly above all popups & HUDs.
        static let modalDialog = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 1)
        /// Full-screen interactive overlays (Capture Canvas, Presentation Whiteboard, Recording Mouse Trail).
        static let overlay = NSWindow.Level.screenSaver
    }

    @MainActor
    static func styleWindow(
        _ window: NSWindow,
        unifiedToolbar: Bool = false,
        level: NSWindow.Level = WindowPriority.workspace
    ) {
        window.titlebarAppearsTransparent = unifiedToolbar
        window.isMovableByWindowBackground = false
        window.backgroundColor = .windowBackgroundColor
        if unifiedToolbar {
            window.toolbarStyle = .unified
        }
        applyPriority(to: window, level: level, joinAllSpaces: false)
    }

    @MainActor
    static func applyPriority(
        to window: NSWindow,
        level: NSWindow.Level,
        joinAllSpaces: Bool = false
    ) {
        window.level = level
        window.hidesOnDeactivate = false
        var behavior = window.collectionBehavior
        behavior.remove(.canJoinAllSpaces)
        behavior.remove(.moveToActiveSpace)
        behavior.insert(joinAllSpaces ? .canJoinAllSpaces : .moveToActiveSpace)
        behavior.insert(.fullScreenAuxiliary)
        window.collectionBehavior = behavior
    }

    /// Elevates and focuses a Capture Air window reliably even from a menu-bar (LSUIElement)
    /// context or global hotkey while another app or full-screen Space is active.
    @MainActor
    static func presentWindow(
        _ window: NSWindow,
        level: NSWindow.Level = WindowPriority.workspace,
        joinAllSpaces: Bool = false
    ) {
        applyPriority(to: window, level: level, joinAllSpaces: joinAllSpaces)
        if window.isMiniaturized {
            window.deminiaturize(nil)
        }
        window.orderFrontRegardless()
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
    }

    /// Presents an NSSavePanel / NSOpenPanel asynchronously above all normal apps and floating windows.
    @MainActor
    static func presentDialog(
        _ panel: NSSavePanel,
        completion: @escaping @MainActor (NSApplication.ModalResponse) -> Void
    ) {
        applyPriority(to: panel, level: WindowPriority.modalDialog, joinAllSpaces: false)
        NSApp.activate()
        panel.begin { response in
            Task { @MainActor in
                completion(response)
            }
        }
        panel.orderFrontRegardless()
    }

    /// Runs an NSSavePanel / NSOpenPanel modally above all normal apps and floating windows.
    @MainActor
    static func runModalDialog(_ panel: NSSavePanel) -> NSApplication.ModalResponse {
        applyPriority(to: panel, level: WindowPriority.modalDialog, joinAllSpaces: false)
        panel.orderFrontRegardless()
        NSApp.activate()
        panel.makeKeyAndOrderFront(nil)
        return panel.runModal()
    }

    /// Runs an NSAlert modally above all normal apps, workspace windows, popups, and HUDs.
    @MainActor
    @discardableResult
    static func runAlert(_ alert: NSAlert) -> NSApplication.ModalResponse {
        alert.layout()
        applyPriority(to: alert.window, level: WindowPriority.modalDialog, joinAllSpaces: false)
        alert.window.orderFrontRegardless()
        NSApp.activate()
        alert.window.makeKeyAndOrderFront(nil)
        return alert.runModal()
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
            return L10n.t("昨天 ", "Yesterday ") + timeOnlyFormatter.string(from: date)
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
        if isSelected { return AirTheme.selectedPillInk(scheme) }
        return isHovered ? AirTheme.floatingInk(scheme) : AirTheme.floatingInk(scheme).opacity(0.86)
    }

    @ViewBuilder
    private var backgroundShape: some View {
        if isSelected {
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .fill(AirTheme.selectedPillFill(scheme))
                .shadow(color: Color.black.opacity(scheme == .dark ? 0.24 : 0.14), radius: 2, y: 1)
        } else if isHovered && !isDisabled {
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .fill(Color.primary.opacity(scheme == .dark ? 0.14 : 0.08))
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
    let action: () -> Void

    @Environment(\.colorScheme) private var scheme
    @State private var isHovered = false

    var body: some View {
        let fontSize: CGFloat = height >= 33 ? 14 : 13
        let iconSize: CGFloat = height >= 33 ? 13.5 : 12.5
        let radius: CGFloat = height >= 33 ? 9.5 : 8
        Button(action: action) {
            HStack(spacing: 5) {
                if let icon {
                    Image(systemName: icon)
                        .font(.system(size: iconSize, weight: .semibold))
                }
                Text(title)
                    .font(.system(size: fontSize, weight: .semibold))
            }
            .foregroundStyle(AirTheme.selectedPillInk(scheme))
            .padding(.horizontal, compact ? 13 : 15)
            .frame(height: height)
            .background(
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .fill(fillGradient)
                    .shadow(color: Color.black.opacity(isHovered ? 0.24 : 0.14), radius: isHovered ? 4 : 2, y: 1)
            )
            .overlay(
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .strokeBorder(
                        LinearGradient(
                            colors: [Color.white.opacity(scheme == .dark ? 0.45 : 0.24), Color.white.opacity(0.05)],
                            startPoint: .top, endPoint: .bottom
                        ),
                        lineWidth: 0.75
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

extension AirTheme {
    /// Smoothly resizes a floating HUD panel while anchoring to the nearest horizontal edge
    /// and preserving its top edge inside the visible screen area.
    @MainActor
    static func resizeFloatingPanel(_ panel: NSPanel, to newSize: CGSize, margin: CGFloat = 10) {
        let current = panel.frame
        let screen = NSScreen.screens.first(where: { $0.frame.intersects(current) }) ?? NSScreen.main
        let visible = screen?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1280, height: 800)
        let anchorRight = current.midX >= visible.midX
        let rawX = anchorRight ? current.maxX - newSize.width : current.minX
        let rawY = current.maxY - newSize.height
        let x = min(max(visible.minX + margin, rawX), max(visible.minX + margin, visible.maxX - newSize.width - margin))
        let y = min(max(visible.minY + margin, rawY), max(visible.minY + margin, visible.maxY - newSize.height - margin))
        let target = CGRect(x: x.rounded(), y: y.rounded(), width: newSize.width, height: newSize.height)
        panel.contentView?.frame = CGRect(origin: .zero, size: newSize)
        panel.setFrame(target, display: true)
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
