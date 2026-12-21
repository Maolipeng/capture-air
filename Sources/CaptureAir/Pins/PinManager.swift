import AppKit
import CaptureAirCore
import Observation

@MainActor
@Observable
final class PinManager: NSObject, NSWindowDelegate {
    private(set) var pinCount = 0
    private(set) var ghostCount = 0

    @ObservationIgnored private var panels: [UUID: PinPanelEntry] = [:]
    @ObservationIgnored var onOpenEditor: ((CGImage, CGFloat) -> Void)?
    @ObservationIgnored var onRecognize: ((CGImage) -> Void)?

    private final class PinPanelEntry {
        let id: UUID
        let panel: NSPanel
        let image: CGImage
        let scale: CGFloat
        var isCollapsed = false
        var expandedFrame: CGRect?
        var isGhost = false

        init(id: UUID, panel: NSPanel, image: CGImage, scale: CGFloat) {
            self.id = id
            self.panel = panel
            self.image = image
            self.scale = scale
        }
    }

    func addPin(image: CGImage, scale: CGFloat, near point: CGPoint) {
        let screen = NSScreen.screens.first { $0.frame.contains(point) } ?? NSScreen.main
        let visible = screen?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1280, height: 800)
        let displayScale = max(1, scale)
        // Convert physical pixels to logical points so Retina captures display at 1:1 visual size.
        let logical = CGSize(width: CGFloat(image.width) / displayScale, height: CGFloat(image.height) / displayScale)
        let maxWidth = min(560, visible.width * 0.55)
        let maxHeight = min(460, visible.height * 0.58)
        let factor = min(1, maxWidth / max(1, logical.width), maxHeight / max(1, logical.height))
        let size = CGSize(width: max(145, logical.width * factor), height: max(48, logical.height * factor))

        // Cascade multiple pins slightly so they don't stack invisibly on top of each other.
        let cascade = CGFloat(panels.count % 6) * 24
        let originX = max(visible.minX + 16, visible.maxX - size.width - 24 - cascade)
        let originY = max(visible.minY + 16, visible.maxY - size.height - 56 - cascade)
        let rect = CGRect(origin: CGPoint(x: originX, y: originY), size: size)

        let id = UUID()
        let panel = NSPanel(
            contentRect: rect,
            styleMask: [.borderless, .resizable, .nonactivatingPanel],
            backing: .buffered, defer: false
        )
        panel.setFrame(rect, display: true)
        panel.title = L10n.t("置顶贴图", "Pinned Image")
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.isFloatingPanel = true
        panel.isMovableByWindowBackground = true
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.contentMinSize = CGSize(width: 96, height: 40)
        panel.contentAspectRatio = size
        panel.delegate = self

        let contentView = PinImageView(image: image, logicalSize: logical)
        contentView.onCopy = { [weak self] in self?.copyPin(id: id) }
        contentView.onOpenEditor = { [weak self] in self?.openEditor(id: id) }
        contentView.onRecognize = { [weak self] in self?.recognize(id: id) }
        contentView.onSetOpacity = { [weak self] alpha in self?.setOpacity(id: id, alpha: alpha) }
        contentView.onCycleOpacity = { [weak self] in self?.cycleOpacity(id: id) }
        contentView.onToggleGhost = { [weak self] in self?.toggleGhost(id: id) }
        contentView.onToggleCollapse = { [weak self] in self?.toggleCollapse(id: id) }
        contentView.onClose = { [weak self] in self?.closePin(id: id) }
        contentView.onZoom = { [weak self] delta in self?.zoomPin(id: id, delta: delta) }
        panel.contentView = contentView

        panels[id] = PinPanelEntry(id: id, panel: panel, image: image, scale: displayScale)
        syncCounts()
        panel.orderFrontRegardless()
    }

    func showAll() {
        for entry in panels.values {
            entry.panel.orderFrontRegardless()
        }
    }

    func screenParametersDidChange() {
        for entry in panels.values {
            let panel = entry.panel
            guard let screen = panel.screen ?? NSScreen.captureMouseScreen else { continue }
            panel.setFrame(CapturePanelPlacement.clamped(panel.frame, to: screen.visibleFrame), display: true)
            if let frame = entry.expandedFrame {
                entry.expandedFrame = CapturePanelPlacement.clamped(frame, to: screen.visibleFrame)
            }
        }
    }

    func closeAll() {
        let all = Array(panels.values)
        for entry in all {
            entry.panel.close()
        }
    }

    func restoreAllGhostPins() {
        for entry in panels.values where entry.isGhost {
            entry.isGhost = false
            entry.panel.ignoresMouseEvents = false
            if entry.panel.alphaValue < 0.99 {
                entry.panel.alphaValue = 1.0
            }
            entry.panel.title = L10n.t("置顶贴图", "Pinned Image")
        }
        syncCounts()
    }

    func windowWillClose(_ notification: Notification) {
        guard let panel = notification.object as? NSPanel,
              let key = panels.first(where: { $0.value.panel === panel })?.key else { return }
        panels.removeValue(forKey: key)
        syncCounts()
    }

    private func syncCounts() {
        pinCount = panels.count
        ghostCount = panels.values.filter(\.isGhost).count
    }

    private func copyPin(id: UUID) {
        guard let entry = panels[id], let png = try? ImageDocument.pngData(entry.image) else { return }
        let item = NSPasteboardItem()
        item.setData(png, forType: .png)
        item.setData(Data([1]), forType: ClipboardMonitor.internalMarkerType)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.writeObjects([item])
    }

    private func openEditor(id: UUID) {
        guard let entry = panels[id] else { return }
        onOpenEditor?(entry.image, entry.scale)
    }

    private func recognize(id: UUID) {
        guard let entry = panels[id] else { return }
        onRecognize?(entry.image)
    }

    private func setOpacity(id: UUID, alpha: CGFloat) {
        guard let entry = panels[id] else { return }
        entry.panel.alphaValue = min(max(alpha, 0.25), 1.0)
    }

    private func cycleOpacity(id: UUID) {
        guard let entry = panels[id] else { return }
        let current = entry.panel.alphaValue
        let next: CGFloat = current > 0.85 ? 0.72 : (current > 0.6 ? 0.45 : 1.0)
        entry.panel.alphaValue = next
    }

    private func toggleGhost(id: UUID) {
        guard let entry = panels[id] else { return }
        entry.isGhost.toggle()
        entry.panel.ignoresMouseEvents = entry.isGhost
        if entry.isGhost {
            if entry.panel.alphaValue > 0.8 { entry.panel.alphaValue = 0.55 }
            entry.panel.title = L10n.t("置顶贴图（穿透中）", "Pinned Image (Click-Through)")
        } else {
            entry.panel.alphaValue = 1.0
            entry.panel.title = L10n.t("置顶贴图", "Pinned Image")
        }
        syncCounts()
    }

    private func toggleCollapse(id: UUID) {
        guard let entry = panels[id] else { return }
        if entry.isCollapsed {
            entry.isCollapsed = false
            entry.panel.contentAspectRatio = CGSize(width: entry.image.width, height: entry.image.height)
            if let old = entry.expandedFrame {
                entry.panel.setFrame(old, display: true, animate: true)
            }
        } else {
            entry.isCollapsed = true
            entry.expandedFrame = entry.panel.frame
            entry.panel.resizeIncrements = CGSize(width: 1, height: 1)
            let frame = entry.panel.frame
            let collapsed = CGRect(x: frame.minX, y: frame.maxY - 44, width: 160, height: 44)
            entry.panel.setFrame(collapsed, display: true, animate: true)
        }
    }

    private func zoomPin(id: UUID, delta: CGFloat) {
        guard let entry = panels[id], !entry.isCollapsed else { return }
        let frame = entry.panel.frame
        let factor: CGFloat = delta > 0 ? 1.06 : 0.94
        let nextW = min(1400, max(120, frame.width * factor))
        let ratio = frame.height / max(1, frame.width)
        let nextH = max(44, nextW * ratio)
        let centered = CGRect(
            x: frame.midX - nextW / 2,
            y: frame.midY - nextH / 2,
            width: nextW, height: nextH
        )
        entry.panel.setFrame(centered, display: true)
    }

    private func closePin(id: UUID) {
        panels[id]?.panel.close()
    }
}

private final class PinImageView: NSImageView {
    var onCopy: (() -> Void)?
    var onOpenEditor: (() -> Void)?
    var onRecognize: (() -> Void)?
    var onSetOpacity: ((CGFloat) -> Void)?
    var onCycleOpacity: (() -> Void)?
    var onToggleGhost: (() -> Void)?
    var onToggleCollapse: (() -> Void)?
    var onClose: (() -> Void)?
    var onZoom: ((CGFloat) -> Void)?

    private var hoverBar: NSView?
    private var tracking: NSTrackingArea?

    init(image: CGImage, logicalSize: CGSize) {
        super.init(frame: CGRect(origin: .zero, size: logicalSize))
        self.image = NSImage(cgImage: image, size: logicalSize)
        self.imageScaling = .scaleProportionallyUpOrDown
        self.wantsLayer = true
        self.layer?.cornerRadius = 8
        self.layer?.masksToBounds = true
        self.layer?.borderWidth = 1
        self.layer?.borderColor = NSColor.white.withAlphaComponent(0.18).cgColor
        setAccessibilityLabel(L10n.t("置顶截图", "Pinned Screenshot"))
        setupHoverBar()
        AirGlassRuntime.shared.observeMaterial(of: self) { pin in
            let alpha = pin.hoverBar?.alphaValue ?? 0
            pin.hoverBar?.removeFromSuperview()
            pin.setupHoverBar()
            pin.hoverBar?.alphaValue = alpha
            pin.needsLayout = true
        }
    }

    required init?(coder: NSCoder) { nil }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: .zero, options: [.inVisibleRect, .activeAlways, .mouseEnteredAndExited], owner: self)
        addTrackingArea(area)
        tracking = area
        super.updateTrackingAreas()
    }

    override func layout() {
        super.layout()
        guard let hoverBar else { return }
        let barSize = CGSize(width: 176, height: 28)
        let show = bounds.width >= 104 && bounds.height >= 40
        let actualW = min(barSize.width, max(88, bounds.width - 12))
        hoverBar.isHidden = !show
        hoverBar.frame = CGRect(
            x: ((bounds.width - actualW) / 2).rounded(),
            y: 8,
            width: actualW,
            height: barSize.height
        )
    }

    override func mouseEntered(with event: NSEvent) {
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.14
            hoverBar?.animator().alphaValue = 1
        }
    }

    override func mouseExited(with event: NSEvent) {
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.18
            hoverBar?.animator().alphaValue = 0
        }
    }

    private func setupHoverBar() {
        let stack = NSStackView()
        stack.orientation = .horizontal
        stack.spacing = 4
        stack.edgeInsets = NSEdgeInsets(top: 2, left: 6, bottom: 2, right: 6)

        let specs: [(String, String, Selector)] = [
            ("doc.on.doc", L10n.t("复制图片", "Copy Image"), #selector(handleCopy)),
            ("text.viewfinder", L10n.t("识别文字 / 二维码", "Recognize Text / QR Code"), #selector(handleRecognize)),
            ("pencil", L10n.t("在编辑器中打开", "Open in Editor"), #selector(handleEdit)),
            ("circle.lefthalf.filled", L10n.t("切换透明度 (100% / 72% / 45%)", "Cycle Opacity (100% / 72% / 45%)"), #selector(handleCycleOpacity)),
            ("hand.raised.slash", L10n.t("开启鼠标穿透（走查模式）", "Enable Click-Through (Ghost Mode)"), #selector(handleGhost)),
            ("xmark", L10n.t("关闭贴图", "Close Pin"), #selector(handleClose))
        ]
        for (symbol, tip, action) in specs {
            let btn = NSButton()
            btn.isBordered = false
            btn.bezelStyle = .inline
            btn.image = NSImage(systemSymbolName: symbol, accessibilityDescription: tip)?
                .withSymbolConfiguration(.init(pointSize: 11.5, weight: .semibold))
            btn.contentTintColor = .white
            btn.toolTip = tip
            btn.target = self
            btn.action = action
            btn.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([
                btn.widthAnchor.constraint(equalToConstant: 24),
                btn.heightAnchor.constraint(equalToConstant: 24)
            ])
            stack.addArrangedSubview(btn)
        }

        let bar = AirTheme.makeAppKitFloatingContainer(
            content: stack,
            cornerRadius: 14,
            material: .hudWindow,
            blendingMode: .withinWindow,
            appearance: NSAppearance(named: .darkAqua)
        )
        bar.alphaValue = 0
        addSubview(bar)
        self.hoverBar = bar
    }

    @objc private func handleCycleOpacity() { onCycleOpacity?() }

    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 {
            onToggleCollapse?()
        } else {
            super.mouseDown(with: event)
        }
    }

    override func scrollWheel(with event: NSEvent) {
        if abs(event.scrollingDeltaY) > 0.2 {
            onZoom?(event.scrollingDeltaY)
        }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = NSMenu()
        menu.addItem(withTitle: L10n.t("复制图片", "Copy Image"), action: #selector(handleCopy), keyEquivalent: "").target = self
        menu.addItem(withTitle: L10n.t("在图片编辑器中打开", "Open in Image Editor"), action: #selector(handleEdit), keyEquivalent: "").target = self
        menu.addItem(withTitle: L10n.t("识别文字 / 二维码", "Recognize Text / QR Code"), action: #selector(handleRecognize), keyEquivalent: "").target = self
        menu.addItem(.separator())

        let opacityMenu = NSMenu()
        for pct in [100, 75, 50, 30] {
            let item = NSMenuItem(title: "\(pct)%", action: #selector(handleOpacity(_:)), keyEquivalent: "")
            item.tag = pct
            item.target = self
            opacityMenu.addItem(item)
        }
        let opacityItem = NSMenuItem(title: L10n.t("透明度", "Opacity"), action: nil, keyEquivalent: "")
        opacityItem.submenu = opacityMenu
        menu.addItem(opacityItem)

        menu.addItem(withTitle: L10n.t("开启鼠标穿透（走查模式）", "Enable Click-Through (Ghost Mode)"), action: #selector(handleGhost), keyEquivalent: "").target = self
        menu.addItem(withTitle: L10n.t("折叠 / 展开", "Collapse / Expand"), action: #selector(handleCollapse), keyEquivalent: "").target = self
        menu.addItem(.separator())
        menu.addItem(withTitle: L10n.t("关闭贴图", "Close Pin"), action: #selector(handleClose), keyEquivalent: "").target = self
        return menu
    }

    @objc private func handleCopy() { onCopy?() }
    @objc private func handleEdit() { onOpenEditor?() }
    @objc private func handleRecognize() { onRecognize?() }
    @objc private func handleGhost() { onToggleGhost?() }
    @objc private func handleCollapse() { onToggleCollapse?() }
    @objc private func handleClose() { onClose?() }
    @objc private func handleOpacity(_ sender: NSMenuItem) {
        onSetOpacity?(CGFloat(sender.tag) / 100.0)
    }
}
