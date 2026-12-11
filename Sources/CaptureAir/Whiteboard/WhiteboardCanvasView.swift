import AppKit
import CaptureAirCore

@MainActor
final class WhiteboardCanvasView: NSView, NSTextFieldDelegate {
    private struct LaserSample {
        let point: CGPoint
        let time: CFAbsoluteTime
    }

    private let state: WhiteboardState
    private var history = WhiteboardHistory()
    private var strokes: [WhiteboardAnnotation] { history.annotations }
    private var activeStroke: WhiteboardAnnotation?
    private var laserSamples: [LaserSample] = []
    private var laserTimer: Timer?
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
        guard history.undo() else { return }
        updateHistory()
    }

    func redoLast() {
        finishText(commit: true)
        guard history.redo() else { return }
        updateHistory()
    }

    func clearAll() {
        finishText(commit: false)
        if !strokes.isEmpty {
            history.edit { $0.removeAll() }
        }
        activeStroke = nil
        laserSamples.removeAll()
        updateHistory()
    }

    private func updateHistory() {
        state.canUndo = history.canUndo
        state.canRedo = history.canRedo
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

            if AirGlassRuntime.shared.isLiquidGlassActive {
                AirSelectionChrome.drawOutline(bounds.insetBy(dx: 2, dy: 2), in: ctx)
            } else {
                ctx.saveGState()
                ctx.setStrokeColor(AirTheme.selectionBlue.withAlphaComponent(0.75).cgColor)
                ctx.setLineWidth(4)
                ctx.stroke(bounds.insetBy(dx: 2, dy: 2))
                ctx.restoreGState()
            }
        } else {
            // Subtle dashed amber rim in Click-Through Mode (completely non-interactive).
            ctx.saveGState()
            ctx.setStrokeColor(NSColor.systemOrange.withAlphaComponent(0.45).cgColor)
            ctx.setLineWidth(2)
            ctx.setLineDash(phase: 0, lengths: [8, 6])
            ctx.stroke(bounds.insetBy(dx: 1, dy: 1))
            ctx.restoreGState()
        }

        WhiteboardSnapshot.drawAnnotations(strokes, in: ctx)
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
            let annotation = WhiteboardAnnotation(tool: .number, color: state.color, points: [point])
            history.edit { $0.append(annotation) }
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
            history.edit { $0.append(stroke) }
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
        history.edit(recordUndo: !checkpointedEraser) { $0.remove(at: index) }
        checkpointedEraser = true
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
            history.edit { marks in
                if draft.text.isEmpty { marks.remove(at: index) }
                else { marks[index] = draft }
            }
        } else if !draft.text.isEmpty {
            history.edit { $0.append(draft) }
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
