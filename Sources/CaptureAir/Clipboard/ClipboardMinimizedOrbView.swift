import AppKit
import CaptureAirCore
import SwiftUI

struct ClipboardMinimizedOrbView: View {
    @Bindable var model: ClipboardFloatingModel
    @Environment(\.colorScheme) private var scheme
    @State private var isHovered = false

    private var dotColor: Color {
        if !model.preferences.clipboardHistoryEnabled { return .secondary }
        return model.monitor.isTemporarilyPaused ? AirTheme.adaptiveAmber : .green
    }

    var body: some View {
        AirFloatingChrome(cornerRadius: 14, padding: 0) {
            ZStack {
                if isHovered {
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(AirTheme.glacialBlue.opacity(scheme == .dark ? 0.22 : 0.12))
                }
                Image(systemName: "doc.on.clipboard.fill")
                    .font(.system(size: 18, weight: .medium))
                    .foregroundStyle(model.monitor.isTemporarilyPaused ? AirTheme.adaptiveAmber : AirTheme.glacialBlue)
                    .scaleEffect(isHovered ? 1.06 : 1.0)
                    .animation(AirTheme.gentleEase, value: isHovered)

                Circle()
                    .fill(dotColor)
                    .frame(width: 7, height: 7)
                    .overlay(Circle().strokeBorder(Color(nsColor: .windowBackgroundColor).opacity(0.85), lineWidth: 1))
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                    .padding(7)
            }
            .frame(width: 48, height: 48)
        }
        .frame(width: 48, height: 48)
        .overlay(
            OrbInteractiveOverlay(
                isHistoryEnabled: model.preferences.clipboardHistoryEnabled,
                isPaused: model.monitor.isTemporarilyPaused,
                hasEntries: !model.entries.isEmpty,
                onClick: { model.onToggleMinimize?() },
                onCopyLatest: {
                    if let first = model.entries.first {
                        model.copyEntry(first)
                    }
                },
                onTogglePause: { model.monitor.toggleTemporaryPause() },
                onClose: { model.onClose?() },
                onHoverChanged: { isHovered = $0 }
            )
        )
        .help(L10n.t("点击展开剪贴板悬浮窗 · 拖动可移到任意角落 · 右键更多操作", "Click to expand Clipboard · Drag to move · Right-click for menu"))
    }
}

struct OrbInteractiveOverlay: NSViewRepresentable {
    let isHistoryEnabled: Bool
    let isPaused: Bool
    let hasEntries: Bool
    let onClick: () -> Void
    let onCopyLatest: () -> Void
    let onTogglePause: () -> Void
    let onClose: () -> Void
    let onHoverChanged: (Bool) -> Void

    func makeNSView(context: Context) -> OrbInteractiveNSView {
        let view = OrbInteractiveNSView()
        apply(to: view)
        return view
    }

    func updateNSView(_ nsView: OrbInteractiveNSView, context: Context) {
        apply(to: nsView)
    }

    private func apply(to view: OrbInteractiveNSView) {
        view.isHistoryEnabled = isHistoryEnabled
        view.isPaused = isPaused
        view.hasEntries = hasEntries
        view.onClick = onClick
        view.onCopyLatest = onCopyLatest
        view.onTogglePause = onTogglePause
        view.onClose = onClose
        view.onHoverChanged = onHoverChanged
    }

    final class OrbInteractiveNSView: NSView {
        var isHistoryEnabled = true
        var isPaused = false
        var hasEntries = false
        var onClick: (() -> Void)?
        var onCopyLatest: (() -> Void)?
        var onTogglePause: (() -> Void)?
        var onClose: (() -> Void)?
        var onHoverChanged: ((Bool) -> Void)?

        private var downScreenPoint: NSPoint = .zero
        private var initialWindowOrigin: NSPoint = .zero
        private var didDrag = false
        private var trackingArea: NSTrackingArea?

        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            if let trackingArea { removeTrackingArea(trackingArea) }
            let area = NSTrackingArea(
                rect: bounds,
                options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                owner: self,
                userInfo: nil
            )
            addTrackingArea(area)
            trackingArea = area
        }

        override func mouseEntered(with event: NSEvent) {
            onHoverChanged?(true)
        }

        override func mouseExited(with event: NSEvent) {
            onHoverChanged?(false)
        }

        override func mouseDown(with event: NSEvent) {
            guard let window else { return }
            downScreenPoint = NSEvent.mouseLocation
            initialWindowOrigin = window.frame.origin
            didDrag = false
        }

        override func mouseDragged(with event: NSEvent) {
            guard let window else { return }
            let current = NSEvent.mouseLocation
            let dx = current.x - downScreenPoint.x
            let dy = current.y - downScreenPoint.y
            if !didDrag && hypot(dx, dy) < 4 {
                return
            }
            didDrag = true
            window.setFrameOrigin(NSPoint(
                x: (initialWindowOrigin.x + dx).rounded(),
                y: (initialWindowOrigin.y + dy).rounded()
            ))
        }

        override func mouseUp(with event: NSEvent) {
            if !didDrag {
                onClick?()
            }
            didDrag = false
        }

        override func menu(for event: NSEvent) -> NSMenu? {
            let menu = NSMenu()
            let expand = NSMenuItem(title: L10n.t("展开剪贴板 (⌥⇧V)", "Expand Clipboard (⌥⇧V)"), action: #selector(handleExpand), keyEquivalent: "")
            expand.target = self
            menu.addItem(expand)

            if hasEntries {
                let copy = NSMenuItem(title: L10n.t("复制最近一条", "Copy Latest Item"), action: #selector(handleCopyLatest), keyEquivalent: "")
                copy.target = self
                menu.addItem(copy)
            }

            if isHistoryEnabled {
                let pauseTitle = isPaused ? L10n.t("恢复自动记录", "Resume Recording") : L10n.t("临时暂停记录", "Pause Recording")
                let pause = NSMenuItem(title: pauseTitle, action: #selector(handleTogglePause), keyEquivalent: "")
                pause.target = self
                menu.addItem(pause)
            }

            menu.addItem(.separator())

            let close = NSMenuItem(title: L10n.t("关闭悬浮窗", "Close Panel"), action: #selector(handleClose), keyEquivalent: "")
            close.target = self
            menu.addItem(close)
            return menu
        }

        @objc private func handleExpand() { onClick?() }
        @objc private func handleCopyLatest() { onCopyLatest?() }
        @objc private func handleTogglePause() { onTogglePause?() }
        @objc private func handleClose() { onClose?() }
    }
}
