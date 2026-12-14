import AppKit
import CaptureAirCore
import QuartzCore

@MainActor
final class SelectionPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    init(screen: NSScreen, image: CGImage?, windows: [WindowTarget]?, hint: String,
         complete: @escaping (CGRect, WindowTarget?) -> Void, cancel: @escaping () -> Void) {
        super.init(contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: false)
        level = .screenSaver
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        backgroundColor = .clear
        isOpaque = false
        hasShadow = false
        isReleasedWhenClosed = false
        acceptsMouseMovedEvents = true
        setFrame(screen.frame, display: false)
        contentView = SelectionView(frame: CGRect(origin: .zero, size: screen.frame.size),
                                    image: image, windows: windows, hint: hint, complete: complete, cancel: cancel)
        makeKeyAndOrderFront(nil)
        makeFirstResponder(contentView)
    }
}

@MainActor
private final class SelectionView: NSView {
    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    private let shade = CAShapeLayer()
    private let outline = CAShapeLayer()
    private let windows: [WindowTarget]?
    private let complete: (CGRect, WindowTarget?) -> Void
    private let cancel: () -> Void
    private var anchor: CGPoint?

    init(frame: CGRect, image: CGImage?, windows: [WindowTarget]?, hint: String,
         complete: @escaping (CGRect, WindowTarget?) -> Void, cancel: @escaping () -> Void) {
        self.windows = windows
        self.complete = complete
        self.cancel = cancel
        super.init(frame: frame)
        wantsLayer = true
        layer?.contents = image
        layer?.contentsGravity = .resize
        shade.frame = bounds
        shade.fillColor = NSColor.black.withAlphaComponent(0.32).cgColor
        shade.fillRule = .evenOdd
        layer?.addSublayer(shade)
        outline.frame = bounds
        outline.strokeColor = NSColor.white.cgColor
        outline.lineWidth = 1
        outline.fillColor = NSColor.clear.cgColor
        layer?.addSublayer(outline)
        let label = NSTextField(labelWithString: hint)
        label.font = .systemFont(ofSize: 13, weight: .medium)
        label.textColor = .white
        label.alignment = .center
        label.backgroundColor = .black.withAlphaComponent(0.8)
        label.drawsBackground = true
        label.sizeToFit()
        label.frame = CGRect(x: (bounds.width - label.frame.width - 24) / 2,
                             y: 38, width: label.frame.width + 24, height: 22)
        addSubview(label)
        update(.null)
    }

    required init?(coder: NSCoder) { nil }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .crosshair) }
    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { cancel() } else { super.keyDown(with: event) }
    }
    override func rightMouseDown(with event: NSEvent) { cancel() }

    override func mouseMoved(with event: NSEvent) {
        guard let windows else { return }
        let point = convert(event.locationInWindow, from: nil)
        update(windows.first { $0.rect.contains(point) }?.rect ?? .null)
    }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        if let windows {
            if let target = windows.first(where: { $0.rect.contains(point) }) {
                complete(target.rect, target)
            }
        } else {
            anchor = point
        }
    }

    override func mouseDragged(with event: NSEvent) {
        if let rect = selection(event) { update(rect) }
    }

    override func mouseUp(with event: NSEvent) {
        let rect = selection(event)
        anchor = nil
        if let rect, rect.width >= 4, rect.height >= 4 {
            complete(rect, nil)
        } else {
            update(.null)
        }
    }

    private func selection(_ event: NSEvent) -> CGRect? {
        guard let anchor else { return nil }
        let point = convert(event.locationInWindow, from: nil)
        return CGRect(x: min(point.x, anchor.x), y: min(point.y, anchor.y),
                      width: abs(point.x - anchor.x), height: abs(point.y - anchor.y)).intersection(bounds)
    }

    private func update(_ rect: CGRect) {
        let path = CGMutablePath()
        path.addRect(bounds)
        if !rect.isNull { path.addRect(rect) }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        shade.path = path
        outline.path = rect.isNull ? nil : CGPath(rect: rect, transform: nil)
        CATransaction.commit()
    }
}
