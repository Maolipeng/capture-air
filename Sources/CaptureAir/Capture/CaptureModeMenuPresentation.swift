import AppKit
import SwiftUI

/// Hosts the moving glass in the capture window so it can refract the same canvas as the dock.
@MainActor
final class CaptureModeMenuPresentation {
    weak var anchor: NSView?
    private var host: CaptureModeMenuHost<AnyView>?
    private var spareHost: CaptureModeMenuHost<AnyView>?

    func prepareHost() {
        guard host == nil, spareHost == nil else { return }
        let view = CaptureModeMenuHost(rootView: AnyView(EmptyView()))
        view.sizingOptions = []
        spareHost = view
    }

    private var motion: MenuMotion?
    private var eventMonitor: Any?
    private var resignObserver: NSObjectProtocol?
    private weak var previousResponder: NSResponder?
    private var returnFocus: (() -> Void)?

    @available(macOS 26.0, *)
    func toggle<Content: View>(
        handleKey: @escaping (NSEvent) -> Bool,
        returnFocus: @escaping () -> Void = {},
        content: () -> Content
    ) {
        if host != nil {
            dismiss()
            return
        }
        guard let anchor, let window = anchor.window, let canvas = window.contentView else { return }
        let source = anchor.convert(anchor.bounds, to: nil)
        let area = canvas.convert(canvas.bounds, to: nil).insetBy(dx: 12, dy: 12)
        let gap: CGFloat = 8
        let below = source.minY - area.minY - gap
        let above = area.maxY - source.maxY - gap
        let width = min(296, area.width)
        let height = min(608, max(below, above))
        guard width > 0, height >= 30 else { return }

        let opensBelow = below >= height || below >= above
        let destination = CGRect(
            x: min(max(area.minX, source.midX - width / 2), area.maxX - width),
            y: opensBelow ? source.minY - gap - height : source.maxY + gap,
            width: width, height: height
        )
        let animationBounds = source.union(destination).insetBy(dx: -12, dy: -12)
        func localRect(_ rect: CGRect) -> CGRect {
            CGRect(x: rect.minX - animationBounds.minX, y: animationBounds.maxY - rect.maxY,
                   width: rect.width, height: rect.height)
        }

        let appearance = anchor.effectiveAppearance
        let motion = MenuMotion()
        let root = CaptureModeMenuGlass(
            motion: motion, source: localRect(source), destination: localRect(destination),
            size: animationBounds.size, content: content()
        )
        prepareHost()
        guard let host = spareHost else { return }
        spareHost = nil
        host.rootView = AnyView(root)
        host.appearance = appearance
        host.frame = canvas.convert(animationBounds, from: nil)
        host.menuFrame = canvas.convert(destination, from: nil)
        self.motion = motion
        self.host = host
        previousResponder = window.firstResponder
        self.returnFocus = returnFocus
        canvas.addSubview(host, positioned: .above, relativeTo: nil)

        eventMonitor = NSEvent.addLocalMonitorForEvents(
            matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown, .keyDown]
        ) { [weak self, weak window] event in
            guard let self, let window else { return event }
            if event.type == .keyDown {
                guard event.window === window else { return event }
                if event.keyCode == 53 {
                    self.dismiss()
                    return nil
                }
                if motion.showsRows, !motion.isClosing, handleKey(event) { return nil }
                return event
            }
            if event.window === window {
                let point = event.locationInWindow
                if source.contains(point) || destination.contains(point) { return event }
                self.dismiss()
                return nil
            }
            self.dismiss()
            return event
        }
        resignObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didResignKeyNotification, object: window, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.removeImmediately() }
        }

        DispatchQueue.main.async { [weak self, weak host, weak window] in
            guard let self, let host, self.host === host, self.motion === motion, !motion.isClosing else { return }
            let animated = !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            withAnimation(animated ? .easeInOut(duration: 0.23) : nil) {
                motion.isExpanded = true
            }
            withAnimation(animated ? .easeOut(duration: 0.14).delay(0.075) : nil) {
                motion.showsRows = true
            }
            window?.makeFirstResponder(host)
        }
    }

    func dismiss(then action: (() -> Void)? = nil) {
        guard let host, let motion, !motion.isClosing else { return }
        motion.isClosing = true
        let animated = !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion && motion.isExpanded
        withAnimation(animated ? .easeOut(duration: 0.10) : nil) {
            motion.showsRows = false
        }
        withAnimation(animated ? .easeInOut(duration: 0.17) : nil) {
            motion.isExpanded = false
        } completion: { [weak self, weak host] in
            guard let self, let host, self.host === host, self.motion === motion else { return }
            let restore = self.returnFocus
            self.removeImmediately()
            restore?()
            action?()
        }
    }

    fileprivate func removeImmediately() {
        if let eventMonitor { NSEvent.removeMonitor(eventMonitor) }
        if let resignObserver { NotificationCenter.default.removeObserver(resignObserver) }
        eventMonitor = nil
        resignObserver = nil

        if let window = host?.window, let host,
           let responder = window.firstResponder as? NSView, responder.isDescendant(of: host) {
            window.makeFirstResponder(previousResponder)
        }
        previousResponder = nil
        returnFocus = nil
        host?.removeFromSuperview()
        // Release session closures, focus state and scroll position between presentations.
        host?.rootView = AnyView(EmptyView())
        spareHost = host
        host = nil
        motion = nil
    }
}

struct CaptureModeMenuAnchor: NSViewRepresentable {
    let presentation: CaptureModeMenuPresentation

    func makeNSView(context: Context) -> AnchorView {
        let view = AnchorView()
        view.presentation = presentation
        presentation.anchor = view
        return view
    }

    func updateNSView(_ nsView: AnchorView, context: Context) {}

    static func dismantleNSView(_ nsView: AnchorView, coordinator: ()) {
        nsView.presentation?.removeImmediately()
    }

    final class AnchorView: NSView {
        weak var presentation: CaptureModeMenuPresentation?

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewWillMove(toWindow newWindow: NSWindow?) {
            if newWindow == nil { presentation?.removeImmediately() }
            super.viewWillMove(toWindow: newWindow)
        }
    }
}

@MainActor
@Observable
private final class MenuMotion {
    var isExpanded = false
    var showsRows = false
    var isClosing = false
}

@available(macOS 26.0, *)
private struct CaptureModeMenuGlass<Content: View>: View {
    let motion: MenuMotion
    let source: CGRect
    let destination: CGRect
    let size: CGSize
    let content: Content
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        let frame = motion.isExpanded ? destination : source
        let shape = RoundedRectangle(cornerRadius: motion.isExpanded ? 20 : source.height / 2)
        ZStack(alignment: .topLeading) {
            Color.clear
                .frame(width: frame.width, height: frame.height)
                .glassEffect(.regular, in: shape)
                .overlay {
                    shape.fill(AirTheme.neutralGlassBacking(scheme).opacity(
                        motion.isExpanded ? (contrast == .increased ? 0.67 : 0.29) : 0.12
                    ))
                    shape.strokeBorder(AirTheme.glassRim(scheme), lineWidth: 0.85)
                }
                .shadow(color: .black.opacity(motion.isExpanded ? 0.23 : 0), radius: 8, y: 4)
                .position(x: frame.midX, y: frame.midY)
                .allowsHitTesting(false)
                .accessibilityHidden(true)

            content
                .frame(width: destination.width, height: destination.height, alignment: .topLeading)
                .clipShape(RoundedRectangle(cornerRadius: 20))
                .position(x: destination.midX, y: destination.midY)
                .offset(y: motion.showsRows ? 0 : (destination.midY > source.midY ? -4 : 4))
                .opacity(motion.showsRows ? 1 : 0)
                .allowsHitTesting(motion.showsRows && !motion.isClosing)
                .accessibilityHidden(!motion.showsRows || motion.isClosing)
        }
        .frame(width: size.width, height: size.height)
    }
}

private final class CaptureModeMenuHost<Content: View>: NSHostingView<Content> {
    var menuFrame = CGRect.zero

    override var acceptsFirstResponder: Bool { true }

    override func hitTest(_ point: NSPoint) -> NSView? {
        menuFrame.contains(point) ? super.hitTest(point) : nil
    }

    override func resetCursorRects() {
        guard let superview else { return }
        addCursorRect(convert(menuFrame, from: superview), cursor: .arrow)
    }
}
