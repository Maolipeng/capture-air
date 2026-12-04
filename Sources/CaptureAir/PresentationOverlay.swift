import AppKit
import CaptureAirCore
import Observation
import SwiftUI

enum WhiteboardTool: String, CaseIterable, Identifiable {
    case pen, arrow, highlighter, laser

    var id: String { rawValue }

    var title: String {
        switch self {
        case .pen: "自由笔"
        case .arrow: "箭头"
        case .highlighter: "高亮"
        case .laser: "激光点"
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
    var isClickThrough = false
    var canUndo = false
}

@MainActor
final class PresentationWhiteboard {
    let state = WhiteboardState()
    private(set) var isActive = false

    private var overlayPanel: NSPanel?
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

        let panel = NSPanel(
            contentRect: screen.frame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered, defer: false, screen: screen
        )
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = false
        panel.level = .statusBar
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.setFrame(screen.frame, display: true)

        let canvas = WhiteboardCanvasView(frame: CGRect(origin: .zero, size: screen.frame.size), state: state)
        canvas.onStrokeCountChanged = { [weak self] count in
            self?.state.canUndo = count > 0
        }
        panel.contentView = canvas
        panel.orderFrontRegardless()

        overlayPanel = panel
        overlayView = canvas

        let toolbarView = NSHostingView(rootView: WhiteboardToolbarView(
            state: state,
            toggleClickThrough: { [weak self] in self?.toggleClickThrough() },
            undo: { [weak self] in self?.overlayView?.undoLast() },
            clear: { [weak self] in self?.overlayView?.clearAll() },
            snapshot: { [weak self] in self?.captureCompositeSnapshot() },
            close: { [weak self] in self?.stop() }
        ))
        let tbSize = toolbarView.fittingSize
        toolbarView.sizingOptions = []
        let vis = screen.visibleFrame
        let tbRect = CGRect(x: vis.midX - tbSize.width / 2, y: vis.minY + 24, width: tbSize.width, height: tbSize.height)
        let tbPanel = NSPanel(
            contentRect: tbRect,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered, defer: false, screen: screen
        )
        tbPanel.backgroundColor = .clear
        tbPanel.isOpaque = false
        tbPanel.hasShadow = true
        tbPanel.isMovableByWindowBackground = true
        tbPanel.level = .screenSaver
        tbPanel.isReleasedWhenClosed = false
        tbPanel.hidesOnDeactivate = false
        tbPanel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        tbPanel.contentView = toolbarView
        tbPanel.orderFrontRegardless()
        toolbarPanel = tbPanel
    }

    func toggleClickThrough() {
        state.isClickThrough.toggle()
        overlayPanel?.ignoresMouseEvents = state.isClickThrough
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

    override var isFlipped: Bool { true }

    init(frame: CGRect, state: WhiteboardState) {
        self.state = state
        super.init(frame: frame)
    }

    required init?(coder: NSCoder) { nil }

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
        for s in strokes { s.draw(in: ctx) }
        activeStroke?.draw(in: ctx)

        if !laserSamples.isEmpty {
            let now = CFAbsoluteTimeGetCurrent()
            for (idx, sample) in laserSamples.enumerated() {
                let age = now - sample.time
                let alpha = max(0, 1 - age / 0.72)
                guard alpha > 0.02 else { continue }
                let radius: CGFloat = idx == laserSamples.count - 1 ? 8 : 5
                ctx.saveGState()
                ctx.setFillColor(CGColor(srgbRed: 1, green: 0.22, blue: 0.24, alpha: alpha * 0.85))
                ctx.fillEllipse(in: CGRect(x: sample.point.x - radius, y: sample.point.y - radius,
                                           width: radius * 2, height: radius * 2))
                ctx.restoreGState()
            }
        }
    }

    override func mouseDown(with event: NSEvent) {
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
    let undo: () -> Void
    let clear: () -> Void
    let snapshot: () -> Void
    let close: () -> Void

    var body: some View {
        AirFloatingChrome(cornerRadius: 22, padding: 8) {
            HStack(spacing: 5) {
                AirLiveDot(color: state.isClickThrough ? .orange : AirTheme.glacialBlue, pulsing: !state.isClickThrough)
                Text("画板")
                    .font(.system(size: 12, weight: .semibold))
                    .padding(.trailing, 2)

                Divider().frame(height: 16)

                ForEach(WhiteboardTool.allCases) { tool in
                    AirIconButton(
                        icon: tool.symbol,
                        title: tool.title,
                        isSelected: state.tool == tool && !state.isClickThrough,
                        size: CGSize(width: 28, height: 28)
                    ) {
                        state.tool = tool
                        if state.isClickThrough { toggleClickThrough() }
                    }
                }

                Menu {
                    ForEach(AnnotationColor.allCases) { c in
                        Button(c.title) { state.color = c }
                    }
                } label: {
                    Circle()
                        .fill(Color(nsColor: state.color.nsColor))
                        .overlay(Circle().strokeBorder(.white.opacity(0.8), lineWidth: 1.2))
                        .frame(width: 15, height: 15)
                        .frame(width: 28, height: 28)
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()

                Divider().frame(height: 16)

                Button(action: toggleClickThrough) {
                    Label(state.isClickThrough ? "恢复绘制" : "操作桌面", systemImage: state.isClickThrough ? "hand.draw" : "cursorarrow.click")
                        .font(.system(size: 11.5, weight: .medium))
                        .frame(width: 84, height: 26)
                        .background(
                            (state.isClickThrough ? Color.orange : AirTheme.glacialBlue).opacity(0.18),
                            in: Capsule()
                        )
                        .foregroundStyle(state.isClickThrough ? Color.orange : AirTheme.glacialBlue)
                }
                .buttonStyle(AirPressButtonStyle())

                AirIconButton(icon: "arrow.uturn.backward", title: "撤销", isDisabled: !state.canUndo, size: CGSize(width: 26, height: 26), action: undo)
                AirIconButton(icon: "trash", title: "清屏", isDisabled: !state.canUndo, size: CGSize(width: 26, height: 26), action: clear)
                AirIconButton(icon: "camera", title: "把画板合成为截图", size: CGSize(width: 26, height: 26), action: snapshot)
                Button("退出", action: close)
                    .controlSize(.small)
                    .padding(.leading, 2)
            }
            .padding(.horizontal, 4)
        }
    }
}
