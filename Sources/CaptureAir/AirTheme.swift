import AppKit
import CaptureAirCore
import SwiftUI

/// Capture Air's neutral surfaces, cool accents, and adaptive foreground colors.
enum AirTheme {
    static let glacialBlue = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(srgbRed: 0.59, green: 0.81, blue: 0.86, alpha: 1)
            : NSColor(srgbRed: 0.13, green: 0.38, blue: 0.44, alpha: 1)
    })

    static let controlTint = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(srgbRed: 0.25, green: 0.43, blue: 0.47, alpha: 1)
            : NSColor(srgbRed: 0.16, green: 0.36, blue: 0.41, alpha: 1)
    })

    /// Adaptive amber/orange for click-through, pause, and warning pills across Light and Dark appearances.
    static let adaptiveAmber = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(srgbRed: 1.0, green: 0.66, blue: 0.22, alpha: 1.0)
            : NSColor(srgbRed: 0.76, green: 0.35, blue: 0.0, alpha: 1.0)
    })

    /// Semantic emerald green for confirm actions in editing toolbars across Light and Dark appearances.
    static let confirmGreen = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(srgbRed: 0.24, green: 0.82, blue: 0.46, alpha: 1.0)
            : NSColor(srgbRed: 0.10, green: 0.56, blue: 0.27, alpha: 1.0)
    })

    /// High-contrast green ink for Liquid Glass confirm controls.
    static func confirmInk(_ scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color(red: 0.44, green: 0.94, blue: 0.60)
            : Color(red: 0.05, green: 0.42, blue: 0.19)
    }

    /// Semantic red for cancel actions in editing toolbars across Light and Dark appearances.
    static let cancelRed = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(srgbRed: 1.0, green: 0.42, blue: 0.40, alpha: 1.0)
            : NSColor(srgbRed: 0.80, green: 0.15, blue: 0.16, alpha: 1.0)
    })

    /// Crisp adaptive red ink for cancel icon/text buttons.
    static func cancelInk(_ scheme: ColorScheme, emphasized: Bool = false) -> Color {
        if scheme == .dark {
            return emphasized
                ? Color(red: 1.0, green: 0.52, blue: 0.50)
                : Color(red: 1.0, green: 0.42, blue: 0.40)
        } else {
            return emphasized
                ? Color(red: 0.70, green: 0.09, blue: 0.11)
                : Color(red: 0.80, green: 0.15, blue: 0.16)
        }
    }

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
    static let deepHudFill = NSColor(srgbRed: 0.09, green: 0.10, blue: 0.12, alpha: 0.92)
    static let selectionBlue = NSColor(srgbRed: 0.37, green: 0.65, blue: 1.0, alpha: 1.0)

    static let workspaceBackground = NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(srgbRed: 0.10, green: 0.11, blue: 0.12, alpha: 1)
            : NSColor(srgbRed: 0.95, green: 0.96, blue: 0.97, alpha: 1)
    }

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

    /// Normal workspace windows follow macOS app stacking. Floating tools and
    /// capture overlays use their own levels so they remain usable over other apps.
    enum WindowPriority {
        static let workspace = NSWindow.Level.normal
        /// Floating clipboard panel and orb.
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
        window.backgroundColor = workspaceBackground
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

    /// Brings a window forward when opened from the menu bar or a global shortcut.
    @MainActor private static weak var pendingWindow: NSWindow?
    @MainActor private static var presentationDeadline: ContinuousClock.Instant?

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
        if NSApp.isActive, RunLoop.current.currentMode != .eventTracking {
            pendingWindow = nil
            presentationDeadline = nil
            window.makeKeyAndOrderFront(nil)
            return
        }
        pendingWindow = window
        presentationDeadline = ContinuousClock.now.advanced(by: .seconds(1))
        NSApp.activate()
        finishWindowPresentation()
    }

    @MainActor
    static func finishWindowPresentation() {
        // Native menus can still be tracking when their action runs. Set the key
        // window in the default run-loop mode, once AppKit has activated the app.
        RunLoop.main.perform(inModes: [.default]) {
            MainActor.assumeIsolated {
                guard let deadline = presentationDeadline, ContinuousClock.now < deadline else {
                    pendingWindow = nil
                    presentationDeadline = nil
                    return
                }
                guard NSApp.isActive, let window = pendingWindow, window.isVisible, !window.isMiniaturized else { return }
                pendingWindow = nil
                presentationDeadline = nil
                window.makeKeyAndOrderFront(nil)
            }
        }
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
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion || !panel.isVisible {
            panel.setFrame(target, display: true)
        } else {
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.18
                ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
                panel.animator().setFrame(target, display: true)
            }
        }
    }
}
