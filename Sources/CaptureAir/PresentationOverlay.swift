import AppKit
import CaptureAirCore
import Observation
import SwiftUI

enum WhiteboardTool: String, CaseIterable, Identifiable {
    case pen, arrow, highlighter, laser

    var id: String { rawValue }

    var title: String {
        switch self {
        case .pen: L10n.t("自由笔", "Pen")
        case .arrow: L10n.t("箭头", "Arrow")
        case .highlighter: L10n.t("高亮", "Highlighter")
        case .laser: L10n.t("激光点", "Laser")
        }
    }

    var symbol: String {
        switch self {
        case .pen: "pencil.tip"
        case .arrow: "arrow.up.right"
        case .highlighter: "highlighter"
        case .laser: "laser.burst"
        }
    }
}

@MainActor
@Observable
final class WhiteboardState {
    var tool: WhiteboardTool = .pen
    var color: AnnotationColor = .red
    var toolColors: [WhiteboardTool: AnnotationColor] = [
        .pen: .red,
        .arrow: .red,
        .highlighter: .yellow,
        .laser: .red
    ]
    var isClickThrough = false
    var canUndo = false
    var isCollapsed = false

    func selectTool(_ next: WhiteboardTool) {
        tool = next
        color = toolColors[next] ?? .red
    }

    func selectColor(_ next: AnnotationColor) {
        color = next
        toolColors[tool] = next
    }
}

@MainActor
private final class WhiteboardOverlayPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

@MainActor
final class PresentationWhiteboard {
    let state = WhiteboardState()
    private(set) var isActive = false

    private var overlayPanel: WhiteboardOverlayPanel?
    private var overlayView: WhiteboardCanvasView?
    private var toolbarPanel: NSPanel?
    private var targetScreen: NSScreen?

    var onSnapshot: ((CGImage, CGFloat) -> Void)?
    var onClosed: (() -> Void)?

    func start(on screen: NSScreen) {
        stop()
        targetScreen = screen
        isActive = true
        state.isClickThrough = false
        state.canUndo = false

        let panel = WhiteboardOverlayPanel(
            contentRect: screen.frame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered, defer: false, screen: screen
        )
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = false
        panel.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.screenSaverWindow)) - 1)
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.ignoresMouseEvents = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.setFrame(screen.frame, display: true)

        let canvas = WhiteboardCanvasView(frame: CGRect(origin: .zero, size: screen.frame.size), state: state)
        canvas.onStrokeCountChanged = { [weak self] count in
            self?.state.canUndo = count > 0
        }
        canvas.onToggleClickThrough = { [weak self] in
            self?.toggleClickThrough()
        }
        canvas.onClose = { [weak self] in
            self?.stop()
        }
        panel.contentView = canvas
        panel.orderFrontRegardless()
        NSApp.activate()
        panel.makeKeyAndOrderFront(nil)
        panel.makeFirstResponder(canvas)

        overlayPanel = panel
        overlayView = canvas

        state.isCollapsed = false
        let toolbarView = NSHostingView(rootView: WhiteboardToolbarView(
            state: state,
            toggleClickThrough: { [weak self] in self?.toggleClickThrough() },
            toggleCollapse: { [weak self] in self?.toggleToolbarCollapsed() },
            undo: { [weak self] in self?.overlayView?.undoLast() },
            clear: { [weak self] in self?.overlayView?.clearAll() },
            snapshot: { [weak self] in self?.captureCompositeSnapshot() },
            close: { [weak self] in self?.stop() }
        ))
        toolbarView.sizingOptions = []
        let tbSize = Self.expandedToolbarSize
        let vis = screen.visibleFrame
        let tbRect = CGRect(
            x: (vis.midX - tbSize.width / 2).rounded(),
            y: (vis.minY + 28).rounded(),
            width: tbSize.width,
            height: tbSize.height
        )
        let tbPanel = NSPanel(
            contentRect: tbRect,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered, defer: false
        )
        tbPanel.backgroundColor = .clear
        tbPanel.isOpaque = false
        tbPanel.hasShadow = true
        tbPanel.isMovable = true
        tbPanel.isMovableByWindowBackground = true
        tbPanel.level = .screenSaver
        tbPanel.isReleasedWhenClosed = false
        tbPanel.hidesOnDeactivate = false
        tbPanel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        toolbarView.frame = CGRect(origin: .zero, size: tbSize)
        tbPanel.contentView = toolbarView
        tbPanel.setFrame(tbRect, display: true)
        tbPanel.orderFrontRegardless()
        toolbarPanel = tbPanel
    }

    private static let expandedToolbarSize = CGSize(width: 786, height: 58)
    private static let collapsedToolbarSize = CGSize(width: 232, height: 46)

    func toggleToolbarCollapsed() {
        guard let tbPanel = toolbarPanel else { return }
        let next = !state.isCollapsed
        state.isCollapsed = next
        AirTheme.resizeFloatingPanel(tbPanel, to: next ? Self.collapsedToolbarSize : Self.expandedToolbarSize)
    }

    func toggleClickThrough() {
        state.isClickThrough.toggle()
        overlayPanel?.ignoresMouseEvents = state.isClickThrough
        overlayView?.needsDisplay = true
        if !state.isClickThrough, let panel = overlayPanel, let canvas = overlayView {
            panel.orderFrontRegardless()
            NSApp.activate()
            panel.makeKeyAndOrderFront(nil)
            panel.makeFirstResponder(canvas)
            panel.invalidateCursorRects(for: canvas)
            toolbarPanel?.orderFrontRegardless()
        }
    }

    func stop() {
        guard isActive || overlayPanel != nil else { return }
        isActive = false
        overlayView?.stopLaserTimer()
        overlayPanel?.orderOut(nil)
        toolbarPanel?.orderOut(nil)
        overlayPanel = nil
        overlayView = nil
        toolbarPanel = nil
        onClosed?()
    }

    private func captureCompositeSnapshot() {
        guard let screen = targetScreen, let canvas = overlayView else { return }
        let strokes = canvas.exportStrokes()
        let scale = max(1, screen.backingScaleFactor)
        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let snap = try await ScreenCapture.snapshot(on: screen, includeWindows: false)
                guard let composite = Self.composite(base: snap.image, strokes: strokes, viewSize: screen.frame.size) else {
                    return
                }
                self.onSnapshot?(composite, scale)
            } catch {
                // Ignore if screen unavailable.
            }
        }
    }

    private static func composite(base: CGImage, strokes: [WhiteboardStroke], viewSize: CGSize) -> CGImage? {
        let cs = ImageDocument.compatibleColorSpace(for: base)
        guard let ctx = ImageDocument.bitmap(width: base.width, height: base.height, colorSpace: cs) else { return nil }
        ctx.draw(base, in: CGRect(x: 0, y: 0, width: base.width, height: base.height))
        let sx = CGFloat(base.width) / max(1, viewSize.width)
        let sy = CGFloat(base.height) / max(1, viewSize.height)
        ctx.translateBy(x: 0, y: CGFloat(base.height))
        ctx.scaleBy(x: sx, y: -sy)
        for stroke in strokes {
            stroke.draw(in: ctx)
        }
        return ctx.makeImage()
    }
}

private struct WhiteboardStroke {
    let tool: WhiteboardTool
    let color: AnnotationColor
    var points: [CGPoint]

    func draw(in ctx: CGContext) {
        guard points.count >= 2 else { return }
        ctx.saveGState()
        defer { ctx.restoreGState() }
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)

        switch tool {
        case .pen:
            ctx.setStrokeColor(color.cgColor)
            ctx.setLineWidth(4)
            ctx.addLines(between: points)
            ctx.strokePath()
        case .highlighter:
            let c = color.rgba
            ctx.setStrokeColor(CGColor(srgbRed: c.r, green: c.g, blue: c.b, alpha: 0.34))
            ctx.setLineWidth(18)
            ctx.addLines(between: points)
            ctx.strokePath()
        case .arrow:
            guard let start = points.first, let tip = points.last else { return }
            let angle = atan2(tip.y - start.y, tip.x - start.x)
            let len = min(18, hypot(tip.x - start.x, tip.y - start.y) * 0.45)
            let wing: (CGFloat) -> CGPoint = { offset in
                CGPoint(x: tip.x - len * cos(angle + offset), y: tip.y - len * sin(angle + offset))
            }
            ctx.setStrokeColor(color.cgColor)
            ctx.setLineWidth(4)
            ctx.addLines(between: [start, tip])
            ctx.addLines(between: [wing(-0.55), tip, wing(0.55)])
            ctx.strokePath()
        case .laser:
            break
        }
    }
}

@MainActor
private final class WhiteboardCanvasView: NSView {
    private struct LaserSample {
        let point: CGPoint
        let time: CFAbsoluteTime
    }

    private let state: WhiteboardState
    private var strokes: [WhiteboardStroke] = []
    private var activeStroke: WhiteboardStroke?
    private var laserSamples: [LaserSample] = []
    private var laserTimer: Timer?
    var onStrokeCountChanged: ((Int) -> Void)?
    var onToggleClickThrough: (() -> Void)?
    var onClose: (() -> Void)?

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    init(frame: CGRect, state: WhiteboardState) {
        self.state = state
        super.init(frame: frame)
    }

    required init?(coder: NSCoder) { nil }

    override func resetCursorRects() {
        if !state.isClickThrough {
            addCursorRect(bounds, cursor: .crosshair)
        }
    }

    func undoLast() {
        _ = strokes.popLast()
        onStrokeCountChanged?(strokes.count)
        needsDisplay = true
    }

    func clearAll() {
        strokes.removeAll()
        activeStroke = nil
        laserSamples.removeAll()
        onStrokeCountChanged?(0)
        needsDisplay = true
    }

    func exportStrokes() -> [WhiteboardStroke] { strokes }

    func stopLaserTimer() {
        laserTimer?.invalidate()
        laserTimer = nil
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        ctx.clear(bounds)

        if !state.isClickThrough {
            // Non-zero alpha (0.01) is required so macOS WindowServer hit-tests this
            // transparent overlay instead of passing clicks straight through to apps below!
            ctx.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.01))
            ctx.fill(bounds)

            // Subtle glacial-blue screen rim so the user immediately sees Drawing Mode is active.
            ctx.saveGState()
            ctx.setStrokeColor(AirTheme.selectionBlue.withAlphaComponent(0.75).cgColor)
            ctx.setLineWidth(4)
            ctx.stroke(bounds.insetBy(dx: 2, dy: 2))
            ctx.restoreGState()
        } else {
            // Subtle dashed amber rim in Click-Through Mode (completely non-interactive).
            ctx.saveGState()
            ctx.setStrokeColor(NSColor.systemOrange.withAlphaComponent(0.45).cgColor)
            ctx.setLineWidth(2)
            ctx.setLineDash(phase: 0, lengths: [8, 6])
            ctx.stroke(bounds.insetBy(dx: 1, dy: 1))
            ctx.restoreGState()
        }

        for s in strokes { s.draw(in: ctx) }
        activeStroke?.draw(in: ctx)

        // Smooth glowing laser pointer beam + bright hot tip
        if !laserSamples.isEmpty {
            let now = CFAbsoluteTimeGetCurrent()
            ctx.saveGState()
            ctx.setLineCap(.round)
            ctx.setLineJoin(.round)
            if laserSamples.count >= 2 {
                for i in 1..<laserSamples.count {
                    let prev = laserSamples[i - 1]
                    let curr = laserSamples[i]
                    let age = now - curr.time
                    let life = max(0, min(1, 1.0 - age / 0.72))
                    guard life > 0.02 else { continue }
                    let ease = CGFloat(life * life)
                    ctx.setStrokeColor(CGColor(srgbRed: 1, green: 0.16, blue: 0.22, alpha: ease * 0.42))
                    ctx.setLineWidth(4 + ease * 10)
                    ctx.move(to: prev.point)
                    ctx.addLine(to: curr.point)
                    ctx.strokePath()

                    ctx.setStrokeColor(CGColor(srgbRed: 1, green: 0.45, blue: 0.48, alpha: ease * 0.92))
                    ctx.setLineWidth(1.5 + ease * 4)
                    ctx.move(to: prev.point)
                    ctx.addLine(to: curr.point)
                    ctx.strokePath()
                }
            }
            if let tip = laserSamples.last {
                let tipLife = max(0, min(1, 1.0 - (now - tip.time) / 0.72))
                if tipLife > 0.05 {
                    let a = CGFloat(tipLife)
                    let outer: CGFloat = 10
                    ctx.setFillColor(CGColor(srgbRed: 1, green: 0.16, blue: 0.22, alpha: a * 0.45))
                    ctx.fillEllipse(in: CGRect(x: tip.point.x - outer, y: tip.point.y - outer, width: outer * 2, height: outer * 2))
                    let inner: CGFloat = 4.5
                    ctx.setFillColor(CGColor(srgbRed: 1, green: 0.94, blue: 0.94, alpha: a * 0.96))
                    ctx.fillEllipse(in: CGRect(x: tip.point.x - inner, y: tip.point.y - inner, width: inner * 2, height: inner * 2))
                }
            }
            ctx.restoreGState()
        }
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { // Esc
            onClose?()
            return
        }
        if event.keyCode == 48 { // Tab toggles click-through
            onToggleClickThrough?()
            return
        }
        if event.modifierFlags.contains(.command), event.charactersIgnoringModifiers?.lowercased() == "z" {
            undoLast()
            return
        }
        switch event.charactersIgnoringModifiers {
        case "1": state.selectTool(.pen)
        case "2": state.selectTool(.arrow)
        case "3": state.selectTool(.highlighter)
        case "4": state.selectTool(.laser)
        default: super.keyDown(with: event)
        }
    }

    override func mouseDown(with event: NSEvent) {
        if window?.isKeyWindow == false {
            window?.makeKey()
            window?.makeFirstResponder(self)
        }
        let pt = convert(event.locationInWindow, from: nil)
        if state.tool == .laser {
            appendLaser(pt)
        } else {
            activeStroke = WhiteboardStroke(tool: state.tool, color: state.color, points: [pt])
            needsDisplay = true
        }
    }

    override func mouseDragged(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        if state.tool == .laser {
            appendLaser(pt)
        } else if var s = activeStroke {
            if state.tool == .arrow {
                s.points = [s.points[0], pt]
            } else {
                s.points.append(pt)
            }
            activeStroke = s
            needsDisplay = true
        }
    }

    override func mouseUp(with event: NSEvent) {
        if let s = activeStroke, s.points.count >= 2 {
            strokes.append(s)
            onStrokeCountChanged?(strokes.count)
        }
        activeStroke = nil
        needsDisplay = true
    }

    private func appendLaser(_ pt: CGPoint) {
        laserSamples.append(LaserSample(point: pt, time: CFAbsoluteTimeGetCurrent()))
        if laserTimer == nil {
            laserTimer = Timer.scheduledTimer(withTimeInterval: 1.0 / 45.0, repeats: true) { [weak self] _ in
                Task { @MainActor in self?.pruneLaser() }
            }
        }
        needsDisplay = true
    }

    private func pruneLaser() {
        let cutoff = CFAbsoluteTimeGetCurrent() - 0.75
        laserSamples.removeAll { $0.time < cutoff }
        if laserSamples.isEmpty { stopLaserTimer() }
        needsDisplay = true
    }
}

private struct WhiteboardToolbarView: View {
    @Bindable var state: WhiteboardState
    let toggleClickThrough: () -> Void
    let toggleCollapse: () -> Void
    let undo: () -> Void
    let clear: () -> Void
    let snapshot: () -> Void
    let close: () -> Void

    @Environment(\.colorScheme) private var scheme

    var body: some View {
        if state.isCollapsed {
            collapsedBody
        } else {
            expandedBody
        }
    }

    @ViewBuilder
    private var collapsedBody: some View {
        let modeAccent = state.isClickThrough ? AirTheme.adaptiveAmber : AirTheme.glacialBlue
        AirFloatingChrome(cornerRadius: 23, padding: 7) {
            ZStack {
                AirWindowDragArea(onDoubleClick: toggleCollapse)
                HStack(spacing: 6) {
                    AirPanelDragGrip(height: 30, onDoubleClick: toggleCollapse)
                    AirLiveDot(color: modeAccent, pulsing: !state.isClickThrough)
                        .allowsHitTesting(false)
                    Button(action: toggleClickThrough) {
                        Text(state.isClickThrough ? L10n.t("恢复绘制", "Resume") : L10n.t("操作桌面", "Interact"))
                            .font(.system(size: 12.5, weight: .semibold))
                            .padding(.horizontal, 9)
                            .frame(height: 28)
                            .background(
                                state.isClickThrough ? AirTheme.adaptiveAmber : AirTheme.selectedPillFill(scheme),
                                in: Capsule()
                            )
                            .foregroundStyle(state.isClickThrough ? Color.black : AirTheme.selectedPillInk(scheme))
                    }
                    .buttonStyle(AirPressButtonStyle())
                    .help(L10n.t("切换绘制与桌面操作（Tab）", "Toggle Draw / Desktop Interaction (Tab)"))

                    AirIconButton(
                        icon: "chevron.down.circle",
                        title: L10n.t("展开画板工具条", "Expand Whiteboard Toolbar"),
                        size: CGSize(width: 28, height: 28),
                        iconSize: 14,
                        action: toggleCollapse
                    )
                    AirIconButton(
                        icon: "xmark",
                        title: L10n.t("退出演示画板 (Esc)", "Exit Whiteboard (Esc)"),
                        size: CGSize(width: 26, height: 26),
                        iconSize: 12.5,
                        action: close
                    )
                }
            }
            .frame(width: 218, height: 32)
        }
        .fixedSize()
    }

    @ViewBuilder
    private var expandedBody: some View {
        let modeAccent = state.isClickThrough ? AirTheme.adaptiveAmber : AirTheme.glacialBlue
        AirFloatingChrome(cornerRadius: 24, padding: 9) {
            ZStack {
                AirWindowDragArea(onDoubleClick: toggleCollapse)
                HStack(spacing: 6) {
                    AirPanelDragGrip(height: 32, onDoubleClick: toggleCollapse)
                    AirLiveDot(color: modeAccent, pulsing: !state.isClickThrough)
                        .allowsHitTesting(false)
                    Text(L10n.t("画板", "Draw"))
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(AirTheme.floatingInk(scheme))
                        .padding(.trailing, 2)
                        .allowsHitTesting(false)

                    Divider().frame(height: 18)

                    ForEach(WhiteboardTool.allCases) { tool in
                        AirIconButton(
                            icon: tool.symbol,
                            title: tool.title,
                            isSelected: state.tool == tool && !state.isClickThrough,
                            size: CGSize(width: 32, height: 32)
                        ) {
                            state.selectTool(tool)
                            if state.isClickThrough { toggleClickThrough() }
                        }
                    }

                    // 1-click inline quick color dots for whiteboard arrows, pens, highlighter & laser.
                    AirColorSwatchGrid(
                        selected: state.color,
                        colors: [.red, .orange, .yellow, .green, .blue, .white],
                        dotSize: 16,
                        spacing: 5
                    ) { chosen in
                        state.selectColor(chosen)
                    }
                    .padding(.horizontal, 7)
                    .frame(height: 32)
                    .background(AirTheme.trayFill(scheme), in: RoundedRectangle(cornerRadius: 9, style: .continuous))

                    Divider().frame(height: 18)

                    Button(action: toggleClickThrough) {
                        Label(
                            state.isClickThrough ? L10n.t("恢复绘制", "Resume") : L10n.t("操作桌面", "Interact"),
                            systemImage: state.isClickThrough ? "hand.draw" : "cursorarrow.click"
                        )
                            .font(.system(size: 13, weight: .semibold))
                            .frame(width: 100, height: 30)
                            .background(
                                state.isClickThrough
                                    ? AirTheme.adaptiveAmber
                                    : AirTheme.selectedPillFill(scheme),
                                in: Capsule()
                            )
                            .foregroundStyle(
                                state.isClickThrough
                                    ? Color.black
                                    : AirTheme.selectedPillInk(scheme)
                            )
                    }
                    .buttonStyle(AirPressButtonStyle())
                    .help(L10n.t("切换绘制与桌面操作（Tab）", "Toggle Draw / Desktop Interaction (Tab)"))

                    AirIconButton(icon: "arrow.uturn.backward", title: L10n.t("撤销 (⌘Z)", "Undo (⌘Z)"), isDisabled: !state.canUndo, size: CGSize(width: 30, height: 30), action: undo)
                    AirIconButton(icon: "trash", title: L10n.t("清屏", "Clear All"), isDisabled: !state.canUndo, size: CGSize(width: 30, height: 30), action: clear)
                    AirIconButton(icon: "camera", title: L10n.t("把画板合成为截图", "Snapshot Whiteboard"), size: CGSize(width: 30, height: 30), action: snapshot)
                    AirIconButton(icon: "minus", title: L10n.t("收起为迷你胶囊（可拖动）", "Collapse to Mini Pill (Draggable)"), size: CGSize(width: 28, height: 30), iconSize: 13, action: toggleCollapse)

                    Button(action: close) {
                        Text(L10n.t("退出", "Exit"))
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(AirTheme.floatingInk(scheme))
                            .padding(.horizontal, 11)
                            .frame(height: 30)
                            .background(Color.primary.opacity(scheme == .dark ? 0.14 : 0.08), in: Capsule())
                            .overlay(
                                Capsule()
                                    .strokeBorder(AirTheme.floatingBorder(scheme), lineWidth: 0.75)
                            )
                    }
                    .buttonStyle(AirPressButtonStyle())
                    .help(L10n.t("退出演示画板 (Esc)", "Exit Whiteboard (Esc)"))
                    .padding(.leading, 2)
                }
            }
            .frame(width: 768, height: 40)
        }
        .fixedSize()
    }
}
