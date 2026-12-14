import AppKit
import CaptureAirCore
import QuartzCore

@MainActor
final class SelectionPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    init(screen: NSScreen) {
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
                                    toolbarTop: max(12, screen.frame.maxY - screen.visibleFrame.maxY + 8))
    }

    func configure(action: Action, image: CGImage?, windows: [WindowTarget]?, hint: String,
                   onMode: @escaping (Action) -> Void, complete: @escaping (CGRect, WindowTarget?) -> Void,
                   cancel: @escaping () -> Void) {
        guard let view = contentView as? SelectionView else { return }
        view.configure(action: action, image: image, windows: windows, hint: hint, onMode: onMode,
                       complete: complete, cancel: cancel)
        if !isVisible { makeKeyAndOrderFront(nil) }
        makeFirstResponder(view)
    }

    func prepareModeChange() {
        (contentView as? SelectionView)?.isPreparing = true
    }

}

@MainActor
private final class SelectionView: NSView {
    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    private let shade = CAShapeLayer()
    private let outline = CAShapeLayer()
    private var windows: [WindowTarget]?
    private var complete: ((CGRect, WindowTarget?) -> Void)?
    private var cancel: (() -> Void)?
    private var onMode: ((Action) -> Void)?
    private var activeMode: Action = .area
    private var anchor: CGPoint?
    private let modes: [(Action, String)]
    private let toolbar = NSSegmentedControl()
    private let label = NSTextField(labelWithString: "")
    private let toolbarTop: CGFloat
    var isPreparing = false {
        didSet { toolbar.isEnabled = !isPreparing }
    }

    init(frame: CGRect, toolbarTop: CGFloat) {
        self.toolbarTop = toolbarTop
        var choices: [(Action, String)] = [
            (.area, L10n.t("区域", "Area")), (.window, L10n.t("窗口", "Window")),
            (.full, L10n.t("全屏", "Display")), (.scroll, L10n.t("长截图", "Long Capture")),
            (.ocr, "OCR")
        ]
        if #available(macOS 15, *) { choices.append((.record, L10n.t("录屏", "Record"))) }
        modes = choices
        super.init(frame: frame)
        wantsLayer = true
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
        label.font = .systemFont(ofSize: 13, weight: .medium)
        label.textColor = .white
        label.alignment = .center
        label.backgroundColor = .black.withAlphaComponent(0.8)
        label.drawsBackground = true
        toolbar.segmentStyle = .rounded
        toolbar.trackingMode = .selectOne
        toolbar.segmentCount = modes.count
        toolbar.target = self
        toolbar.action = #selector(chooseMode)
        toolbar.appearance = NSAppearance(named: .darkAqua)
        toolbar.setAccessibilityLabel(L10n.t("截图模式", "Capture Mode"))
        for (index, mode) in modes.enumerated() {
            toolbar.setLabel(mode.1, forSegment: index)
            toolbar.setToolTip(mode.0.title, forSegment: index)
            toolbar.setWidth(max(48, CGFloat(mode.1.count) * 8 + 20), forSegment: index)
        }
        toolbar.sizeToFit()
        addSubview(toolbar)
        addSubview(label)
        update(.null)
    }

    func configure(action: Action, image: CGImage?, windows: [WindowTarget]?, hint: String,
                   onMode: @escaping (Action) -> Void, complete: @escaping (CGRect, WindowTarget?) -> Void,
                   cancel: @escaping () -> Void) {
        activeMode = action
        self.windows = action.isWindow ? windows : nil
        self.onMode = onMode
        self.complete = complete
        self.cancel = cancel
        anchor = nil
        isPreparing = false
        toolbar.selectedSegment = modes.firstIndex { $0.0 == (action == .recordWindow ? .record : action) } ?? -1
        toolbar.frame.origin = CGPoint(x: (bounds.width - toolbar.frame.width) / 2, y: toolbarTop)
        label.stringValue = hint
        label.sizeToFit()
        label.frame = CGRect(x: (bounds.width - label.frame.width - 20) / 2, y: toolbar.frame.maxY + 7,
                             width: label.frame.width + 20, height: 21)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer?.contents = image
        CATransaction.commit()
        update(.null)
    }

    @objc private func chooseMode() {
        let index = toolbar.selectedSegment
        guard !isPreparing, modes.indices.contains(index), modes[index].0 != activeMode else { return }
        onMode?(modes[index].0)
    }

    required init?(coder: NSCoder) { nil }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .crosshair) }
    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { cancel?() } else { super.keyDown(with: event) }
    }
    override func rightMouseDown(with event: NSEvent) { cancel?() }

    override func mouseMoved(with event: NSEvent) {
        guard !isPreparing, let windows else { return }
        let point = convert(event.locationInWindow, from: nil)
        update(windows.first { $0.rect.contains(point) }?.rect ?? .null)
    }

    override func mouseDown(with event: NSEvent) {
        guard !isPreparing else { return }
        let point = convert(event.locationInWindow, from: nil)
        if let windows {
            if let target = windows.first(where: { $0.rect.contains(point) }) {
                complete?(target.rect, target)
            }
        } else {
            anchor = point
        }
    }

    override func mouseDragged(with event: NSEvent) {
        if let rect = selection(event) { update(rect) }
    }

    override func mouseUp(with event: NSEvent) {
        guard !isPreparing else { return }
        let rect = selection(event)
        anchor = nil
        if let rect, rect.width >= 4, rect.height >= 4 {
            complete?(rect, nil)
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
