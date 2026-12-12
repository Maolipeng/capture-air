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
    private var toolbarHosting: NSHostingView<CaptureToolbar>?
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
    }

    private var bounds: CGRect { view?.bounds ?? .zero }
    private var modeDockTopY: CGFloat { max(14, topSafeInset + 10) }
    var modeDockFrame: CGRect? { modeDock?.frame }

    func requestModeMenu() -> Bool {
        guard let dock = modeDock, !dock.isHidden, AirGlassRuntime.shared.isLiquidGlassActive else { return false }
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
        positionToolbar()
        positionModeDock()
    }

    func resetToolbarPosition() { toolbarCustomOrigin = nil }

    func placeTextField(_ field: NSTextField) {
        view?.addSubview(field, positioned: .above, relativeTo: toolbar)
    }

    private func makeToolbar() -> NSView {
        let content = NSHostingView(rootView: CaptureToolbar(
            state: toolbarState,
            onDragDelta: { [weak self] delta in self?.moveToolbar(by: delta) },
            perform: { [weak self] in self?.onToolbarAction($0) }
        ))
        toolbarHosting = content
        let size = content.fittingSize
        return makeControlContainer(content: content, cornerRadius: 14, size: size)
    }

    private func positionToolbar() {
        guard let selection = editingSelection, let toolbar else { return }
        if let hosting = toolbarHosting {
            let fitted = hosting.fittingSize
            if abs(fitted.width - toolbar.frame.width) > 0.5 || abs(fitted.height - toolbar.frame.height) > 0.5 {
                toolbar.setFrameSize(fitted)
            }
        }
        let size = toolbar.frame.size
        let margin: CGFloat = 8
        let selectionGap: CGFloat = AirGlassRuntime.shared.isLiquidGlassActive ? 16 : margin
        let minTop = max(margin, topSafeInset + margin)
        let defaultX = max(margin, min(selection.maxX - size.width, bounds.maxX - size.width - margin))
        let below = selection.maxY + selectionGap
        // Leave room for the dimension badge above the selection as well.
        let above = selection.minY - size.height - 24 - selectionGap
        let bottom = bounds.maxY - size.height - margin
        let defaultY = below <= bottom ? below : above >= minTop ? above : bottom
        let rawOrigin = toolbarCustomOrigin ?? CGPoint(x: defaultX, y: defaultY)
        let clampedX = min(max(margin, rawOrigin.x), max(margin, bounds.maxX - size.width - margin))
        let clampedY = min(max(minTop, rawOrigin.y), max(minTop, bounds.maxY - size.height - margin))
        toolbar.setFrameOrigin(CGPoint(x: clampedX, y: clampedY))
    }

    private func moveToolbar(by delta: CGSize) {
        guard let toolbar else { return }
        let current = toolbarCustomOrigin ?? toolbar.frame.origin
        toolbarCustomOrigin = CGPoint(x: current.x + delta.width, y: current.y + delta.height)
        positionToolbar()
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
        let content = NSHostingView(rootView: CaptureModeDock(
            state: modeDockState,
            usesGlass: usesGlass,
            onAction: { [weak self] action in self?.onModeAction(action) },
            onDragDelta: { [weak self] delta in self?.moveModeDock(by: delta) },
            onSizeChanged: { [weak self] size in self?.resizeModeDock(to: size) }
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
        positionModeDock()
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
        if bounds.width > 0 && bounds.height > 0 {
            let origin = modeDock.frame.origin
            onModeDockOriginRatioChanged(CGPoint(x: origin.x / bounds.width, y: origin.y / bounds.height))
        }
        view?.needsDisplay = true
    }
}
