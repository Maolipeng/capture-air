import AppKit
import CaptureAirCore
import SwiftUI

@MainActor
final class CaptureCanvas: NSView, NSTextFieldDelegate {
    enum Drag {
        case select(CGPoint)
        case move(CGPoint, CGRect)
        case moveLayer(startPixel: CGPoint, original: AnnotationLayer)
        case resizeLayer(handle: AnnotationLayer.ControlHandle, original: AnnotationLayer)
        case resize(handle: CaptureSelectionGeometry.HandleKind, original: CGRect)
        case mark(startPixel: CGPoint, points: [CGPoint])
        case measure(start: CGPoint, end: CGPoint)
    }

    let toolbarState = ToolbarState()
    let modeDockState = CaptureModeDockState()
    var handlers = CaptureCanvasHandlers()
    var displaySync = CaptureCanvasDisplaySync()

    var areaSelection: CaptureAreaSelection
    private var externalGlobalSelection: CGRect?

    var mode: CaptureCanvasMode
    private let desktopImage: NSImage
    let targets: [WindowTarget]
    let desktopDocument: ImageDocument
    var document: ImageDocument
    var sourceViewRect: CGRect
    var capturedWindowImage: NSImage?
    var selection: CGRect?
    var hoveredWindow: WindowTarget?
    var previewLayer: AnnotationLayer?
    var selectedLayerID: UUID?
    lazy var redactionReview = CaptureRedactionReview(toolbar: toolbarState)
    var drag: Drag?
    private var tracking: NSTrackingArea?
    let textEditor = AnnotationTextEditor()
    var message: String?
    var mousePosition: CGPoint?
    private var selectionPointer: CGPoint?
    var colorFormat: ColorCopyFormat
    private let topSafeInset: CGFloat
    private let showModeDock: Bool
    private let modeDockPosition: CaptureModeDockPosition
    var measureStart: CGPoint?
    /// Behaviour toggles supplied by preferences (set by the session coordinator).
    var windowShadow = false
    var windowClickOutputs = false
    var showCrosshairGuides = false
    var spaceMoving = false
    var lastSelectPoint: CGPoint?
    var measureEnd: CGPoint?
    private let initialModeDockOrigin: CGPoint?
    lazy var controls = CaptureCanvasControls(
        view: self, toolbarState: toolbarState, modeDockState: modeDockState,
        topSafeInset: topSafeInset, showModeDock: showModeDock, modeDockPosition: modeDockPosition,
        modeDockOrigin: initialModeDockOrigin,
        onToolbarAction: { [weak self] in self?.perform($0) },
        onModeAction: { [weak self] in self?.switchMode($0) },
        onModeDockOriginRatioChanged: { [weak self] in self?.handlers.onModeDockOriginRatioChanged?($0) }
    )

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    var editingText: Bool { textEditor.isEditing }

    var selectionGeometry: CaptureSelectionGeometry {
        CaptureSelectionGeometry(sourceViewRect: sourceViewRect, imageBounds: document.fullBounds)
    }

    var scaleX: CGFloat { selectionGeometry.scaleX }
    var scaleY: CGFloat { selectionGeometry.scaleY }

    init(
        snapshot: ScreenCapture.Snapshot,
        mode: CaptureMode,
        sourceAppName: String?,
        sourceAppVersion: String?,
        defaultScale: ExportScale,
        colorFormat: ColorCopyFormat,
        captureBounds: CGRect,
        windowEdges: [CGRect],
        initialSelection: CGRect? = nil,
        showModeDock: Bool = true,
        modeDockPosition: CaptureModeDockPosition = .topCenter,
        visibleModeDockTabs: [QuickCaptureTab] = QuickCaptureTab.allCases,
        initialModeDockOriginRatio: CGPoint? = nil,
        activeProjectKitBadge: String? = nil
    ) {
        let frame = CGRect(origin: .zero, size: snapshot.screenFrame.size)
        areaSelection = CaptureAreaSelection(
            screenFrame: snapshot.screenFrame, captureBounds: captureBounds,
            windowEdges: windowEdges, localWindowEdges: snapshot.windows.map(\.rect)
        )
        self.desktopImage = NSImage(cgImage: snapshot.image, size: frame.size)
        self.sourceViewRect = frame
        let desktopDocument = ImageDocument(
            sourceImage: snapshot.image,
            sourceScale: snapshot.scaleFactor,
            sourceAppName: sourceAppName,
            sourceAppVersion: sourceAppVersion,
            capturedAt: snapshot.capturedAt,
            provenance: .uneditedCapture
        )
        self.desktopDocument = desktopDocument
        self.document = desktopDocument
        self.targets = snapshot.windows
        self.colorFormat = colorFormat
        self.topSafeInset = snapshot.topSafeInset
        self.showModeDock = showModeDock
        self.modeDockPosition = modeDockPosition
        initialModeDockOrigin = initialModeDockOriginRatio.map { ratio in
            CGPoint(x: ratio.x * frame.width, y: ratio.y * frame.height)
        }

        var initialMode = CaptureCanvasMode(mode)
        selection = initialMode.initialSelection(for: initialSelection, in: frame)
        self.mode = initialMode

        super.init(frame: frame)
        toolbarState.exportScale = defaultScale
        modeDockState.visibleTabs = visibleModeDockTabs
        modeDockState.activeProjectKitBadge = activeProjectKitBadge
        modeDockState.showMode(for: mode)
        setAccessibilityLabel(L10n.t("截图选区", "Capture Area"))
        wantsLayer = true
        refresh()
    }

    required init?(coder: NSCoder) { nil }

    // MARK: - Coordinate Conversion (View Points <-> Source Image Pixels)

    func toPixel(_ point: CGPoint) -> CGPoint { selectionGeometry.toPixel(point) }
    func toPixel(_ rect: CGRect) -> CGRect { selectionGeometry.toPixel(rect) }
    func toView(_ rect: CGRect) -> CGRect { selectionGeometry.toView(rect) }

    // MARK: - Tracking & Cursors

    override func updateTrackingAreas() {
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(
            rect: .zero, options: [.inVisibleRect, .activeAlways, .mouseMoved, .mouseEnteredAndExited],
            owner: self
        )
        addTrackingArea(area)
        tracking = area
        super.updateTrackingAreas()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard let window else { return }
        let pt = convert(window.mouseLocationOutsideOfEventStream, from: nil)
        mousePosition = pt
        updateSelectionPointer(pt)
        updateHoveredWindow(at: pt)
        needsDisplay = true
    }

    override func resetCursorRects() {
        let cursor: NSCursor
        switch mode.stage {
        case .selecting, .colorPicking, .measuring: cursor = .crosshair
        case .choosingWindow: cursor = .pointingHand
        case .loadingWindow: cursor = .arrow
        case .editing:
            cursor = switch toolbarState.tool {
            case .move: .openHand
            case .text: .iBeam
            default: .crosshair
            }
        }
        addCursorRect(bounds, cursor: cursor)
        if mode.stage == .editing, let selection {
            let band: CGFloat = 5
            addCursorRect(CGRect(x: selection.minX - band, y: selection.minY + band, width: band * 2, height: max(0, selection.height - band * 2)).intersection(bounds), cursor: .resizeLeftRight)
            addCursorRect(CGRect(x: selection.maxX - band, y: selection.minY + band, width: band * 2, height: max(0, selection.height - band * 2)).intersection(bounds), cursor: .resizeLeftRight)
            addCursorRect(CGRect(x: selection.minX + band, y: selection.minY - band, width: max(0, selection.width - band * 2), height: band * 2).intersection(bounds), cursor: .resizeUpDown)
            addCursorRect(CGRect(x: selection.minX + band, y: selection.maxY - band, width: max(0, selection.width - band * 2), height: band * 2).intersection(bounds), cursor: .resizeUpDown)
            for (kind, center) in selectionGeometry.handlePoints(of: selection) {
                let handle = CGRect(x: center.x - 5, y: center.y - 5, width: 10, height: 10)
                let cursor: NSCursor = switch kind {
                case .left, .right: .resizeLeftRight
                case .top, .bottom: .resizeUpDown
                default: .crosshair
                }
                addCursorRect(handle.intersection(bounds), cursor: cursor)
            }
        }
        if let frame = controls.toolbarFrame { addCursorRect(frame, cursor: .arrow) }
        if let frame = controls.modeDockFrame { addCursorRect(frame, cursor: .arrow) }
    }

    override func layout() {
        super.layout()
        controls.layout(editingSelection: mode.stage == .editing ? selection : nil)
    }

    /// Receives a live cross-screen selection rectangle in AppKit global coordinates from a sibling display.
    func setExternalGlobalSelection(_ globalRect: CGRect?) {
        let visible = globalRect.flatMap { areaSelection.visiblePart(of: $0) }
        guard visible != nil || externalGlobalSelection != nil else { return }
        externalGlobalSelection = visible
        needsDisplay = true
    }

    /// Synchronizes capture mode initiated from the dock on another connected display.
    func applySyncedMode(_ action: QuickCaptureSwitchAction) {
        switchMode(action, originatesHere: false)
    }

    override func draw(_ dirtyRect: NSRect) {
        CaptureCanvasRenderer(
            bounds: bounds, desktopImage: desktopImage, capturedWindowImage: capturedWindowImage,
            document: document, geometry: selectionGeometry, sourceViewRect: sourceViewRect, stage: mode.stage,
            selection: selection, externalGlobalSelection: externalGlobalSelection,
            hoveredWindowRect: hoveredWindow?.rect, previewLayer: previewLayer,
            selectedLayerID: selectedLayerID, editingTextLayerID: textEditor.layerID,
            pendingSuggestions: redactionReview.suggestions, mousePosition: mousePosition,
            measureStart: measureStart, measureEnd: measureEnd, colorFormat: colorFormat,
            message: message, stageHint: stageHint, topBadgeY: controls.topBadgeY, topSafeInset: topSafeInset,
            showGuides: showCrosshairGuides, drag: drag, selectionPointer: selectionPointer
        ).draw()
    }

    private var stageHint: String? {
        if mode.stage == .choosingWindow {
            let hint = hoveredWindow.map {
                mode.purpose == .mirrorWindow
                    ? L10n.t("镜像「\($0.name)」  ·  Esc 取消", "Mirror \"\($0.name)\"  ·  Esc to cancel")
                    : L10n.t("截取「\($0.name)」  ·  Esc 取消", "Capture \"\($0.name)\"  ·  Esc to cancel")
            } ?? (targets.isEmpty
                ? L10n.t("此显示器上没有可截取的窗口  ·  Esc 取消", "No capturable windows on this display  ·  Esc to cancel")
                : L10n.t("单击高亮窗口  ·  Esc 取消", "Click a highlighted window  ·  Esc to cancel"))
            return hint
        }
        if mode.stage == .selecting && drag == nil { return mode.purpose.areaHint }
        return nil
    }

    // MARK: - Mouse & Keyboard Events

    override func mouseMoved(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        mousePosition = pt
        updateSelectionPointer(pt)
        updateHoveredWindow(at: pt)
        if mode.stage == .selecting || mode.stage == .colorPicking || mode.stage == .measuring {
            needsDisplay = true
        }
    }

    override func mouseExited(with event: NSEvent) {
        updateSelectionPointer(nil)
        updateHoveredWindow(at: CGPoint(x: -1, y: -1))
    }

    private func isOverControls(_ point: CGPoint) -> Bool {
        controls.modeDockFrame?.contains(point) == true || controls.toolbarFrame?.contains(point) == true
    }

    private func updateSelectionPointer(_ point: CGPoint?) {
        let previous = selectionPointer
        selectionPointer = point.flatMap { location in
            bounds.contains(location) && !isOverControls(location) ? location : nil
        }

        guard AirGlassRuntime.shared.isLiquidGlassActive, mode.stage == .editing, drag == nil,
              let selection else { return }
        AirSelectionChrome.invalidateHover(on: selection.insetBy(dx: 0.5, dy: 0.5), in: self,
                                          from: previous, to: selectionPointer)
        if let layer = document.state.layers.first(where: { $0.id == selectedLayerID }) {
            let box = toView(layer.boundingBox.insetBy(dx: -4, dy: -4))
            AirSelectionChrome.invalidateHover(on: box, in: self, from: previous, to: selectionPointer)
        }
    }

    override func mouseDown(with event: NSEvent) {
        guard window?.isVisible == true else { return }
        if window?.isKeyWindow == false {
            window?.makeKey()
            window?.makeFirstResponder(self)
        }
        let point = convert(event.locationInWindow, from: nil)
        // Unhandled clicks on the floating bars must never start a new selection.
        guard !isOverControls(point) else { return }
        mousePosition = point
        message = nil

        if mode.stage == .colorPicking {
            if let sampled = document.samplePixel(at: toPixel(point)) {
                handlers.onColorPicked?(sampled, colorFormat)
            }
            return
        }

        if mode.stage == .measuring {
            measureStart = point
            measureEnd = point
            drag = .measure(start: point, end: point)
            needsDisplay = true
            return
        }

        if redactionReview.toggleSuggestion(where: { toView($0.rect).contains(point) }) {
            needsDisplay = true
            return
        }

        switch mode.stage {
        case .selecting:
            drag = .select(point)
            selection = CGRect(origin: point, size: .zero)
        case .choosingWindow:
            updateHoveredWindow(at: point)
            guard let hoveredWindow else { return }
            switch mode.purpose {
            case .recordWindow(let format):
                handlers.onRecordWindow?(hoveredWindow, format)
            case .mirrorWindow:
                handlers.onMirrorWindow?(hoveredWindow)
            default:
                mode.stage = .loadingWindow
                handlers.onWindow?(hoveredWindow)
            }
        case .loadingWindow, .colorPicking, .measuring:
            break
        case .editing:
            if finishText(commit: true) { return }
            guard let selection else { return }

            if let resize = resizeDrag(at: point, selection: selection) {
                drag = resize
            } else if event.modifierFlags.contains(.command), selection.contains(point) {
                drag = .move(point, selection)
            } else if selection.contains(point) {
                let px = toPixel(point)
                let hitTolerance = 14 * document.sourceScale

                // First: check control handles on the currently selected layer (in ANY tool!)
                if let selID = selectedLayerID,
                   let selected = document.state.layers.first(where: { $0.id == selID }),
                   let handle = selected.hitTestHandle(px, tolerance: hitTolerance) {
                    drag = .resizeLayer(handle: handle, original: selected)
                    refresh()
                    return
                }

                let hitLayer = document.topmostLayer(at: px, tolerance: hitTolerance)

                // Double-clicking any existing text / callout layer edits it in place in ANY tool!
                if event.clickCount == 2, let hitLayer, let text = AnnotationTextEditor.ExistingText(hitLayer) {
                    beginEditingExistingTextLayer(text)
                    refresh()
                    return
                }
                if event.clickCount == 2, toolbarState.tool == .move, hitLayer == nil {
                    perform(.output(.copy))
                    return
                }

                // Direct layer drag without switching tools:
                // - in .move tool: click any layer
                // - in ANY drawing tool: hold Option (⌥) + click any layer, OR drag the currently selected layer
                let wantsDirectLayerDrag = toolbarState.tool == .move
                    || event.modifierFlags.contains(.option)
                    || (hitLayer != nil && hitLayer?.id == selectedLayerID)

                if wantsDirectLayerDrag, let hitLayer {
                    selectedLayerID = hitLayer.id
                    toolbarState.hasSelectedLayer = true
                    toolbarState.selectedRedactionStyle = hitLayer.redactionStyle
                    toolbarState.color = hitLayer.color
                    if let handle = hitLayer.hitTestHandle(px, tolerance: hitTolerance) {
                        drag = .resizeLayer(handle: handle, original: hitLayer)
                    } else {
                        drag = .moveLayer(startPixel: px, original: hitLayer)
                    }
                    refresh()
                    return
                }

                toolbarState.selectedRedactionStyle = nil
                switch toolbarState.tool {
                case .move:
                    selectedLayerID = nil
                    toolbarState.hasSelectedLayer = false
                    drag = .move(point, selection)
                case .text, .callout:
                    selectedLayerID = nil
                    toolbarState.hasSelectedLayer = false
                    beginText(at: point)
                case .stepNumber:
                    selectedLayerID = nil
                    toolbarState.hasSelectedLayer = false
                    let layer = AnnotationLayer(
                        shape: .stepNumber(px),
                        color: toolbarState.color,
                        strokeWidth: currentPixelStrokeWidth
                    )
                    document.appendLayer(layer)
                case .stamp:
                    selectedLayerID = nil
                    toolbarState.hasSelectedLayer = false
                    let layer = AnnotationLayer(
                        shape: .stamp(kind: toolbarState.stampKind, center: px),
                        color: toolbarState.color,
                        strokeWidth: currentPixelStrokeWidth
                    )
                    document.appendLayer(layer)
                default:
                    selectedLayerID = nil
                    toolbarState.hasSelectedLayer = false
                    drag = .mark(startPixel: px, points: [px])
                }
            } else if mode.purpose == .capture {
                // Clicking outside the current selection starts a fresh one (system screenshot behaviour).
                restoreDesktopSourceIfNeeded()
                selectedLayerID = nil
                toolbarState.hasSelectedLayer = false
                controls.resetToolbarPosition()
                mode.stage = .selecting
                self.selection = CGRect(origin: point, size: .zero)
                drag = .select(point)
            }
        }
        refresh()
    }

    override func mouseDragged(with event: NSEvent) {
        guard window?.isVisible == true else { return }
        let pt = convert(event.locationInWindow, from: nil)
        mousePosition = pt
        // Recover seamlessly if the user pressed the mouse button a few milliseconds
        // before the capture overlay finished appearing on screen.
        if drag == nil, mode.stage == .selecting, !isOverControls(pt) {
            if window?.isKeyWindow == false {
                window?.makeKey()
                window?.makeFirstResponder(self)
            }
            drag = .select(pt)
            selection = CGRect(origin: pt, size: .zero)
            refresh()
            return
        }
        updateDrag(to: pt, modifiers: event.modifierFlags)
    }

    override func mouseUp(with event: NSEvent) {
        guard window?.isVisible == true else { return }
        guard let drag else { return }
        let pt = convert(event.locationInWindow, from: nil)
        mousePosition = pt
        updateDrag(to: pt, modifiers: event.modifierFlags)
        let pendingGlobalSelection = areaSelection.end()
        switch drag {
        case .select:
            if mode.purpose.allowsCrossDisplay, let globalRect = pendingGlobalSelection {
                displaySync.onGlobalSelectionChanged?(nil)
                if globalRect.width >= 6, globalRect.height >= 6,
                   displaySync.onGlobalSelectionFinished?(globalRect, mode.purpose == .recognizeText, mode.purpose == .silentOCR) == true {
                    self.drag = nil
                    return
                }
            }
            if let selection, selection.width >= 6, selection.height >= 6 {
                displaySync.onSingleScreenEditingBegan?()
                completeSelection(selection)
            } else {
                selection = nil
            }
        case .mark:
            if let previewLayer {
                document.appendLayer(previewLayer)
            }
        case .move, .moveLayer, .resizeLayer, .resize, .measure:
            break
        }

        self.drag = nil
        updateSelectionPointer(pt)
        spaceMoving = false
        lastSelectPoint = nil
        previewLayer = nil
        refresh()
    }


    override func flagsChanged(with event: NSEvent) {
        if let drag, case .select = drag, let mousePosition {
            updateDrag(to: mousePosition, modifiers: event.modifierFlags)
        }
        super.flagsChanged(with: event)
    }

    override func keyUp(with event: NSEvent) {
        if event.keyCode == 49, spaceMoving {
            spaceMoving = false
            if let mousePosition { updateDrag(to: mousePosition, modifiers: event.modifierFlags) }
            return
        }
        super.keyUp(with: event)
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 48, mode.stage != .colorPicking, !editingText, drag == nil,
           event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty,
           controls.requestModeMenu() { return }
        if event.keyCode == 49, let drag, case .select = drag, selection != nil {
            if !spaceMoving {
                spaceMoving = true
                if let mousePosition { updateDrag(to: mousePosition, modifiers: event.modifierFlags) }
            }
            return
        }
        if let input = CaptureKeyboardInput(event), handleKeyboardInput(input) { return }
        super.keyDown(with: event)
    }


    override func cancelOperation(_ sender: Any?) {
        if !redactionReview.suggestions.isEmpty {
            redactionReview.cancel()
            needsDisplay = true
            return
        }
        if !finishText(commit: false) { handlers.onCancel?() }
    }


    func showWindow(_ image: CGImage, at target: WindowTarget, capturedAt: Date = .now) {
        guard mode.stage == .loadingWindow else { return }
        let nominal = target.window.frame.size
        guard nominal.width > 0, nominal.height > 0 else {
            windowFailed(L10n.t("该窗口已不可用，请选择其他窗口。", "This window is no longer available. Choose another window."))
            return
        }
        let maxWidth = max(1, bounds.width - 24)
        let maxHeight = max(1, bounds.height - 82)
        let fit = min(1, maxWidth / nominal.width, maxHeight / nominal.height)
        let size = CGSize(width: nominal.width * fit, height: nominal.height * fit)
        let rect = CGRect(
            x: min(max(target.rect.minX, 12), bounds.maxX - size.width - 12),
            y: min(max(target.rect.minY, 25), bounds.maxY - size.height - 47),
            width: size.width, height: size.height
        )
        capturedWindowImage = NSImage(cgImage: image, size: size)
        sourceViewRect = rect
        let scale = max(1, CGFloat(image.width) / max(1, nominal.width))
        document = ImageDocument(
            sourceImage: image,
            sourceScale: scale,
            sourceAppName: target.appName,
            capturedAt: capturedAt,
            provenance: .uneditedCapture
        )
        selection = rect
        hoveredWindow = nil
        mode.stage = .editing
        if windowShadow {
            document.mutate {
                $0.beautify = BeautifyStyle(
                    enabled: true, padding: 56, cornerRadius: 0, shadowRadius: 28, background: .transparent
                )
            }
        }
        refresh()
        if windowClickOutputs { perform(.output(.copy)) }
    }

    func windowFailed(_ message: String) {
        mode.stage = .choosingWindow
        show(message)
    }

    func show(_ message: String) {
        self.message = message
        needsDisplay = true
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        if selector == #selector(insertNewline(_:)) { return finishText(commit: true) }
        if selector == #selector(cancelOperation(_:)) { return finishText(commit: false) }
        return false
    }

}
