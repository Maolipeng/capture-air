import AppKit
import SwiftUI

@MainActor
final class CaptureCanvasControls {
    private weak var view: CaptureCanvas?
    private let toolbarState: ToolbarState
    private let modeDockState: CaptureModeDockState
    private let topSafeInset: CGFloat
    private let showModeDock: Bool
    private let modeDockPosition: CaptureModeDockPosition
    private let onToolbarAction: (ToolbarAction) -> Void
    private let onModeAction: (QuickCaptureSwitchAction) -> Void
    private let onModeDockOriginRatioChanged: (CGPoint) -> Void
    private var modeDockCustomOrigin: CGPoint?
    private var toolbarCustomOrigin: CGPoint?
    private var toolbarDragOrigin: CGPoint?
    private var modeDock: NSView?
    private var sampledDockFrame: CGRect?
    private var draggingDock = false
    private var toolbar: NSView?
    private var sampledToolbarFrame: CGRect?
    private var draggingToolbar = false
    private var editingSelection: CGRect?

    init(
        view: CaptureCanvas, toolbarState: ToolbarState, modeDockState: CaptureModeDockState,
        topSafeInset: CGFloat, showModeDock: Bool, modeDockPosition: CaptureModeDockPosition,
        modeDockOrigin: CGPoint?,
        onToolbarAction: @escaping (ToolbarAction) -> Void,
        onModeAction: @escaping (QuickCaptureSwitchAction) -> Void,
        onModeDockOriginRatioChanged: @escaping (CGPoint) -> Void
    ) {
        self.view = view
        self.toolbarState = toolbarState
        self.modeDockState = modeDockState
        self.topSafeInset = topSafeInset
        self.showModeDock = showModeDock
        self.modeDockPosition = modeDockPosition
        modeDockCustomOrigin = modeDockOrigin
        self.onToolbarAction = onToolbarAction
        self.onModeAction = onModeAction
        self.onModeDockOriginRatioChanged = onModeDockOriginRatioChanged
        AirGlassRuntime.shared.observeMaterial(of: self) { $0.refreshMaterial() }
    }

    private func refreshMaterial() {
        guard let view else { return }
        if let old = modeDock {
            let replacement = makeModeDock()
            view.replaceSubview(old, with: replacement)
            modeDock = replacement
        }
        if let old = toolbar {
            let replacement = makeToolbar()
            replacement.isHidden = old.isHidden
            view.replaceSubview(old, with: replacement)
            toolbar = replacement
        }
        layout(editingSelection: editingSelection)
        view.window?.invalidateCursorRects(for: view)
        view.needsDisplay = true
    }

    private var bounds: CGRect { view?.bounds ?? .zero }
    private var modeDockTopY: CGFloat { max(14, topSafeInset + 10) }
    var modeDockFrame: CGRect? { modeDock?.frame }

    func requestModeMenu() -> Bool {
        guard let dock = modeDock, !dock.isHidden else { return false }
        modeDockState.menuOpenRequest += 1
        return true
    }
    var toolbarFrame: CGRect? {
        guard let toolbar, !toolbar.isHidden else { return nil }
        return toolbar.frame
    }
    var topBadgeY: CGFloat {
        if let modeDock, modeDock.frame.minY < max(120, topSafeInset + 90) {
            return modeDock.frame.maxY + 12
        }
        return max(16, topSafeInset + 12)
    }

    func update(isEditing: Bool, selection: CGRect?, canUndo: Bool, canRedo: Bool, dragging: Bool) {
        if modeDock == nil || (isEditing && toolbar == nil) {
            configureWidths(editing: isEditing)
        }
        if showModeDock, modeDock == nil {
            let dock = makeModeDock()
            modeDock = dock
            view?.addSubview(dock)
        }
        if isEditing, toolbar == nil {
            let bar = makeToolbar()
            toolbar = bar
            view?.addSubview(bar, positioned: .below, relativeTo: modeDock)
        }
        toolbar?.isHidden = !isEditing
        toolbarState.canUndo = canUndo
        toolbarState.canRedo = canRedo
        modeDockState.isDimmed = dragging
        layout(editingSelection: isEditing ? selection : nil)
    }

    func layout(editingSelection: CGRect?) {
        self.editingSelection = editingSelection
        configureWidths(editing: editingSelection != nil)
        positionModeDock()
        positionToolbar()
        updateDockAppearance()
        updateToolbarAppearance()
    }

    private func configureWidths(editing: Bool) {
        let width = min(CaptureToolbar.fullWidth, max(1, bounds.width - 16))
        if toolbar == nil, toolbarState.availableWidth != width { toolbarState.availableWidth = width }
        let regularWidth: CGFloat = modeDockState.activeProjectKitBadge == nil ? 760 : 940
        let compact = bounds.width < regularWidth || (editing && bounds.height - topSafeInset < 340)
        if modeDockState.isCompact != compact { modeDockState.isCompact = compact }
    }

    func resetToolbarPosition() {
        toolbarCustomOrigin = nil
        toolbarDragOrigin = nil
    }

    func placeTextField(_ field: NSTextField) {
        view?.addSubview(field, positioned: .above, relativeTo: toolbar)
    }

    private func makeToolbar() -> NSView {
        let content = NSHostingView(rootView: CaptureToolbar(
            state: toolbarState,
            onDragDelta: { [weak self] delta in self?.moveToolbar(by: delta) },
            onDragEnded: { [weak self] in self?.finishToolbarDrag() },
            perform: { [weak self] in self?.onToolbarAction($0) }
        ))
        let size = content.fittingSize
        let radius: CGFloat = AirGlassRuntime.shared.isLiquidGlassActive ? 18 : 14
        return makeControlContainer(content: content, cornerRadius: radius, size: size)
    }

    private func positionToolbar() {
        guard let selection = editingSelection, let toolbar else { return }
        let top = max(8, topSafeInset + 8)
        let area = CGRect(x: 8, y: top, width: max(1, bounds.width - 16),
                          height: max(1, bounds.height - top - 8))
        // If the two rows cannot stack even at opposite edges, reserve a horizontal
        // lane for the compact dock and scroll the annotation tools beside it.
        var width = min(CaptureToolbar.fullWidth, area.width)
        if let dock = modeDock, area.height < toolbar.frame.height + dock.frame.height + CaptureControlPlacement.gap {
            let left = dock.frame.midX <= area.midX
            let x = left ? area.minX : area.maxX - dock.frame.width
            dock.setFrameOrigin(CGPoint(x: x, y: dock.frame.minY))
            width = min(width, max(1, area.width - dock.frame.width - CaptureControlPlacement.gap))
        }
        if toolbarState.availableWidth != width { toolbarState.availableWidth = width }
        if toolbar.frame.width != width {
            toolbar.setFrameSize(CGSize(width: width, height: toolbar.frame.height))
        }
        let placement = CaptureControlPlacement(
            area: area, selection: selection, size: toolbar.frame.size,
            selectionGap: AirGlassRuntime.shared.isLiquidGlassActive ? 16 : 8,
            custom: toolbarCustomOrigin
        )
        if let frame = placement.toolbar(avoiding: modeDockFrame) {
            toolbar.setFrameOrigin(CGPoint(x: frame.origin.x.rounded(), y: frame.origin.y.rounded()))
        } else if let dock = modeDock {
            // A centrally placed dock can split a short display into two unusable strips.
            // Move it temporarily to the nearest edge without persisting that adjustment.
            let y = dock.frame.midY <= area.midY ? area.minY : area.maxY - dock.frame.height
            dock.setFrameOrigin(CGPoint(x: dock.frame.minX.rounded(), y: y.rounded()))
            if let frame = placement.toolbar(avoiding: dock.frame) {
                toolbar.setFrameOrigin(CGPoint(x: frame.origin.x.rounded(), y: frame.origin.y.rounded()))
            } else if let frame = placement.toolbar(avoiding: nil) {
                toolbar.setFrameOrigin(CGPoint(x: frame.origin.x.rounded(), y: frame.origin.y.rounded()))
            }
        }
    }

    private func finishToolbarDrag() {
        guard let toolbar else { return }
        draggingToolbar = false
        toolbarCustomOrigin = toolbar.frame.origin
        toolbarDragOrigin = nil
        updateToolbarAppearance()
        if let view { view.window?.invalidateCursorRects(for: view) }
        settle(toolbar)
    }

    private func settle(_ bar: NSView) {
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        let spring = CASpringAnimation(keyPath: "transform.scale")
        spring.fromValue = 0.99
        spring.toValue = 1
        spring.stiffness = 420
        spring.damping = 36
        spring.duration = spring.settlingDuration
        bar.layer?.add(spring, forKey: "captureBarRelease")
    }

    private func moveToolbar(by delta: CGSize) {
        guard let toolbar else { return }
        draggingToolbar = true
        let current = toolbarDragOrigin ?? toolbar.frame.origin
        toolbarDragOrigin = CGPoint(x: current.x + delta.width, y: current.y + delta.height)
        toolbarCustomOrigin = toolbarDragOrigin
        positionToolbar()
    }

    private func makeModeDock() -> NSView {
        if AirGlassRuntime.shared.isLiquidGlassActive, #available(macOS 26.0, *) {
            let glass = NSGlassEffectView()
            glass.cornerRadius = CaptureModeDock.glassCornerRadius
            sampledDockFrame = nil
            glass.style = .regular
            glass.appearance = NSAppearance(named: .aqua)
            let content = makeModeDockContent(usesGlass: true)
            let size = content.fittingSize
            glass.setFrameSize(size)
            content.frame = CGRect(origin: .zero, size: size)
            content.autoresizingMask = [.width, .height]
            glass.contentView = content
            return glass
        }

        let content = makeModeDockContent(usesGlass: false)
        return makeControlContainer(content: content, cornerRadius: 15, size: content.fittingSize)
    }

    private func makeModeDockContent(usesGlass: Bool) -> NSHostingView<CaptureModeDock> {
        modeDockState.editingToolbarInWindow = { [weak self] in
            guard let self, let frame = self.toolbarFrame else { return nil }
            return self.view?.convert(frame, to: nil)
        }
        let content = NSHostingView(rootView: CaptureModeDock(
            state: modeDockState,
            usesGlass: usesGlass,
            onAction: { [weak self] action in self?.onModeAction(action) },
            onDragDelta: { [weak self] delta in self?.moveModeDock(by: delta) },
            onSizeChanged: { [weak self] size in self?.resizeModeDock(to: size) },
            onDragEnded: { [weak self] in self?.finishDockDrag() }
        ))
        return content
    }

    private func makeControlContainer(content: NSView, cornerRadius: CGFloat, size: CGSize) -> NSView {
        if AirGlassRuntime.shared.isLiquidGlassActive, #available(macOS 26.0, *) {
            // Native AppKit NSGlassEffectView (.regular) without extra tintColor preserves crisp optical refraction.
            let glass = NSGlassEffectView(frame: CGRect(origin: .zero, size: size))
            glass.cornerRadius = cornerRadius
            glass.style = .regular
            sampledToolbarFrame = nil
            content.frame = CGRect(origin: .zero, size: size)
            content.autoresizingMask = [.width, .height]
            glass.contentView = content
            return glass
        }
        let background = NSVisualEffectView(frame: CGRect(origin: .zero, size: size))
        background.material = .popover
        background.blendingMode = .withinWindow
        background.state = .active
        background.wantsLayer = true
        background.layer?.cornerRadius = cornerRadius
        background.layer?.masksToBounds = true
        content.frame = CGRect(origin: .zero, size: size)
        content.autoresizingMask = [.width, .height]
        background.addSubview(content)
        return background
    }

    private func resizeModeDock(to size: CGSize) {
        guard let modeDock, size.width > 0, size.height > 0, modeDock.frame.size != size else { return }
        modeDock.setFrameSize(size)
        layout(editingSelection: editingSelection)
        if let view {
            view.window?.invalidateCursorRects(for: view)
            view.needsDisplay = true
        }
    }

    private func positionModeDock() {
        guard let modeDock else { return }
        let size = modeDock.frame.size
        let margin: CGFloat = 10
        let minY = max(margin, topSafeInset + 8)
        let defaultOrigin: CGPoint = switch modeDockPosition {
        case .topCenter:
            CGPoint(x: bounds.midX - size.width / 2, y: modeDockTopY)
        case .topLeft:
            CGPoint(x: margin + 8, y: modeDockTopY)
        case .topRight:
            CGPoint(x: bounds.maxX - size.width - margin - 8, y: modeDockTopY)
        case .bottomCenter:
            CGPoint(x: bounds.midX - size.width / 2, y: bounds.maxY - size.height - 28)
        }
        let rawOrigin = modeDockCustomOrigin ?? defaultOrigin
        let clampedX = min(max(margin, rawOrigin.x), max(margin, bounds.maxX - size.width - margin)).rounded()
        let clampedY = min(max(minY, rawOrigin.y), max(minY, bounds.maxY - size.height - margin)).rounded()
        modeDock.setFrameOrigin(CGPoint(x: clampedX, y: clampedY))
    }

    // Sample the frozen desktop, not the dimming mask or the glass itself.
    // Cache the result across canvas layout passes and defer changes during a drag.
    private func updateDockAppearance() {
        updateGlassAppearance(for: modeDock, sampledFrame: &sampledDockFrame, isDragging: draggingDock, accountForDimming: false)
    }

    private func updateToolbarAppearance() {
        updateGlassAppearance(for: toolbar, sampledFrame: &sampledToolbarFrame, isDragging: draggingToolbar, accountForDimming: true)
    }

    private func updateGlassAppearance(
        for bar: NSView?,
        sampledFrame: inout CGRect?,
        isDragging: Bool,
        accountForDimming: Bool
    ) {
        guard !isDragging, let bar, !bar.isHidden, let view,
              AirGlassRuntime.shared.isLiquidGlassActive, sampledFrame != bar.frame,
              bounds.width > 0, bounds.height > 0 else { return }
        let image = view.desktopDocument.sourceImage
        let pixels = bar.frame.applying(CGAffineTransform(
            scaleX: CGFloat(image.width) / bounds.width, y: CGFloat(image.height) / bounds.height
        )).integral
        guard let region = image.cropping(to: pixels),
              let space = CGColorSpace(name: CGColorSpace.genericGrayGamma2_2),
              let context = CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8,
                                      bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.none.rawValue),
              let data = context.data else { return }
        context.interpolationQuality = .high
        context.draw(region, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        sampledFrame = bar.frame
        var luma = Double(data.load(as: UInt8.self))
        if accountForDimming, let selection = editingSelection {
            let inside = bar.frame.intersection(selection)
            let area = max(1, bar.frame.width * bar.frame.height)
            let insideRatio = (inside.width * inside.height) / area
            // Outside the selection, the capture dim mask lowers underlying brightness by ~42%.
            luma *= (0.58 + 0.42 * insideRatio)
        }
        let appearance: NSAppearance.Name = luma < 92 ? .darkAqua : .aqua
        if bar.appearance?.name != appearance { bar.appearance = NSAppearance(named: appearance) }
    }

    private func moveModeDock(by delta: CGSize) {
        guard let modeDock else { return }
        draggingDock = true
        let previousBadgeY = topBadgeY
        let current = modeDockCustomOrigin ?? modeDock.frame.origin
        modeDockCustomOrigin = CGPoint(x: current.x + delta.width, y: current.y + delta.height)
        positionModeDock()
        // Save the dragged origin before any automatic edge adjustment.
        modeDockCustomOrigin = modeDock.frame.origin
        positionToolbar()
        // Only the hint badge (including its shadow) follows the dock on the canvas.
        let badgeY = topBadgeY
        if previousBadgeY != badgeY {
            view?.setNeedsDisplay(CGRect(x: bounds.minX, y: min(previousBadgeY, badgeY) - 24,
                                         width: bounds.width, height: abs(previousBadgeY - badgeY) + 80))
        }
    }

    private func finishDockDrag() {
        draggingDock = false
        updateDockAppearance()
        if let origin = modeDockCustomOrigin, bounds.width > 0, bounds.height > 0 {
            onModeDockOriginRatioChanged(CGPoint(x: origin.x / bounds.width, y: origin.y / bounds.height))
        }
        if let view { view.window?.invalidateCursorRects(for: view) }
        if let modeDock { settle(modeDock) }
    }
}
