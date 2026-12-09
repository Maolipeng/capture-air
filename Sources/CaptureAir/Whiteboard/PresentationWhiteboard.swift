import AppKit
import CaptureAirCore
import SwiftUI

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

    var includeCursorInSnapshot: () -> Bool = { false }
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
        let includeCursor = includeCursorInSnapshot()
        let scale = max(1, screen.backingScaleFactor)
        Task { @MainActor [weak self] in
            guard let self, self.overlayView === canvas else { return }
            defer {
                if self.overlayView === canvas { self.state.isSaving = false }
            }
            do {
                let snap = try await ScreenCapture.snapshot(on: screen, includeWindows: false, includeCursor: includeCursor)
                guard self.overlayView === canvas else { return }
                guard let composite = WhiteboardSnapshot.composite(base: snap.image, strokes: strokes, viewSize: screen.frame.size) else {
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

}
