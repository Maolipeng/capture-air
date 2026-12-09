import AppKit
import CaptureAirCore
import SwiftUI

@MainActor
final class CaptureCanvas: NSView, NSTextFieldDelegate {
    private enum Drag {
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
    var onCancel: (() -> Void)?
    var onOutput: ((CaptureOutput, ImageDocument, ExportScale, CGRect?) -> Void)?
    var onWindow: ((WindowTarget) -> Void)?
    var onScrollRegion: ((CGRect) -> Void)?
    var onRecordRegion: ((CGRect, RecordingFormat) -> Void)?
    var onRecordWindow: ((WindowTarget, RecordingFormat) -> Void)?
    var onMirrorRegion: ((CGRect) -> Void)?
    var onMirrorWindow: ((WindowTarget) -> Void)?
    var onColorPicked: ((SampledColor, ColorCopyFormat) -> Void)?
    var onMeasureCopied: ((String) -> Void)?
    var onStartWhiteboard: (() -> Void)?
    var onStartDelayRegion3s: (() -> Void)?
    var onSilentOCRRegion: ((ImageDocument) -> Void)?
    var onOpenLibrary: (() -> Void)?
    var onOpenSettings: (() -> Void)?
    var onModeDockOriginRatioChanged: ((CGPoint) -> Void)?
    var resolveToolColor: ((AnnotationTool) -> AnnotationColor)?
    var onToolColorChanged: ((AnnotationTool, AnnotationColor) -> Void)?
    var onGlobalSelectionChanged: ((CGRect?) -> Void)?
    var onGlobalSelectionFinished: ((CGRect, Bool, Bool) -> Bool)?
    var onSingleScreenEditingBegan: (() -> Void)?
    var onModeSynced: ((QuickCaptureSwitchAction) -> Void)?

    private var areaSelection: CaptureAreaSelection
    private var externalGlobalSelection: CGRect?

    private var mode: CaptureCanvasMode
    private let desktopImage: NSImage
    private let targets: [WindowTarget]
    private let desktopDocument: ImageDocument
    private var document: ImageDocument
    private var sourceViewRect: CGRect
    private var capturedWindowImage: NSImage?
    private var selection: CGRect?
    private var hoveredWindow: WindowTarget?
    private var previewLayer: AnnotationLayer?
    private var selectedLayerID: UUID?
    private lazy var redactionReview = CaptureRedactionReview(toolbar: toolbarState)
    private var drag: Drag?
    private var tracking: NSTrackingArea?
    private let textEditor = AnnotationTextEditor()
    private var message: String?
    private var mousePosition: CGPoint?
    private var colorFormat: ColorCopyFormat
    private let topSafeInset: CGFloat
    private let showModeDock: Bool
    private let modeDockPosition: CaptureModeDockPosition
    private var measureStart: CGPoint?
    private var measureEnd: CGPoint?
    private let initialModeDockOrigin: CGPoint?
    private lazy var controls = CaptureCanvasControls(
        view: self, toolbarState: toolbarState, modeDockState: modeDockState,
        topSafeInset: topSafeInset, showModeDock: showModeDock, modeDockPosition: modeDockPosition,
        modeDockOrigin: initialModeDockOrigin,
        onToolbarAction: { [weak self] in self?.perform($0) },
        onModeAction: { [weak self] in self?.switchMode($0) },
        onModeDockOriginRatioChanged: { [weak self] in self?.onModeDockOriginRatioChanged?($0) }
    )

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    var editingText: Bool { textEditor.isEditing }

    private var selectionGeometry: CaptureSelectionGeometry {
        CaptureSelectionGeometry(sourceViewRect: sourceViewRect, imageBounds: document.fullBounds)
    }

    private var scaleX: CGFloat { selectionGeometry.scaleX }
    private var scaleY: CGFloat { selectionGeometry.scaleY }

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
            sourceAppVersion: sourceAppVersion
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

    private func toPixel(_ point: CGPoint) -> CGPoint { selectionGeometry.toPixel(point) }
    private func toPixel(_ rect: CGRect) -> CGRect { selectionGeometry.toPixel(rect) }
    private func toView(_ rect: CGRect) -> CGRect { selectionGeometry.toView(rect) }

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
            for (_, center) in selectionGeometry.handlePoints(of: selection) {
                let handle = CGRect(x: center.x - 5, y: center.y - 5, width: 10, height: 10)
                addCursorRect(handle.intersection(bounds), cursor: .crosshair)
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
            message: message, stageHint: stageHint, topBadgeY: controls.topBadgeY, topSafeInset: topSafeInset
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
        updateHoveredWindow(at: pt)
        if mode.stage == .selecting || mode.stage == .colorPicking || mode.stage == .measuring {
            needsDisplay = true
        }
    }

    override func mouseExited(with event: NSEvent) {
        updateHoveredWindow(at: CGPoint(x: -1, y: -1))
    }

    override func mouseDown(with event: NSEvent) {
        if window?.isKeyWindow == false {
            window?.makeKey()
            window?.makeFirstResponder(self)
        }
        let point = convert(event.locationInWindow, from: nil)
        mousePosition = point
        message = nil

        if mode.stage == .colorPicking {
            if let sampled = document.samplePixel(at: toPixel(point)) {
                onColorPicked?(sampled, colorFormat)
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
            areaSelection.begin(at: point, allowsCrossScreen: mode.purpose.allowsCrossDisplay)
            selection = CGRect(origin: point, size: .zero)
        case .choosingWindow:
            updateHoveredWindow(at: point)
            guard let hoveredWindow else { return }
            switch mode.purpose {
            case .recordWindow(let format):
                onRecordWindow?(hoveredWindow, format)
            case .mirrorWindow:
                onMirrorWindow?(hoveredWindow)
            default:
                mode.stage = .loadingWindow
                onWindow?(hoveredWindow)
            }
        case .loadingWindow, .colorPicking, .measuring:
            break
        case .editing:
            if finishText(commit: true) { return }
            guard let selection else { return }

            if let resize = resizeDrag(at: point, selection: selection) {
                drag = resize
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
            }
        }
        refresh()
    }

    override func mouseDragged(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        mousePosition = pt
        // Recover seamlessly if the user pressed the mouse button a few milliseconds
        // before the capture overlay finished appearing on screen.
        if drag == nil, mode.stage == .selecting, controls.modeDockFrame?.contains(pt) != true {
            if window?.isKeyWindow == false {
                window?.makeKey()
                window?.makeFirstResponder(self)
            }
            drag = .select(pt)
            areaSelection.begin(at: pt, allowsCrossScreen: mode.purpose.allowsCrossDisplay)
            selection = CGRect(origin: pt, size: .zero)
            refresh()
            return
        }
        updateDrag(to: pt, modifiers: event.modifierFlags)
    }

    override func mouseUp(with event: NSEvent) {
        guard let drag else { return }
        let pt = convert(event.locationInWindow, from: nil)
        mousePosition = pt
        updateDrag(to: pt, modifiers: event.modifierFlags)
        let pendingGlobalSelection = areaSelection.end()
        switch drag {
        case .select:
            if mode.purpose.allowsCrossDisplay, let globalRect = pendingGlobalSelection {
                onGlobalSelectionChanged?(nil)
                if globalRect.width >= 6, globalRect.height >= 6,
                   onGlobalSelectionFinished?(globalRect, mode.purpose == .recognizeText, mode.purpose == .silentOCR) == true {
                    self.drag = nil
                    return
                }
            }
            if let selection, selection.width >= 6, selection.height >= 6 {
                onSingleScreenEditingBegan?()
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
        previewLayer = nil
        refresh()
    }

    private func completeSelection(_ rect: CGRect) {
        guard let operation = mode.purpose.areaOperation else {
            mode.stage = .editing
            return
        }
        if operation.requiresFreshSelectionAfterSubmit { selection = nil }
        guard operation.accepts(rect) else {
            if let hint = operation.minimumSizeHint { show(hint) }
            return
        }
        deliverArea(rect, for: operation)
    }

    private func deliverArea(_ rect: CGRect, for operation: CaptureAreaOperation) {
        switch operation {
        case .scroll: onScrollRegion?(rect)
        case .mirror: onMirrorRegion?(rect)
        case .record(let format): onRecordRegion?(rect, format)
        case .recognizeText, .silentOCR:
            var exportDoc = document
            exportDoc.setCropRect(toPixel(rect))
            if case .silentOCR = operation {
                onSilentOCRRegion?(exportDoc)
            } else {
                onOutput?(.recognizeText, exportDoc, .original2x, nil)
            }
        }
    }

    override func flagsChanged(with event: NSEvent) {
        if let drag, case .select = drag, let mousePosition {
            updateDrag(to: mousePosition, modifiers: event.modifierFlags)
        }
        super.flagsChanged(with: event)
    }

    override func keyDown(with event: NSEvent) {
        if let input = CaptureKeyboardInput(event), handleKeyboardInput(input) { return }
        super.keyDown(with: event)
    }

    private func handleKeyboardInput(_ input: CaptureKeyboardInput) -> Bool {
        switch input {
        case .escape:
            if !redactionReview.suggestions.isEmpty {
                redactionReview.cancel()
                needsDisplay = true
            } else if mode.stage == .editing, !editingText, selectedLayerID != nil {
                selectedLayerID = nil
                toolbarState.hasSelectedLayer = false
                refresh()
            } else {
                cancelOperation(nil)
            }
        case .toggleWindowMode:
            guard !editingText, drag == nil, let action = mode.windowToggle else { return false }
            switchMode(action)
        case .delete:
            guard mode.stage == .editing, !editingText else { return false }
            if let id = selectedLayerID {
                document.removeLayer(id: id)
                selectedLayerID = nil
                toolbarState.hasSelectedLayer = false
            } else {
                restoreDesktopSourceIfNeeded()
                selection = nil
                mode.stage = .selecting
                controls.resetToolbarPosition()
            }
            refresh()
        case .confirm:
            if !redactionReview.suggestions.isEmpty {
                commitPendingSuggestions()
            } else if mode.stage == .colorPicking, let point = mousePosition,
                      let sampled = document.samplePixel(at: toPixel(point)) {
                onColorPicked?(sampled, colorFormat)
            } else if mode.stage == .editing, !editingText {
                perform(.output(.copy))
            } else {
                return false
            }
        case .toggleColorFormat:
            guard mode.stage == .colorPicking else { return false }
            colorFormat = colorFormat == .hex ? .rgb : .hex
            needsDisplay = true
        case .switchTab(let tab):
            guard !editingText, drag == nil else { return false }
            switchMode(.tab(tab))
        case .nudge(let dx, let dy, let resize):
            return nudge(dx: dx, dy: dy, resize: resize)
        }
        return true
    }

    private func nudge(dx: CGFloat, dy: CGFloat, resize: Bool) -> Bool {
        if mode.stage == .colorPicking || (mode.stage == .measuring && measureStart == nil) {
            let current = mousePosition ?? CGPoint(x: bounds.midX, y: bounds.midY)
            mousePosition = bounds.clampedPoint(CGPoint(x: current.x + dx / scaleX, y: current.y + dy / scaleY))
            needsDisplay = true
            return true
        }
        guard mode.stage == .editing, !editingText else { return false }
        if let id = selectedLayerID, let layer = document.state.layers.first(where: { $0.id == id }) {
            document.updateLayer(layer.translated(dx: dx * scaleX, dy: dy * scaleY))
        } else if let selection {
            if resize {
                let width = max(12, min(sourceViewRect.maxX - selection.minX, selection.width + dx))
                let height = max(12, min(sourceViewRect.maxY - selection.minY, selection.height + dy))
                self.selection = CGRect(origin: selection.origin, size: CGSize(width: width, height: height))
            } else {
                self.selection = selectionGeometry.moved(selection, dx: dx, dy: dy)
            }
        } else {
            return false
        }
        refresh()
        return true
    }

    override func cancelOperation(_ sender: Any?) {
        if !redactionReview.suggestions.isEmpty {
            redactionReview.cancel()
            needsDisplay = true
            return
        }
        if !finishText(commit: false) { onCancel?() }
    }

    func handleCommand(_ event: NSEvent) -> Bool {
        let mods = event.modifierFlags.intersection([.command, .control, .option, .shift])
        let key = event.charactersIgnoringModifiers?.lowercased()

        if mode.stage == .measuring, mods == .command, key == "c" {
            if let start = measureStart, let end = measureEnd {
                let p1 = toPixel(start)
                let p2 = toPixel(end)
                let dx = abs(Int((p2.x - p1.x).rounded()))
                let dy = abs(Int((p2.y - p1.y).rounded()))
                let dist = hypot(p2.x - p1.x, p2.y - p1.y)
                onMeasureCopied?(String(format: L10n.t("ΔX: %d px, ΔY: %d px, 距离: %.1f px", "ΔX: %d px, ΔY: %d px, Dist: %.1f px"), dx, dy, dist))
                return true
            }
            if let pt = mousePosition,
               let spacing = PixelSpacingScanner.measureCrosshair(in: document.sourceImage, at: toPixel(pt)) {
                onMeasureCopied?(spacing.formattedCopyString)
                return true
            }
        }

        guard mode.stage == .editing, !editingText,
              let action = CaptureKeyboardInput.toolbarAction(for: event) else { return false }
        perform(action)
        return true
    }

    func showWindow(_ image: CGImage, at target: WindowTarget) {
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
            sourceAppName: target.appName
        )
        selection = rect
        hoveredWindow = nil
        mode.stage = .editing
        refresh()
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

    // MARK: - Drag & Tool Logic

    private var currentPixelStrokeWidth: CGFloat {
        toolbarState.stroke.points * document.sourceScale
    }

    private var currentPixelFontSize: CGFloat {
        toolbarState.fontSize.points * document.sourceScale
    }

    private func updateHoveredWindow(at point: CGPoint) {
        guard mode.stage == .choosingWindow else { return }
        let next = targets.first { $0.rect.contains(point) }
        if next?.window.windowID != hoveredWindow?.window.windowID {
            hoveredWindow = next
            message = nil
            needsDisplay = true
        }
    }

    private func updateDrag(to point: CGPoint, modifiers: NSEvent.ModifierFlags) {
        guard let drag else { return }
        let bounded = sourceViewRect.clampedPoint(point)
        switch drag {
        case .select(let start):
            let aspect = modeDockState.selectionAspect.ratio ?? (modifiers.contains(.shift) ? 1 : nil)
            let result = areaSelection.update(
                from: start, to: point, within: sourceViewRect, aspect: aspect,
                snap: modeDockState.selectionSnapping && !modifiers.contains(.option),
                allowsCrossScreen: mode.purpose.allowsCrossDisplay
            )
            selection = result.local
            if let global = result.global { onGlobalSelectionChanged?(global) }
        case .move(let start, let rect):
            selection = selectionGeometry.moved(rect, dx: point.x - start.x, dy: point.y - start.y)
        case .moveLayer(let startPixel, let original):
            let endPixel = toPixel(bounded)
            let movedLayer = original.translated(dx: endPixel.x - startPixel.x, dy: endPixel.y - startPixel.y)
            document.updateLayer(movedLayer)
        case .resizeLayer(let handle, let original):
            let targetPixel = toPixel(bounded)
            let shiftHeld = NSApp.currentEvent?.modifierFlags.contains(.shift) == true
            let updated = original.resized(handle: handle, to: targetPixel, shiftSnap: shiftHeld)
            document.updateLayer(updated)
        case .resize(let handle, let orig):
            selection = selectionGeometry.resized(orig, handle: handle, to: bounded, aspect: modeDockState.selectionAspect.ratio)
        case .measure(let start, _):
            measureStart = start
            measureEnd = bounded
            self.drag = .measure(start: start, end: bounded)
        case .mark(let startPixel, var points):
            guard let selection else { return }
            let clampedView = selection.clampedPoint(point)
            let endPixel = toPixel(clampedView)
            if toolbarState.tool == .brush || toolbarState.tool == .highlighter,
               let last = points.last, hypot(endPixel.x - last.x, endPixel.y - last.y) >= 2 {
                points.append(endPixel)
                self.drag = .mark(startPixel: startPixel, points: points)
            }
            let shape = AnnotationDrag.shape(
                for: toolbarState.tool, startPixel: startPixel, endPixel: endPixel,
                points: points, shiftHeld: NSEvent.modifierFlags.contains(.shift), sourceScale: document.sourceScale
            )
            previewLayer = shape.map {
                AnnotationLayer(shape: $0, color: toolbarState.color, strokeWidth: currentPixelStrokeWidth)
            }
        }
        refresh()
    }

    private func resizeDrag(at point: CGPoint, selection: CGRect) -> Drag? {
        guard let hit = selectionGeometry.handlePoints(of: selection).first(where: { hypot(point.x - $0.1.x, point.y - $0.1.y) <= 8 }) else {
            return nil
        }
        return .resize(handle: hit.0, original: selection)
    }

    private func beginEditingExistingTextLayer(_ text: AnnotationTextEditor.ExistingText) {
        selectedLayerID = text.id
        toolbarState.hasSelectedLayer = true
        toolbarState.color = text.color
        let viewPoint = CGPoint(
            x: sourceViewRect.minX + text.origin.x / scaleX, y: sourceViewRect.minY + text.origin.y / scaleY
        )
        beginText(at: viewPoint, existing: text)
    }

    private func beginText(at point: CGPoint, existing: AnnotationTextEditor.ExistingText? = nil) {
        let viewPoint = existing == nil ? CGPoint(
            x: min(max(8, point.x), bounds.maxX - 128),
            y: min(max(8, point.y), bounds.maxY - 36)
        ) : point
        let isCallout = existing?.isCallout ?? (toolbarState.tool == .callout)
        let displayFontSize = max(12, (existing?.fontSize ?? currentPixelFontSize) / scaleY)
        let fieldHeight = max(28, ceil(displayFontSize * 1.45))
        let fieldWidth = min(300, max(140, bounds.width - viewPoint.x - 12))
        let clampedOrigin = CGPoint(
            x: min(max(8, viewPoint.x), bounds.maxX - fieldWidth - 8),
            y: min(max(8, viewPoint.y), bounds.maxY - fieldHeight - 8)
        )
        let placeholder = isCallout
            ? L10n.t("输入批注标签，回车确认", "Enter callout, press Return")
            : L10n.t("输入文字，回车确认", "Enter text, press Return")
        textEditor.begin(
            in: self, frame: CGRect(origin: clampedOrigin, size: CGSize(width: fieldWidth, height: fieldHeight)),
            fontSize: displayFontSize, pixelOrigin: existing?.origin ?? toPixel(clampedOrigin),
            isCallout: isCallout, color: toolbarState.color, existing: existing,
            placeholder: placeholder, compact: true
        ) { controls.placeTextField($0) }
    }

    @discardableResult
    private func finishText(commit: Bool) -> Bool {
        guard let draft = textEditor.end(in: self) else { return false }
        if commit {
            let fontSize = currentPixelFontSize
            let strokeWidth = currentPixelStrokeWidth
            if draft.apply(to: &document, fontSize: fontSize, color: toolbarState.color, strokeWidth: strokeWidth) == .removedSelection {
                selectedLayerID = nil
                toolbarState.hasSelectedLayer = false
            }
        }
        refresh()
        return true
    }

    private func runSmartRedaction() {
        guard let selection else { return }
        redactionReview.start(
            document: document, cropPixels: toPixel(selection),
            show: { [weak self] in self?.show($0) },
            revealSuggestions: { [weak self] in
                self?.message = nil
                self?.needsDisplay = true
            }
        )
    }

    private func commitPendingSuggestions() {
        let count = redactionReview.apply(to: &document)
        if count > 0 {
            show(L10n.t("已遮盖 \(count) 处敏感信息。", "Redacted \(count) sensitive item(s)."))
        }
        refresh()
    }

    private func perform(_ action: ToolbarAction) {
        guard mode.stage == .editing else { return }
        if case .cancel = action {
            cancelOperation(nil)
            return
        }
        if !redactionReview.suggestions.isEmpty {
            commitPendingSuggestions()
        }
        finishText(commit: true)
        message = nil
        switch action {
        case .tool(let tool):
            toolbarState.tool = tool
            if tool != .move {
                selectedLayerID = nil
                toolbarState.hasSelectedLayer = false
            }
            if tool.supportsColor {
                toolbarState.color = resolveToolColor?(tool) ?? tool.defaultColor
            }
        case .color(let color):
            toolbarState.color = color
            if toolbarState.tool.supportsColor {
                onToolColorChanged?(toolbarState.tool, color)
            }
            if let selID = selectedLayerID,
               var layer = document.state.layers.first(where: { $0.id == selID }) {
                layer.color = color
                document.updateLayer(layer)
            }
        case .stroke(let preset):
            toolbarState.stroke = preset
            if let selID = selectedLayerID,
               var layer = document.state.layers.first(where: { $0.id == selID }) {
                layer.strokeWidth = currentPixelStrokeWidth
                document.updateLayer(layer)
            }
        case .fontSize(let preset):
            toolbarState.fontSize = preset
        case .stampKind(let kind):
            toolbarState.stampKind = kind
        case .redactionStyle(let style):
            if let selID = selectedLayerID,
               let layer = document.state.layers.first(where: { $0.id == selID }) {
                let updated = layer.withRedactionStyle(style, sourceScale: document.sourceScale)
                document.updateLayer(updated)
                toolbarState.selectedRedactionStyle = updated.redactionStyle
            }
        case .deleteSelectedLayer:
            if let selID = selectedLayerID {
                document.removeLayer(id: selID)
                selectedLayerID = nil
                toolbarState.hasSelectedLayer = false
                toolbarState.selectedRedactionStyle = nil
            }
        case .exportScale(let scale):
            toolbarState.exportScale = scale
        case .undo:
            document.undo()
        case .redo:
            document.redo()
        case .smartRedact:
            runSmartRedaction()
        case .output(let output):
            guard let selection else {
                show(CaptureError.unableToRender.localizedDescription)
                return
            }
            var exportDoc = document
            exportDoc.setCropRect(toPixel(selection))
            let regionForMemory = capturedWindowImage == nil ? selection : nil
            onOutput?(output, exportDoc, toolbarState.exportScale, regionForMemory)
        case .cancel:
            break
        }
        refresh()
    }

    private func switchMode(_ action: QuickCaptureSwitchAction, originatesHere: Bool = true) {
        let change = CaptureCanvasModeChange(action)
        if !originatesHere && !change.appliesToOtherDisplays { return }
        if originatesHere && change.appliesToOtherDisplays { onModeSynced?(action) }

        switch change {
        case .aspect(let aspect):
            modeDockState.selectionAspect = aspect
            return
        case .snapping(let enabled):
            modeDockState.selectionSnapping = enabled
            return
        case .cancel:
            cancelOperation(nil)
            return
        default:
            break
        }

        finishText(commit: false)
        redactionReview.cancel()
        message = nil
        measureStart = nil
        measureEnd = nil
        hoveredWindow = nil

        let existingSelection = mode.stage == .editing && capturedWindowImage == nil ? selection : nil
        switch change {
        case .area(let purpose, let highlight):
            showDockHighlight(highlight)
            restoreDesktopSourceIfNeeded()
            if originatesHere, let operation = purpose.areaOperation, let rect = existingSelection,
               operation.accepts(rect) {
                deliverArea(rect, for: operation)
                return
            }
            mode.purpose = purpose
            if purpose != .capture || existingSelection == nil {
                selection = nil
                mode.stage = .selecting
            }
        case .workspace(let next):
            restoreDesktopSourceIfNeeded()
            mode = CaptureCanvasMode(next)
            selection = mode.initialSelection(for: nil, in: bounds)
            modeDockState.showMode(for: next)
            if let mousePosition { updateHoveredWindow(at: mousePosition) }
        case .command(let command):
            deliverModeCommand(command)
            return
        case .aspect, .snapping, .cancel:
            break
        }
        refresh()
    }

    private func showDockHighlight(_ highlight: CaptureCanvasModeChange.DockHighlight) {
        switch highlight {
        case .tab(let tab): modeDockState.activatePrimaryTab(tab)
        case .mode(let mode): modeDockState.showMode(for: mode)
        }
    }

    private func deliverModeCommand(_ command: CaptureCanvasModeChange.Command) {
        switch command {
        case .recordFullScreen: onRecordRegion?(bounds, .mp4)
        case .delayRegion3s: onStartDelayRegion3s?()
        case .whiteboard: onStartWhiteboard?()
        case .openLibrary: onOpenLibrary?()
        case .openSettings: onOpenSettings?()
        }
    }

    private func restoreDesktopSourceIfNeeded() {
        guard capturedWindowImage != nil else { return }
        capturedWindowImage = nil
        sourceViewRect = bounds
        document = desktopDocument
        selectedLayerID = nil
        toolbarState.hasSelectedLayer = false
        toolbarState.selectedRedactionStyle = nil
        previewLayer = nil
    }

    private func refresh() {
        controls.update(
            isEditing: mode.stage == .editing, selection: selection,
            canUndo: document.canUndo, canRedo: document.canRedo, dragging: drag != nil
        )
        window?.invalidateCursorRects(for: self)
        needsDisplay = true
    }
}
