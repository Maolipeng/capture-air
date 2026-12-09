import AppKit
import CaptureAirCore
import Observation
import SwiftUI

enum WhiteboardTool: String, CaseIterable, Identifiable {
    case pen, arrow, highlighter, laser, rectangle, ellipse, number, label, eraser

    var id: String { rawValue }

    var title: String {
        switch self {
        case .pen: L10n.t("自由笔", "Pen")
        case .arrow: L10n.t("箭头", "Arrow")
        case .highlighter: L10n.t("高亮", "Highlighter")
        case .laser: L10n.t("激光点", "Laser")
        case .rectangle: L10n.t("矩形框", "Rectangle")
        case .ellipse: L10n.t("椭圆圈", "Ellipse")
        case .number: L10n.t("步骤编号", "Step Number")
        case .label: L10n.t("引线标签", "Callout")
        case .eraser: L10n.t("整笔橡皮", "Stroke Eraser")
        }
    }

    var symbol: String {
        switch self {
        case .pen: "pencil.tip"
        case .arrow: "arrow.up.right"
        case .highlighter: "highlighter"
        case .laser: "laser.burst"
        case .rectangle: "rectangle"
        case .ellipse: "circle"
        case .number: "list.number"
        case .label: "text.bubble"
        case .eraser: "eraser"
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
    var canRedo = false
    var canClear = false
    var isSaving = false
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
    var onQuickSave: ((CGImage) -> Void)?
    var onSaveError: (() -> Void)?
    var onClosed: (() -> Void)?

    func start(on screen: NSScreen) {
        stop()
        targetScreen = screen
        isActive = true
        state.isClickThrough = false
        state.canUndo = false
        state.canRedo = false
        state.canClear = false
        state.isSaving = false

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
            redo: { [weak self] in self?.overlayView?.redoLast() },
            clear: { [weak self] in self?.overlayView?.clearAll() },
            snapshot: { [weak self] in self?.captureCompositeSnapshot(quickSave: false) },
            quickSave: { [weak self] in self?.captureCompositeSnapshot(quickSave: true) },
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
        if state.isClickThrough { overlayView?.finishText(commit: true) }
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

    private func captureCompositeSnapshot(quickSave: Bool) {
        guard let screen = targetScreen, let canvas = overlayView, !state.isSaving else { return }
        canvas.finishText(commit: true)
        state.isSaving = true
        let strokes = canvas.exportStrokes()
        let scale = max(1, screen.backingScaleFactor)
        Task { @MainActor [weak self] in
            guard let self, self.overlayView === canvas else { return }
            defer {
                if self.overlayView === canvas { self.state.isSaving = false }
            }
            do {
                let snap = try await ScreenCapture.snapshot(on: screen, includeWindows: false)
                guard self.overlayView === canvas else { return }
                guard let composite = Self.composite(base: snap.image, strokes: strokes, viewSize: screen.frame.size) else {
                    self.onSaveError?()
                    return
                }
                if quickSave {
                    self.onQuickSave?(composite)
                } else {
                    if !self.state.isClickThrough { self.toggleClickThrough() }
                    self.onSnapshot?(composite, scale)
                }
            } catch {
                if self.overlayView === canvas { self.onSaveError?() }
            }
        }
    }

    fileprivate static func drawAnnotations(_ strokes: [WhiteboardAnnotation], in context: CGContext) {
        var number = 0
        for stroke in strokes {
            if stroke.tool == .number { number += 1 }
            stroke.draw(in: context, number: number)
        }
    }

    private static func composite(base: CGImage, strokes: [WhiteboardAnnotation], viewSize: CGSize) -> CGImage? {
        let cs = ImageDocument.compatibleColorSpace(for: base)
        guard let ctx = ImageDocument.bitmap(width: base.width, height: base.height, colorSpace: cs) else { return nil }
        ctx.draw(base, in: CGRect(x: 0, y: 0, width: base.width, height: base.height))
        let sx = CGFloat(base.width) / max(1, viewSize.width)
        let sy = CGFloat(base.height) / max(1, viewSize.height)
        ctx.translateBy(x: 0, y: CGFloat(base.height))
        ctx.scaleBy(x: sx, y: -sy)
        drawAnnotations(strokes, in: ctx)
        return ctx.makeImage()
    }
}

@MainActor
private final class WhiteboardCanvasView: NSView, NSTextFieldDelegate {
    private struct LaserSample {
        let point: CGPoint
        let time: CFAbsoluteTime
    }

    private let state: WhiteboardState
    private var strokes: [WhiteboardAnnotation] = []
    private var activeStroke: WhiteboardAnnotation?
    private var laserSamples: [LaserSample] = []
    private var laserTimer: Timer?
    private var undoStack: [[WhiteboardAnnotation]] = []
    private var redoStack: [[WhiteboardAnnotation]] = []
    private var isErasing = false
    private var checkpointedEraser = false
    private var textDraft: WhiteboardAnnotation?
    private var editingLabelIndex: Int?
    private let textEditor = AnnotationTextEditor()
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
        finishText(commit: true)
        guard let prior = undoStack.popLast() else { return }
        redoStack.append(strokes)
        strokes = prior
        updateHistory()
    }

    func redoLast() {
        finishText(commit: true)
        guard let next = redoStack.popLast() else { return }
        undoStack.append(strokes)
        strokes = next
        updateHistory()
    }

    func clearAll() {
        finishText(commit: false)
        if !strokes.isEmpty {
            checkpoint()
            strokes.removeAll()
        }
        activeStroke = nil
        laserSamples.removeAll()
        updateHistory()
    }

    private func checkpoint() {
        undoStack.append(strokes)
        if undoStack.count > 60 { undoStack.removeFirst() }
        redoStack.removeAll()
    }

    private func updateHistory() {
        state.canUndo = !undoStack.isEmpty
        state.canRedo = !redoStack.isEmpty
        state.canClear = !strokes.isEmpty
        needsDisplay = true
    }

    func exportStrokes() -> [WhiteboardAnnotation] { strokes }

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

        PresentationWhiteboard.drawAnnotations(strokes, in: ctx)
        activeStroke?.draw(in: ctx, number: 0)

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
            if event.modifierFlags.contains(.shift) { redoLast() } else { undoLast() }
            return
        }
        switch event.charactersIgnoringModifiers {
        case "1": state.selectTool(.pen)
        case "2": state.selectTool(.arrow)
        case "3": state.selectTool(.highlighter)
        case "4": state.selectTool(.laser)
        case "5": state.selectTool(.rectangle)
        case "6": state.selectTool(.ellipse)
        case "7": state.selectTool(.number)
        case "8": state.selectTool(.label)
        case "9": state.selectTool(.eraser)
        default: super.keyDown(with: event)
        }
    }

    override func mouseDown(with event: NSEvent) {
        if finishText(commit: true) { return }
        if window?.isKeyWindow == false {
            window?.makeKey()
            window?.makeFirstResponder(self)
        }
        let point = convert(event.locationInWindow, from: nil)
        if event.clickCount == 2, state.tool != .eraser, state.tool != .laser,
           let index = strokes.lastIndex(where: { $0.tool == .label && $0.hits(point) }) {
            beginText(strokes[index], index: index)
            return
        }
        switch state.tool {
        case .laser:
            appendLaser(point)
        case .eraser:
            isErasing = true
            checkpointedEraser = false
            erase(at: point)
        case .number:
            checkpoint()
            strokes.append(WhiteboardAnnotation(tool: .number, color: state.color, points: [point]))
            updateHistory()
        default:
            activeStroke = WhiteboardAnnotation(tool: state.tool, color: state.color, points: [point])
            needsDisplay = true
        }
    }

    override func mouseDragged(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        if isErasing {
            erase(at: point)
        } else if let activeStroke {
            self.activeStroke = updated(activeStroke, at: point)
            needsDisplay = true
        } else if state.tool == .laser {
            appendLaser(point)
        }
    }

    override func mouseUp(with event: NSEvent) {
        defer {
            activeStroke = nil
            isErasing = false
            needsDisplay = true
        }
        guard let draft = activeStroke else { return }
        let stroke = updated(draft, at: convert(event.locationInWindow, from: nil))
        if stroke.tool == .label {
            beginText(stroke, index: nil)
        } else if isDrawable(stroke) {
            checkpoint()
            strokes.append(stroke)
            updateHistory()
        }
    }

    private func isDrawable(_ stroke: WhiteboardAnnotation) -> Bool {
        guard let first = stroke.points.first, let last = stroke.points.last else { return false }
        if stroke.tool == .rectangle || stroke.tool == .ellipse {
            return abs(last.x - first.x) >= 4 && abs(last.y - first.y) >= 4
        }
        return stroke.points.dropFirst().contains { $0 != first }
    }

    private func updated(_ stroke: WhiteboardAnnotation, at point: CGPoint) -> WhiteboardAnnotation {
        var result = stroke
        switch stroke.tool {
        case .pen, .highlighter: result.points.append(point)
        default: result.points = [stroke.points[0], point]
        }
        return result
    }

    private func erase(at point: CGPoint) {
        guard let index = strokes.lastIndex(where: { $0.hits(point) }) else { return }
        if !checkpointedEraser {
            checkpoint()
            checkpointedEraser = true
        }
        strokes.remove(at: index)
        updateHistory()
    }

    private func beginText(_ stroke: WhiteboardAnnotation, index: Int?) {
        var draft = stroke
        let anchor = stroke.points[0]
        let end = stroke.points.last ?? anchor
        let position = end == anchor ? CGPoint(x: anchor.x + 24, y: anchor.y - 24) : end
        let origin = CGPoint(x: max(8, min(bounds.maxX - 266, position.x)),
                             y: max(8, min(bounds.maxY - 34, position.y)))
        if index == nil { draft.points = [anchor, origin] }
        textDraft = draft
        editingLabelIndex = index
        textEditor.begin(
            in: self, frame: CGRect(origin: origin, size: CGSize(width: 258, height: 30)), fontSize: 18,
            pixelOrigin: origin, isCallout: true, color: stroke.color,
            existing: index.flatMap { _ in draft.layer.flatMap(AnnotationTextEditor.ExistingText.init) },
            placeholder: L10n.t("输入短标签，回车确认", "Type a label and press Return"), compact: true
        ) { addSubview($0) }
    }

    @discardableResult
    func finishText(commit: Bool) -> Bool {
        guard let value = textEditor.end(in: self), var draft = textDraft else { return false }
        defer { textDraft = nil; editingLabelIndex = nil; needsDisplay = true }
        guard commit else { return true }
        draft.text = String(value.value.prefix(24))
        if let index = editingLabelIndex, strokes.indices.contains(index) {
            guard strokes[index].text != draft.text else { return true }
            checkpoint()
            if draft.text.isEmpty { strokes.remove(at: index) }
            else { strokes[index] = draft }
        } else if !draft.text.isEmpty {
            checkpoint()
            strokes.append(draft)
        }
        updateHistory()
        return true
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        if selector == #selector(insertNewline(_:)) { return finishText(commit: true) }
        if selector == #selector(cancelOperation(_:)) { return finishText(commit: false) }
        return false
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
    let redo: () -> Void
    let clear: () -> Void
    let snapshot: () -> Void
    let quickSave: () -> Void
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
                HStack(spacing: 4) {
                    AirPanelDragGrip(height: 32, onDoubleClick: toggleCollapse)
                    AirLiveDot(color: modeAccent, pulsing: !state.isClickThrough)
                        .allowsHitTesting(false)
                    Divider().frame(height: 18)

                    ForEach([WhiteboardTool.pen, .arrow, .highlighter, .laser, .eraser]) { tool in
                        AirIconButton(
                            icon: tool.symbol,
                            title: tool.title,
                            isSelected: state.tool == tool && !state.isClickThrough,
                            size: CGSize(width: 30, height: 32)
                        ) {
                            state.selectTool(tool)
                            if state.isClickThrough { toggleClickThrough() }
                        }
                    }

                    Menu {
                        ForEach([WhiteboardTool.rectangle, .ellipse, .number, .label]) { tool in
                            Button {
                                state.selectTool(tool)
                                if state.isClickThrough { toggleClickThrough() }
                            } label: {
                                Label(tool.title, systemImage: tool.symbol)
                            }
                        }
                    } label: {
                        Image(systemName: [.rectangle, .ellipse, .number, .label].contains(state.tool) ? state.tool.symbol : "square.on.circle")
                            .frame(width: 24, height: 28)
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .accessibilityLabel(L10n.t("形状、步骤编号和标签", "Shapes, Step Numbers and Callouts"))
                    .fixedSize()
                    .help(L10n.t("形状、步骤编号和标签", "Shapes, Step Numbers and Callouts"))

                    // 1-click inline quick color dots for whiteboard arrows, pens, highlighter & laser.
                    AirColorSwatchGrid(
                        selected: state.color,
                        colors: [.red, .orange, .yellow, .green, .blue, .white],
                        dotSize: 14,
                        spacing: 4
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
                    AirIconButton(icon: "arrow.uturn.forward", title: L10n.t("重做 (⇧⌘Z)", "Redo (⇧⌘Z)"), isDisabled: !state.canRedo, size: CGSize(width: 30, height: 30), action: redo)
                    AirIconButton(icon: "trash", title: L10n.t("清屏", "Clear All"), isDisabled: !state.canClear, size: CGSize(width: 30, height: 30), action: clear)
                    AirIconButton(icon: "camera", title: L10n.t("把画板合成为截图", "Snapshot Whiteboard"), isDisabled: state.isSaving, size: CGSize(width: 30, height: 30), action: snapshot)
                    AirIconButton(icon: "square.and.arrow.down", title: L10n.t("快速保存到预设目录", "Quick Save to Default Folder"), isDisabled: state.isSaving, size: CGSize(width: 30, height: 30), action: quickSave)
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
