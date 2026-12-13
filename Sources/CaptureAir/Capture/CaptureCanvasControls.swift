import AppKit
import SwiftUI

@MainActor
final class CaptureCanvasControls {
    private weak var view: NSView?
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
    private var toolbar: NSView?
    private var editingSelection: CGRect?

    init(
        view: NSView, toolbarState: ToolbarState, modeDockState: CaptureModeDockState,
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
    }

    private func configureWidths(editing: Bool) {
        let width = min(CaptureToolbar.fullWidth, max(1, bounds.width - 16))
        if toolbar == nil, toolbarState.availableWidth != width { toolbarState.availableWidth = width }
        let compact = bounds.width < 720 || (editing && bounds.height - topSafeInset < 340)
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
        return makeControlContainer(content: content, cornerRadius: 14, size: size)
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
            toolbar.setFrameOrigin(frame.origin)
        } else if let dock = modeDock {
            // A centrally placed dock can split a short display into two unusable strips.
            // Move it temporarily to the nearest edge without persisting that adjustment.
            let y = dock.frame.midY <= area.midY ? area.minY : area.maxY - dock.frame.height
            dock.setFrameOrigin(CGPoint(x: dock.frame.minX, y: y))
            if let frame = placement.toolbar(avoiding: dock.frame) {
                toolbar.setFrameOrigin(frame.origin)
            } else if let frame = placement.toolbar(avoiding: nil) {
                toolbar.setFrameOrigin(frame.origin)
            }
        }
    }

    private func finishToolbarDrag() {
        guard let toolbar else { return }
        toolbarCustomOrigin = toolbar.frame.origin
        toolbarDragOrigin = nil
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
        let current = toolbarDragOrigin ?? toolbar.frame.origin
        toolbarDragOrigin = CGPoint(x: current.x + delta.width, y: current.y + delta.height)
        toolbarCustomOrigin = toolbarDragOrigin
        positionToolbar()
        if let view { view.window?.invalidateCursorRects(for: view) }
    }

    private func makeModeDock() -> NSView {
        if AirGlassRuntime.shared.isLiquidGlassActive, #available(macOS 26.0, *) {
            let glass = NSGlassEffectView()
            glass.cornerRadius = CaptureModeDock.glassCornerRadius
            glass.style = .clear
            glass.appearance = NSAppearance(named: .darkAqua)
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
        if usesGlass {
            content.appearance = NSAppearance(named: .darkAqua)
        }
        return content
    }

    private func makeControlContainer(content: NSView, cornerRadius: CGFloat, size: CGSize) -> NSView {
        if AirGlassRuntime.shared.isLiquidGlassActive, #available(macOS 26.0, *) {
            // Native AppKit NSGlassEffectView (.regular) provides optical refraction + automatic legibility frost.
            let glass = NSGlassEffectView(frame: CGRect(origin: .zero, size: size))
            glass.cornerRadius = cornerRadius
            glass.style = .regular
            glass.tintColor = AirTheme.appKitGlassTint()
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
        let clampedX = min(max(margin, rawOrigin.x), max(margin, bounds.maxX - size.width - margin))
        let clampedY = min(max(minY, rawOrigin.y), max(minY, bounds.maxY - size.height - margin))
        modeDock.setFrameOrigin(CGPoint(x: clampedX, y: clampedY))
    }

    private func moveModeDock(by delta: CGSize) {
        guard let modeDock else { return }
        let current = modeDockCustomOrigin ?? modeDock.frame.origin
        modeDockCustomOrigin = CGPoint(x: current.x + delta.width, y: current.y + delta.height)
        positionModeDock()
        // Save the dragged origin before any automatic edge adjustment.
        modeDockCustomOrigin = modeDock.frame.origin
        if bounds.width > 0 && bounds.height > 0 {
            let origin = modeDock.frame.origin
            onModeDockOriginRatioChanged(CGPoint(x: origin.x / bounds.width, y: origin.y / bounds.height))
        }
        positionToolbar()
        if let view {
            view.window?.invalidateCursorRects(for: view)
            view.needsDisplay = true
        }
    }

    private func finishDockDrag() {
        if let modeDock { settle(modeDock) }
    }
}
