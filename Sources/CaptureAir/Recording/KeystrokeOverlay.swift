import AppKit
import CaptureAirCore
import Observation
import SwiftUI

@MainActor
@Observable
private final class KeystrokeOverlayState {
    var tokens: [String] = []
    var visible = false
}

/// Click-through, privacy-safe keystroke HUD recorded directly into the ScreenCaptureKit stream
/// (via `exceptingWindowIDs`) with zero post-processing overhead.
@MainActor
final class KeystrokeOverlayController {
    private let panel: NSPanel
    private let state = KeystrokeOverlayState()
    private var globalMonitor: Any?
    private var localMonitor: Any?
    private var fadeTask: Task<Void, Never>?
    var isEnabled = false {
        didSet {
            if !isEnabled {
                state.visible = false
                state.tokens = []
            }
        }
    }

    var windowID: CGWindowID { CGWindowID(panel.windowNumber) }

    init(desktopRegion: CGRect) {
        let size = CGSize(width: min(max(220, desktopRegion.width - 32), 360), height: 54)
        let origin = CGPoint(
            x: desktopRegion.midX - size.width / 2,
            y: desktopRegion.minY + min(34, max(16, desktopRegion.height * 0.08))
        )
        let rect = CGRect(origin: origin, size: size)
        let p = NSPanel(
            contentRect: rect,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        p.backgroundColor = .clear
        p.isOpaque = false
        p.hasShadow = false
        p.ignoresMouseEvents = true
        p.hidesOnDeactivate = false
        p.level = AirTheme.WindowPriority.overlay
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        let host = NSHostingView(rootView: KeystrokeOverlayView(state: state))
        host.sizingOptions = []
        host.frame = CGRect(origin: .zero, size: size)
        p.contentView = host
        self.panel = p
    }

    func prepareOnScreen() {
        panel.orderFrontRegardless()
    }

    func start(enabled: Bool) {
        self.isEnabled = enabled
        guard globalMonitor == nil && localMonitor == nil else { return }
        globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] event in
            let keyCode = event.keyCode
            let chars = event.charactersIgnoringModifiers
            let flags = event.modifierFlags
            Task { @MainActor in
                self?.handleKey(keyCode: keyCode, chars: chars, flags: flags)
            }
        }
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            self?.handleKey(keyCode: event.keyCode, chars: event.charactersIgnoringModifiers, flags: event.modifierFlags)
            return event
        }
    }

    func stop() {
        fadeTask?.cancel()
        fadeTask = nil
        if let g = globalMonitor { NSEvent.removeMonitor(g); globalMonitor = nil }
        if let l = localMonitor { NSEvent.removeMonitor(l); localMonitor = nil }
        state.visible = false
        state.tokens = []
        panel.orderOut(nil)
    }

    private func handleKey(keyCode: UInt16, chars: String?, flags: NSEvent.ModifierFlags) {
        guard isEnabled else { return }
        var mods: KeystrokeFormatter.Modifiers = []
        if flags.contains(.command) { mods.insert(.command) }
        if flags.contains(.option)  { mods.insert(.option) }
        if flags.contains(.control) { mods.insert(.control) }
        if flags.contains(.shift)   { mods.insert(.shift) }

        // Avoid flashing plain Space during normal prose typing unless combined with a modifier.
        if keyCode == 49 && mods.isEmpty { return }

        guard let tokens = KeystrokeFormatter.formatTokens(
            keyCode: keyCode,
            charactersIgnoringModifiers: chars,
            modifiers: mods
        ) else { return }

        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        withAnimation(reduceMotion ? nil : AirTheme.quickSpring) {
            state.tokens = tokens
            state.visible = true
        }
        fadeTask?.cancel()
        fadeTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(1400))
            guard let self, !Task.isCancelled else { return }
            let reduce = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            withAnimation(reduce ? nil : AirTheme.gentleEase) {
                self.state.visible = false
            }
        }
    }
}

private struct KeystrokeOverlayView: View {
    let state: KeystrokeOverlayState

    var body: some View {
        ZStack {
            if state.visible && !state.tokens.isEmpty {
                pillContent
                    .transition(.scale(scale: 0.92).combined(with: .opacity))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var pillContent: some View {
        HStack(spacing: 6) {
            ForEach(state.tokens.indices, id: \.self) { index in
                keycapView(state.tokens[index])
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(Color(red: 0.08, green: 0.10, blue: 0.15).opacity(0.88), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Color.white.opacity(0.18), lineWidth: 1)
        )
    }

    private func keycapView(_ token: String) -> some View {
        let hPad: CGFloat = token.count > 1 ? 10 : 8
        return Text(token)
            .font(.system(size: 16, weight: .semibold, design: .rounded))
            .foregroundStyle(.white)
            .padding(.horizontal, hPad)
            .frame(minWidth: 32, minHeight: 32)
            .background(Color.white.opacity(0.14), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.24), lineWidth: 0.8)
            )
    }
}
