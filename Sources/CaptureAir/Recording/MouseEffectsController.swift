import AppKit

// MARK: - Mouse Trail & Click Ripple Overlay (Captured Into Video via SCContentFilter exceptingWindows)

@MainActor
private final class MouseEffectsCanvasView: NSView {
    struct TrailPoint {
        let point: CGPoint
        let time: CFAbsoluteTime
    }

    struct RippleEffect {
        let point: CGPoint
        let startTime: CFAbsoluteTime
        let isRightClick: Bool
    }

    var trailPoints: [TrailPoint] = []
    var ripples: [RippleEffect] = []
    let trailLifetime: CFAbsoluteTime = 0.34
    let rippleLifetime: CFAbsoluteTime = 0.36

    override var isOpaque: Bool { false }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        ctx.clear(bounds)
        let now = CFAbsoluteTimeGetCurrent()

        // 1. Silky tapered glacial-blue cursor motion trail
        if trailPoints.count >= 2 {
            ctx.saveGState()
            ctx.setLineCap(.round)
            ctx.setLineJoin(.round)

            for i in 1..<trailPoints.count {
                let p0 = trailPoints[i - 1]
                let p1 = trailPoints[i]
                let dist = hypot(p1.point.x - p0.point.x, p1.point.y - p0.point.y)
                if dist > 220 { continue }

                let age = now - p1.time
                let life = max(0, min(1, 1.0 - age / trailLifetime))
                if life <= 0.01 { continue }
                let ease = CGFloat(life * life)

                // Outer soft glow ribbon
                ctx.setStrokeColor(CGColor(srgbRed: 0.37, green: 0.65, blue: 1.0, alpha: ease * 0.42))
                ctx.setLineWidth(2.4 + ease * 9.0)
                ctx.move(to: p0.point)
                ctx.addLine(to: p1.point)
                ctx.strokePath()

                // Crisp bright core ribbon
                ctx.setStrokeColor(CGColor(srgbRed: 0.76, green: 0.91, blue: 1.0, alpha: ease * 0.90))
                ctx.setLineWidth(1.1 + ease * 3.6)
                ctx.move(to: p0.point)
                ctx.addLine(to: p1.point)
                ctx.strokePath()
            }

            // Soft cursor tip halo while actively moving
            if let tip = trailPoints.last {
                let tipLife = max(0, min(1, 1.0 - (now - tip.time) / trailLifetime))
                if tipLife > 0.05 {
                    let a = CGFloat(tipLife)
                    let r: CGFloat = 5.5 + a * 3.5
                    let haloRect = CGRect(x: tip.point.x - r, y: tip.point.y - r, width: r * 2, height: r * 2)
                    ctx.setFillColor(CGColor(srgbRed: 0.50, green: 0.78, blue: 1.0, alpha: a * 0.45))
                    ctx.fillEllipse(in: haloRect)
                }
            }
            ctx.restoreGState()
        }

        // 2. Crisp expanding left-click (cyan-blue) & right-click (warm amber) ripples
        for ripple in ripples {
            let progress = max(0, min(1, (now - ripple.startTime) / rippleLifetime))
            guard progress < 1.0 else { continue }
            let eased = 1.0 - pow(1.0 - progress, 2.2)
            let alpha = CGFloat(1.0 - progress)
            let radius = CGFloat(8.0 + eased * 24.0)
            let rect = CGRect(x: ripple.point.x - radius, y: ripple.point.y - radius, width: radius * 2, height: radius * 2)

            ctx.saveGState()
            if ripple.isRightClick {
                ctx.setFillColor(CGColor(srgbRed: 1.0, green: 0.62, blue: 0.18, alpha: alpha * 0.22))
                ctx.fillEllipse(in: rect)
                ctx.setStrokeColor(CGColor(srgbRed: 1.0, green: 0.65, blue: 0.20, alpha: alpha * 0.92))
            } else {
                ctx.setFillColor(CGColor(srgbRed: 0.30, green: 0.72, blue: 1.0, alpha: alpha * 0.22))
                ctx.fillEllipse(in: rect)
                ctx.setStrokeColor(CGColor(srgbRed: 0.35, green: 0.76, blue: 1.0, alpha: alpha * 0.92))
            }
            ctx.setLineWidth(2.6)
            ctx.strokeEllipse(in: rect)
            ctx.restoreGState()
        }
    }
}

@MainActor
final class MouseEffectsController {
    let overlayPanel: NSPanel
    private let canvasView: MouseEffectsCanvasView
    private let desktopRegion: CGRect
    private var clickGlobalMonitor: Any?
    private var clickLocalMonitor: Any?
    private var tickTimer: Timer?
    private var lastSampledPoint: CGPoint?
    private var needsFinalClear = false

    var showTrail: Bool = false {
        didSet {
            if !showTrail {
                canvasView.trailPoints.removeAll()
                lastSampledPoint = nil
                canvasView.needsDisplay = true
            }
        }
    }
    var showRipple: Bool = false

    var windowID: CGWindowID {
        CGWindowID(overlayPanel.windowNumber)
    }

    init(desktopRegion: CGRect) {
        self.desktopRegion = desktopRegion
        let panel = NSPanel(
            contentRect: desktopRegion,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered, defer: false
        )
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.level = .screenSaver
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        let view = MouseEffectsCanvasView(frame: CGRect(origin: .zero, size: desktopRegion.size))
        panel.contentView = view
        self.overlayPanel = panel
        self.canvasView = view
    }

    func prepareOnScreen() {
        overlayPanel.orderFrontRegardless()
    }

    func start(showTrail: Bool, showRipple: Bool) {
        stopMonitors()
        self.showTrail = showTrail
        self.showRipple = showRipple
        overlayPanel.orderFrontRegardless()

        let eventMask: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .mouseMoved, .leftMouseDragged, .rightMouseDragged]
        clickGlobalMonitor = NSEvent.addGlobalMonitorForEvents(matching: eventMask) { [weak self] event in
            let type = event.type
            let loc = NSEvent.mouseLocation
            Task { @MainActor in self?.handlePointerEvent(type: type, at: loc) }
        }
        clickLocalMonitor = NSEvent.addLocalMonitorForEvents(matching: eventMask) { [weak self] event in
            let type = event.type
            let loc = NSEvent.mouseLocation
            Task { @MainActor in self?.handlePointerEvent(type: type, at: loc) }
            return event
        }
    }

    func stop() {
        stopMonitors()
        canvasView.trailPoints.removeAll()
        canvasView.ripples.removeAll()
        overlayPanel.orderOut(nil)
    }

    private func stopMonitors() {
        stopTickTimer()
        if let clickGlobalMonitor { NSEvent.removeMonitor(clickGlobalMonitor) }
        if let clickLocalMonitor { NSEvent.removeMonitor(clickLocalMonitor) }
        clickGlobalMonitor = nil
        clickLocalMonitor = nil
    }

    private func ensureTickTimerRunning() {
        guard tickTimer == nil else { return }
        tickTimer = Timer.scheduledTimer(withTimeInterval: 1.0 / 60.0, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
    }

    private func stopTickTimer() {
        tickTimer?.invalidate()
        tickTimer = nil
    }

    private func handlePointerEvent(type: NSEvent.EventType, at screenPoint: CGPoint) {
        switch type {
        case .leftMouseDown:
            recordClick(at: screenPoint, isRight: false)
        case .rightMouseDown:
            recordClick(at: screenPoint, isRight: true)
        case .mouseMoved, .leftMouseDragged, .rightMouseDragged:
            recordTrailSample(at: screenPoint, now: CFAbsoluteTimeGetCurrent())
        default:
            break
        }
    }

    private func recordClick(at screenPoint: CGPoint, isRight: Bool) {
        guard showRipple else { return }
        guard desktopRegion.insetBy(dx: -36, dy: -36).contains(screenPoint) else { return }
        let local = CGPoint(x: screenPoint.x - desktopRegion.minX, y: screenPoint.y - desktopRegion.minY)
        canvasView.ripples.append(.init(point: local, startTime: CFAbsoluteTimeGetCurrent(), isRightClick: isRight))
        needsFinalClear = true
        canvasView.needsDisplay = true
        ensureTickTimerRunning()
    }

    private func recordTrailSample(at screenPt: CGPoint, now: CFAbsoluteTime) {
        guard showTrail else { return }
        guard desktopRegion.insetBy(dx: -24, dy: -24).contains(screenPt) else { return }
        let local = CGPoint(x: screenPt.x - desktopRegion.minX, y: screenPt.y - desktopRegion.minY)
        let movedEnough: Bool
        if let last = lastSampledPoint {
            movedEnough = hypot(local.x - last.x, local.y - last.y) >= 1.5
        } else {
            movedEnough = true
        }
        guard movedEnough else { return }
        lastSampledPoint = local
        canvasView.trailPoints.append(.init(point: local, time: now))
        if canvasView.trailPoints.count > 48 {
            canvasView.trailPoints.removeFirst(canvasView.trailPoints.count - 48)
        }
        needsFinalClear = true
        canvasView.needsDisplay = true
        ensureTickTimerRunning()
    }

    private func tick() {
        let now = CFAbsoluteTimeGetCurrent()

        if showTrail {
            recordTrailSample(at: NSEvent.mouseLocation, now: now)
        }

        let trailCutoff = now - canvasView.trailLifetime
        canvasView.trailPoints.removeAll { $0.time < trailCutoff }
        let rippleCutoff = now - canvasView.rippleLifetime
        canvasView.ripples.removeAll { $0.startTime < rippleCutoff }

        let hasActiveVisuals = !canvasView.trailPoints.isEmpty || !canvasView.ripples.isEmpty
        if hasActiveVisuals {
            needsFinalClear = true
            canvasView.needsDisplay = true
        } else if needsFinalClear {
            needsFinalClear = false
            canvasView.needsDisplay = true
            stopTickTimer()
        } else {
            stopTickTimer()
        }
    }
}
