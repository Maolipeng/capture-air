import AppKit
import ApplicationServices
import Carbon
import CaptureAirCore
import SwiftUI

@MainActor
private final class ClipboardHUDPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

@MainActor
private final class ClipboardOrbPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

@MainActor
final class ClipboardFloatingController {
    let model: ClipboardFloatingModel
    private var panel: ClipboardHUDPanel?
    private var orbPanel: ClipboardOrbPanel?
    private var previousApp: NSRunningApplication?
    private var outsideClickMonitor: Any?
    private var localKeyMonitor: Any?
    /// Once the user explicitly minimizes into a floating orb, clicking outside or pasting
    /// while unpinned folds back into the orb instead of dismissing it completely.
    private var keepsOrbWhenDismissed = false

    private static let defaultExpandedSize = CGSize(width: 392, height: 520)
    private static let minExpandedSize = CGSize(width: 340, height: 320)
    private static let maxExpandedSize = CGSize(width: 780, height: 960)
    private static let minimizedSize = CGSize(width: 48, height: 48)
    private var rememberedExpandedSize = CGSize(width: 392, height: 520)

    var isVisible: Bool { panel?.isVisible == true || orbPanel?.isVisible == true }

    init(store: LibraryStore, preferences: AppPreferences, monitor: ClipboardMonitor) {
        self.model = ClipboardFloatingModel(store: store, preferences: preferences, monitor: monitor)
        self.model.onAutoPaste = { [weak self] in self?.performAutoPaste() }
        self.model.onToggleMinimize = { [weak self] in self?.toggleMinimize() }
        self.model.onClose = { [weak self] in self?.hide() }
    }

    func reloadIfVisible() {
        guard panel?.isVisible == true else { return }
        model.reload()
    }

    func toggle() {
        if orbPanel?.isVisible == true {
            setMinimized(false)
        } else if panel?.isVisible == true {
            if keepsOrbWhenDismissed {
                setMinimized(true)
            } else {
                hide()
            }
        } else {
            show()
        }
    }

    func toggleMinimize() {
        setMinimized(!model.isMinimized)
    }

    func setMinimized(_ minimized: Bool) {
        if minimized {
            guard let p = panel else { return }
            let current = p.frame
            if p.isVisible {
                rememberExpandedSize(from: current.size)
            }
            keepsOrbWhenDismissed = true
            model.editingEntry = nil
            model.isMinimized = true

            let screen = NSScreen.screens.first(where: { $0.frame.intersects(current) }) ?? NSScreen.main
            let vis = screen?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1280, height: 800)
            let anchorRight = current.midX >= vis.midX
            let s = Self.minimizedSize
            let rawX = anchorRight ? current.maxX - s.width : current.minX
            let rawY = current.maxY - s.height
            let orbRect = Self.clampedRect(origin: CGPoint(x: rawX, y: rawY), size: s, visible: vis, margin: 10)

            let orb = ensureOrbPanel(frame: orbRect)
            orb.setFrame(orbRect, display: true)
            orb.hidesOnDeactivate = false
            orb.level = AirTheme.WindowPriority.popup

            removeMonitors()
            p.orderOut(nil)
            orb.orderFrontRegardless()
        } else {
            captureFrontmostApp()
            model.needsAccessibilityPrompt = false
            model.reload()
            model.isMinimized = false

            let anchorFrame = orbPanel?.frame ?? panel?.frame ?? CGRect(origin: NSEvent.mouseLocation, size: Self.minimizedSize)
            let screen = NSScreen.screens.first(where: { $0.frame.intersects(anchorFrame) }) ?? NSScreen.main
            let vis = screen?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1280, height: 800)
            let anchorRight = anchorFrame.midX >= vis.midX
            let s = fittedExpandedSize(for: vis)
            let rawX = anchorRight ? anchorFrame.maxX - s.width : anchorFrame.minX
            let rawY = anchorFrame.maxY - s.height
            let rect = Self.clampedRect(origin: CGPoint(x: rawX, y: rawY), size: s, visible: vis, margin: 12)

            let p = ensureExpandedPanel(frame: rect)
            p.setFrame(rect, display: true)
            p.hidesOnDeactivate = false
            p.level = AirTheme.WindowPriority.popup

            orbPanel?.orderOut(nil)
            p.orderFrontRegardless()
            installMonitors()
        }
    }

    private func rememberExpandedSize(from size: CGSize) {
        guard size.width >= Self.minExpandedSize.width,
              size.height >= Self.minExpandedSize.height else { return }
        rememberedExpandedSize = CGSize(
            width: min(max(size.width, Self.minExpandedSize.width), Self.maxExpandedSize.width).rounded(),
            height: min(max(size.height, Self.minExpandedSize.height), Self.maxExpandedSize.height).rounded()
        )
    }

    private func fittedExpandedSize(for visible: CGRect) -> CGSize {
        let maxW = max(Self.minExpandedSize.width, min(Self.maxExpandedSize.width, visible.width - 24))
        let maxH = max(Self.minExpandedSize.height, min(Self.maxExpandedSize.height, visible.height - 24))
        return CGSize(
            width: min(max(rememberedExpandedSize.width, Self.minExpandedSize.width), maxW).rounded(),
            height: min(max(rememberedExpandedSize.height, Self.minExpandedSize.height), maxH).rounded()
        )
    }

    private func captureFrontmostApp() {
        let front = NSWorkspace.shared.frontmostApplication
        if front?.processIdentifier != ProcessInfo.processInfo.processIdentifier {
            previousApp = front
        }
    }

    private func ensureExpandedPanel(frame rect: CGRect) -> ClipboardHUDPanel {
        if let existing = panel { return existing }
        let created = ClipboardHUDPanel(
            contentRect: rect,
            styleMask: [.borderless, .nonactivatingPanel, .resizable],
            backing: .buffered, defer: false
        )
        created.backgroundColor = .clear
        created.isOpaque = false
        created.hasShadow = true
        created.isFloatingPanel = true
        created.isMovable = true
        created.isMovableByWindowBackground = true
        created.minSize = Self.minExpandedSize
        created.maxSize = Self.maxExpandedSize
        created.level = AirTheme.WindowPriority.popup
        created.isReleasedWhenClosed = false
        created.hidesOnDeactivate = false
        created.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]

        let host = NSHostingView(rootView: ClipboardFloatingView(model: model))
        host.sizingOptions = []
        host.autoresizingMask = [.width, .height]
        host.frame = CGRect(origin: .zero, size: rect.size)
        created.contentView = host
        created.setFrame(rect, display: true)
        panel = created
        return created
    }

    private func ensureOrbPanel(frame rect: CGRect) -> ClipboardOrbPanel {
        if let existing = orbPanel { return existing }
        let created = ClipboardOrbPanel(
            contentRect: rect,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered, defer: false
        )
        created.backgroundColor = .clear
        created.isOpaque = false
        created.hasShadow = true
        created.isFloatingPanel = true
        created.isMovable = true
        created.isMovableByWindowBackground = false
        created.level = AirTheme.WindowPriority.popup
        created.isReleasedWhenClosed = false
        created.hidesOnDeactivate = false
        created.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]

        let host = NSHostingView(rootView: ClipboardMinimizedOrbView(model: model))
        host.sizingOptions = []
        host.frame = CGRect(origin: .zero, size: rect.size)
        created.contentView = host
        created.setFrame(rect, display: true)
        orbPanel = created
        return created
    }

    func show() {
        captureFrontmostApp()
        model.needsAccessibilityPrompt = false
        model.isMinimized = false
        model.reload()
        orbPanel?.orderOut(nil)

        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first(where: { $0.frame.contains(mouse) }) ?? NSScreen.main
        let vis = screen?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1280, height: 800)
        let size = fittedExpandedSize(for: vis)

        let hadExisting = panel != nil
        let initialRect = Self.anchoredRect(size: size, near: mouse, visible: vis)
        let p = ensureExpandedPanel(frame: initialRect)
        if hadExisting {
            if !model.isWindowPinned {
                p.setFrame(initialRect, display: true)
            } else {
                let rect = Self.clampedRect(origin: p.frame.origin, size: size, visible: vis, margin: 12)
                p.setFrame(rect, display: true)
            }
        }
        p.hidesOnDeactivate = false
        p.level = AirTheme.WindowPriority.popup
        p.orderFrontRegardless()
        installMonitors()
    }

    func hide() {
        if let p = panel, p.isVisible {
            rememberExpandedSize(from: p.frame.size)
        }
        removeMonitors()
        keepsOrbWhenDismissed = false
        model.editingEntry = nil
        model.isMinimized = false
        panel?.orderOut(nil)
        orbPanel?.orderOut(nil)
    }

    private func dismissTransientPanel() {
        if keepsOrbWhenDismissed {
            setMinimized(true)
        } else {
            hide()
        }
    }

    private func performAutoPaste() {
        let targetApp = previousApp
        if !model.isWindowPinned {
            dismissTransientPanel()
        }
        if let targetApp, !targetApp.isTerminated {
            targetApp.activate()
        }
        // Delay slightly so target app regains key focus before synthesizing ⌘V.
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(75))
            Self.postCommandV()
        }
    }

    private static func postCommandV() {
        guard let src = CGEventSource(stateID: .hidSystemState),
              let down = CGEvent(keyboardEventSource: src, virtualKey: CGKeyCode(kVK_ANSI_V), keyDown: true),
              let up = CGEvent(keyboardEventSource: src, virtualKey: CGKeyCode(kVK_ANSI_V), keyDown: false) else {
            return
        }
        down.flags = .maskCommand
        up.flags = .maskCommand
        down.post(tap: .cghidEventTap)
        up.post(tap: .cghidEventTap)
    }

    private func installMonitors() {
        removeMonitors()
        outsideClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, let panel = self.panel, panel.isVisible,
                      !self.model.isWindowPinned, !self.model.isMinimized,
                      self.model.editingEntry == nil else { return }
                let loc = NSEvent.mouseLocation
                if !panel.frame.contains(loc) {
                    self.dismissTransientPanel()
                }
            }
        }
        localKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, let panel = self.panel, panel.isVisible,
                  event.window === panel, !self.model.isMinimized,
                  self.model.editingEntry == nil else {
                return event
            }
            if event.keyCode == 53 { // Esc
                self.dismissTransientPanel()
                return nil
            }
            if event.keyCode == 126 { // Up
                self.model.moveSelection(delta: -1)
                return nil
            }
            if event.keyCode == 125 { // Down
                self.model.moveSelection(delta: 1)
                return nil
            }
            if event.keyCode == 36 || event.keyCode == 76 { // Return
                self.model.pasteSelected()
                return nil
            }
            if event.modifierFlags.contains(.command),
               event.charactersIgnoringModifiers?.lowercased() == "c",
               !(panel.firstResponder is NSTextView) {
                self.model.copySelected()
                return nil
            }
            return event
        }
    }

    private func removeMonitors() {
        if let outsideClickMonitor { NSEvent.removeMonitor(outsideClickMonitor) }
        if let localKeyMonitor { NSEvent.removeMonitor(localKeyMonitor) }
        outsideClickMonitor = nil
        localKeyMonitor = nil
    }

    private static func anchoredRect(size: CGSize, near point: CGPoint, visible: CGRect) -> CGRect {
        let x = min(max(visible.minX + 16, point.x - size.width / 2), visible.maxX - size.width - 16)
        let y = min(max(visible.minY + 20, point.y - size.height + 40), visible.maxY - size.height - 20)
        return CGRect(x: x.rounded(), y: y.rounded(), width: size.width, height: size.height)
    }

    private static func clampedRect(origin: CGPoint, size: CGSize, visible: CGRect, margin: CGFloat) -> CGRect {
        let x = min(max(visible.minX + margin, origin.x), visible.maxX - size.width - margin)
        let y = min(max(visible.minY + margin, origin.y), visible.maxY - size.height - margin)
        return CGRect(x: x.rounded(), y: y.rounded(), width: size.width, height: size.height)
    }
}
