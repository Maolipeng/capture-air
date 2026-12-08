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

    private var selectionPurpose: CaptureSelectionPurpose
    private let desktopImage: NSImage
    private let targets: [WindowTarget]
    private var stage: CaptureCanvasStage
    private var document: ImageDocument
    private var sourceViewRect: CGRect
    private var capturedWindowImage: NSImage?
    private var selection: CGRect?
    private var hoveredWindow: WindowTarget?
    private var previewLayer: AnnotationLayer?
    private var selectedLayerID: UUID?
    private var pendingSuggestions: [RedactionSuggestion] = []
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
        self.document = ImageDocument(
            sourceImage: snapshot.image,
            sourceScale: snapshot.scaleFactor,
            sourceAppName: sourceAppName,
            sourceAppVersion: sourceAppVersion
        )
        self.targets = snapshot.windows
        selectionPurpose = CaptureSelectionPurpose(mode: mode)
        self.colorFormat = colorFormat
        self.topSafeInset = snapshot.topSafeInset
        self.showModeDock = showModeDock
        self.modeDockPosition = modeDockPosition
        initialModeDockOrigin = initialModeDockOriginRatio.map { ratio in
            CGPoint(x: ratio.x * frame.width, y: ratio.y * frame.height)
        }

        switch mode {
        case .region:
            if let initial = initialSelection?.intersection(frame), initial.width >= 6, initial.height >= 6 {
                stage = .editing
                selection = initial
            } else {
                stage = .selecting
            }
        case .scrolling, .silentOCR, .recordRegion, .recordGIF, .mirrorRegion:
            stage = .selecting
        case .window, .mirrorWindow, .recordWindow, .recordWindowGIF:
            stage = .choosingWindow
        case .fullScreen, .recordFullScreen:
            stage = .editing
            selection = frame
        case .colorPicker:
            stage = .colorPicking
        case .measure:
            stage = .measuring
        }

        super.init(frame: frame)
        toolbarState.exportScale = defaultScale
        modeDockState.visibleTabs = visibleModeDockTabs
        modeDockState.activeProjectKitBadge = activeProjectKitBadge
        syncModeDockState(for: mode)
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
        switch stage {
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
        if stage == .editing, let selection {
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
        controls.layout(editingSelection: stage == .editing ? selection : nil)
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
        switchMode(action, broadcast: false)
    }

    override func draw(_ dirtyRect: NSRect) {
        CaptureCanvasRenderer(
            bounds: bounds, desktopImage: desktopImage, capturedWindowImage: capturedWindowImage,
            document: document, geometry: selectionGeometry, sourceViewRect: sourceViewRect, stage: stage,
            selection: selection, externalGlobalSelection: externalGlobalSelection,
            hoveredWindowRect: hoveredWindow?.rect, previewLayer: previewLayer,
            selectedLayerID: selectedLayerID, editingTextLayerID: textEditor.layerID,
            pendingSuggestions: pendingSuggestions, mousePosition: mousePosition,
            measureStart: measureStart, measureEnd: measureEnd, colorFormat: colorFormat,
            message: message, stageHint: stageHint, topBadgeY: controls.topBadgeY, topSafeInset: topSafeInset
        ).draw()
    }

    private var stageHint: String? {
        if stage == .choosingWindow {
            let hint = hoveredWindow.map {
                selectionPurpose == .mirrorWindow
                    ? L10n.t("镜像「\($0.name)」  ·  Esc 取消", "Mirror \"\($0.name)\"  ·  Esc to cancel")
                    : L10n.t("截取「\($0.name)」  ·  Esc 取消", "Capture \"\($0.name)\"  ·  Esc to cancel")
            } ?? (targets.isEmpty
                ? L10n.t("此显示器上没有可截取的窗口  ·  Esc 取消", "No capturable windows on this display  ·  Esc to cancel")
                : L10n.t("单击高亮窗口  ·  Esc 取消", "Click a highlighted window  ·  Esc to cancel"))
            return hint
        }
        if stage == .selecting && drag == nil { return selectionPurpose.areaHint }
        return nil
    }

    // MARK: - Mouse & Keyboard Events

    override func mouseMoved(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        mousePosition = pt
        updateHoveredWindow(at: pt)
        if stage == .selecting || stage == .colorPicking || stage == .measuring {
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

        if stage == .colorPicking {
            if let sampled = document.samplePixel(at: toPixel(point)) {
                onColorPicked?(sampled, colorFormat)
            }
            return
        }

        if stage == .measuring {
            measureStart = point
            measureEnd = point
            drag = .measure(start: point, end: point)
            needsDisplay = true
            return
        }

        // Toggle smart redaction suggestion boxes if reviewing them.
        if !pendingSuggestions.isEmpty {
            if let idx = pendingSuggestions.firstIndex(where: { toView($0.rect).contains(point) }) {
                pendingSuggestions[idx].selected.toggle()
                needsDisplay = true
                return
            }
        }

        switch stage {
        case .selecting:
            drag = .select(point)
            areaSelection.begin(at: point, allowsCrossScreen: selectionPurpose.allowsCrossDisplay)
            selection = CGRect(origin: point, size: .zero)
        case .choosingWindow:
            updateHoveredWindow(at: point)
            guard let hoveredWindow else { return }
            switch selectionPurpose {
            case .recordWindow(let format):
                onRecordWindow?(hoveredWindow, format)
            case .mirrorWindow:
                onMirrorWindow?(hoveredWindow)
            default:
                stage = .loadingWindow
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
        if drag == nil, stage == .selecting, controls.modeDockFrame?.contains(pt) != true {
            if window?.isKeyWindow == false {
                window?.makeKey()
                window?.makeFirstResponder(self)
            }
            drag = .select(pt)
            areaSelection.begin(at: pt, allowsCrossScreen: selectionPurpose.allowsCrossDisplay)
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
            if selectionPurpose.allowsCrossDisplay, let globalRect = pendingGlobalSelection {
                onGlobalSelectionChanged?(nil)
                if globalRect.width >= 6, globalRect.height >= 6,
                   onGlobalSelectionFinished?(globalRect, selectionPurpose == .recognizeText, selectionPurpose == .silentOCR) == true {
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
        switch selectionPurpose {
        case .scrolling:
            selection = nil
            if rect.width >= 48, rect.height >= 64 {
                onScrollRegion?(rect)
            } else {
                show(L10n.t("请选择至少 48 × 64 点的滚动区域。", "Select a scrollable area of at least 48 × 64 pt."))
            }
        case .silentOCR, .recognizeText:
            var exportDoc = document
            exportDoc.setCropRect(toPixel(rect))
            if selectionPurpose == .silentOCR {
                onSilentOCRRegion?(exportDoc)
            } else {
                onOutput?(.recognizeText, exportDoc, .original2x, nil)
            }
        case .mirrorArea:
            selection = nil
            if rect.width >= 48, rect.height >= 48 {
                onMirrorRegion?(rect)
            } else {
                show(L10n.t("请选择至少 48 × 48 点的镜像区域。", "Select a mirror area of at least 48 × 48 pt."))
            }
        case .recordArea(let format):
            selection = nil
            if rect.width >= 64, rect.height >= 64 {
                onRecordRegion?(rect, format)
            } else {
                show(L10n.t("请选择至少 64 × 64 点的录制区域。", "Select a recording area of at least 64 × 64 pt."))
            }
        default:
            stage = .editing
        }
    }

    override func flagsChanged(with event: NSEvent) {
        if let drag, case .select = drag, let mousePosition {
            updateDrag(to: mousePosition, modifiers: event.modifierFlags)
        }
        super.flagsChanged(with: event)
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { // Esc
            if !pendingSuggestions.isEmpty {
                pendingSuggestions.removeAll()
                needsDisplay = true
                return
            }
            if stage == .editing, !editingText, selectedLayerID != nil {
                selectedLayerID = nil
                toolbarState.hasSelectedLayer = false
                refresh()
                return
            }
            cancelOperation(nil)
            return
        }

        // Space toggles Region <-> Window seamlessly while choosing capture area.
        if event.keyCode == 49, !editingText, drag == nil {
            if stage == .selecting && selectionPurpose == .capture {
                switchMode(.window)
                return
            } else if stage == .choosingWindow && selectionPurpose == .capture {
                switchMode(.tab(.region))
                return
            }
        }

        if (event.keyCode == 51 || event.keyCode == 117), stage == .editing, !editingText {
            if let selID = selectedLayerID {
                document.removeLayer(id: selID)
                selectedLayerID = nil
                toolbarState.hasSelectedLayer = false
                refresh()
                return
            }
            // No layer selected: Backspace quickly clears selection to re-draw without exiting capture.
            selection = nil
            stage = .selecting
            controls.resetToolbarPosition()
            refresh()
            return
        }

        if event.keyCode == 36 || event.keyCode == 76 { // Return / Enter
            if !pendingSuggestions.isEmpty {
                commitPendingSuggestions()
                return
            }
            if stage == .colorPicking, let pt = mousePosition,
               let sampled = document.samplePixel(at: toPixel(pt)) {
                onColorPicked?(sampled, colorFormat)
                return
            }
            if stage == .editing, !editingText {
                perform(.output(.copy))
                return
            }
        }

        if event.keyCode == 48 && stage == .colorPicking { // Tab toggles HEX/RGB
            colorFormat = colorFormat == .hex ? .rgb : .hex
            needsDisplay = true
            return
        }

        // Digits 1–5 quickly switch capture mode when not typing text.
        if !editingText, drag == nil,
           event.modifierFlags.intersection([.command, .control, .option]).isEmpty,
           let chars = event.charactersIgnoringModifiers {
            switch chars {
            case "1": switchMode(.tab(.region)); return
            case "2": switchMode(.tab(.scrolling)); return
            case "3": switchMode(.tab(.recordMP4)); return
            case "4": switchMode(.tab(.recordGIF)); return
            case "5": switchMode(.tab(.ocr)); return
            default: break
            }
        }

        // Physical arrow keys nudge 1px in color picker or move selection in editing mode.
        let step: CGFloat = event.modifierFlags.contains(.shift) ? 10 : 1
        if [123, 124, 125, 126].contains(event.keyCode) {
            let dx: CGFloat = event.keyCode == 123 ? -step : event.keyCode == 124 ? step : 0
            let dy: CGFloat = event.keyCode == 126 ? -step : event.keyCode == 125 ? step : 0
            if stage == .colorPicking || (stage == .measuring && measureStart == nil) {
                let current = mousePosition ?? CGPoint(x: bounds.midX, y: bounds.midY)
                mousePosition = bounds.clampedPoint(CGPoint(x: current.x + dx / scaleX, y: current.y + dy / scaleY))
                needsDisplay = true
                return
            }
            if stage == .editing, !editingText {
                if let selID = selectedLayerID,
                   let layer = document.state.layers.first(where: { $0.id == selID }) {
                    document.updateLayer(layer.translated(dx: dx * scaleX, dy: dy * scaleY))
                    refresh()
                    return
                }
                if let selection {
                    if event.modifierFlags.contains(.option) {
                        let nextW = max(12, min(sourceViewRect.maxX - selection.minX, selection.width + dx))
                        let nextH = max(12, min(sourceViewRect.maxY - selection.minY, selection.height + dy))
                        self.selection = CGRect(x: selection.minX, y: selection.minY, width: nextW, height: nextH)
                    } else {
                        self.selection = selectionGeometry.moved(selection, dx: dx, dy: dy)
                    }
                    refresh()
                    return
                }
            }
        }
        super.keyDown(with: event)
    }

    override func cancelOperation(_ sender: Any?) {
        if !pendingSuggestions.isEmpty {
            pendingSuggestions.removeAll()
            needsDisplay = true
            return
        }
        if !finishText(commit: false) { onCancel?() }
    }

    func handleCommand(_ event: NSEvent) -> Bool {
        let mods = event.modifierFlags.intersection([.command, .control, .option, .shift])
        let key = event.charactersIgnoringModifiers?.lowercased()

        if stage == .measuring, mods == .command, key == "c" {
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

        guard stage == .editing, !editingText else { return false }
        if mods == .command {
            switch key {
            case "z": perform(.undo)
            case "c": perform(.output(.copy))
            case "s": perform(.output(.quickSave))
            case "e": perform(.output(.openEditor))
            case "o": perform(.output(.recognizeText))
            default: return false
            }
            return true
        }
        if mods == [.command, .shift] {
            switch key {
            case "z": perform(.redo)
            case "s": perform(.output(.saveAs))
            default: return false
            }
            return true
        }
        return false
    }

    func showWindow(_ image: CGImage, at target: WindowTarget) {
        guard stage == .loadingWindow else { return }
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
        stage = .editing
        refresh()
    }

    func windowFailed(_ message: String) {
        stage = .choosingWindow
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
        guard stage == .choosingWindow else { return }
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
                allowsCrossScreen: selectionPurpose.allowsCrossDisplay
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
        guard !toolbarState.isAnalyzing, let selection else { return }
        toolbarState.isAnalyzing = true
        let cropPixels = toPixel(selection)
        var snapshotDoc = document
        snapshotDoc.setCropRect(cropPixels)
        guard let rendered = try? snapshotDoc.renderForAnalysis() else {
            toolbarState.isAnalyzing = false
            show(L10n.t("无法分析当前区域。", "Couldn't analyze the selected area."))
            return
        }
        show(L10n.t("正在本地检测敏感信息…", "Detecting sensitive info on-device…"))
        Task.detached(priority: .userInitiated) {
            let result = try? VisionService.analyze(rendered)
            await MainActor.run { [weak self] in
                guard let self else { return }
                self.toolbarState.isAnalyzing = false
                let found = (result?.suggestions ?? []).map { item -> RedactionSuggestion in
                    var shifted = item
                    // Convert crop-relative pixel coordinates back to full source-image pixel coordinates.
                    shifted = RedactionSuggestion(
                        id: item.id, kind: item.kind, preview: item.preview,
                        rect: item.rect.offsetBy(dx: cropPixels.minX, dy: cropPixels.minY),
                        selected: true
                    )
                    return shifted
                }
                if found.isEmpty {
                    self.show(L10n.t("未检测到邮箱、手机号或密钥。", "No emails, phone numbers, or keys detected."))
                } else {
                    self.pendingSuggestions = found
                    self.message = nil
                    self.needsDisplay = true
                }
            }
        }
    }

    private func commitPendingSuggestions() {
        let chosen = pendingSuggestions.filter(\.selected)
        pendingSuggestions.removeAll()
        if !chosen.isEmpty {
            document.mutate { state in
                for item in chosen {
                    state.layers.append(AnnotationLayer(shape: .solidRedact(item.rect), color: .black, strokeWidth: 4))
                }
            }
            show(L10n.t("已遮盖 \(chosen.count) 处敏感信息。", "Redacted \(chosen.count) sensitive item(s)."))
        }
        refresh()
    }

    private func perform(_ action: ToolbarAction) {
        guard stage == .editing else { return }
        if case .cancel = action {
            cancelOperation(nil)
            return
        }
        if !pendingSuggestions.isEmpty {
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

    private func activatePrimaryDockTab(_ tab: QuickCaptureTab) {
        if modeDockState.visibleTabs.contains(tab) {
            modeDockState.activeTab = tab
            modeDockState.secondaryLabel = nil
        } else {
            modeDockState.activeTab = nil
            modeDockState.secondaryLabel = tab.title
        }
    }

    private func syncModeDockState(for mode: CaptureMode) {
        switch mode {
        case .region:
            activatePrimaryDockTab(.region)
        case .scrolling:
            activatePrimaryDockTab(.scrolling)
        case .silentOCR:
            activatePrimaryDockTab(.ocr)
        case .recordRegion, .recordFullScreen:
            activatePrimaryDockTab(.recordMP4)
        case .recordGIF:
            activatePrimaryDockTab(.recordGIF)
        case .recordWindow:
            modeDockState.activeTab = nil; modeDockState.secondaryLabel = L10n.t("窗口录屏", "Rec Window")
        case .recordWindowGIF:
            modeDockState.activeTab = nil; modeDockState.secondaryLabel = L10n.t("窗口 GIF", "Window GIF")
        case .window:
            modeDockState.activeTab = nil; modeDockState.secondaryLabel = L10n.t("窗口截图", "Window")
        case .fullScreen:
            modeDockState.activeTab = nil; modeDockState.secondaryLabel = L10n.t("全屏截图", "Full Screen")
        case .colorPicker:
            modeDockState.activeTab = nil; modeDockState.secondaryLabel = L10n.t("屏幕取色", "Color Picker")
        case .measure:
            modeDockState.activeTab = nil; modeDockState.secondaryLabel = L10n.t("像素测量", "Ruler")
        case .mirrorRegion:
            modeDockState.activeTab = nil; modeDockState.secondaryLabel = L10n.t("区域镜像", "Area Mirror")
        case .mirrorWindow:
            modeDockState.activeTab = nil; modeDockState.secondaryLabel = L10n.t("窗口镜像", "Window Mirror")
        }
    }

    private func switchMode(_ action: QuickCaptureSwitchAction, broadcast: Bool = true) {
        if broadcast {
            onModeSynced?(action)
        }
        switch action {
        case .selectionAspect(let aspect):
            modeDockState.selectionAspect = aspect
            return
        case .selectionSnapping(let enabled):
            modeDockState.selectionSnapping = enabled
            return
        default:
            break
        }
        if case .cancel = action {
            cancelOperation(nil)
            return
        }
        finishText(commit: false)
        pendingSuggestions.removeAll()
        message = nil
        measureStart = nil
        measureEnd = nil
        hoveredWindow = nil

        // If user already framed a region in editing mode and switches directly to
        // scrolling / record / GIF / OCR / mirror, apply immediately to that exact selection!
        let existingSelection = (stage == .editing && capturedWindowImage == nil) ? selection : nil

        selectionPurpose = .capture
        switch action {
        case .tab(.region):
            activatePrimaryDockTab(.region)
            if existingSelection == nil {
                selection = nil
                stage = .selecting
            }
        case .tab(.scrolling):
            activatePrimaryDockTab(.scrolling)
            if let rect = existingSelection, rect.width >= 48, rect.height >= 64 {
                onScrollRegion?(rect)
                return
            }
            selectionPurpose = .scrolling
            selection = nil
            stage = .selecting
        case .tab(.recordMP4):
            activatePrimaryDockTab(.recordMP4)
            if let rect = existingSelection, rect.width >= 64, rect.height >= 64 {
                onRecordRegion?(rect, .mp4)
                return
            }
            selectionPurpose = .recordArea(.mp4)
            selection = nil
            stage = .selecting
        case .tab(.recordGIF):
            activatePrimaryDockTab(.recordGIF)
            if let rect = existingSelection, rect.width >= 64, rect.height >= 64 {
                onRecordRegion?(rect, .gif)
                return
            }
            selectionPurpose = .recordArea(.gif)
            selection = nil
            stage = .selecting
        case .tab(.ocr):
            activatePrimaryDockTab(.ocr)
            if let rect = existingSelection {
                var exportDoc = document
                exportDoc.setCropRect(toPixel(rect))
                onOutput?(.recognizeText, exportDoc, .original2x, nil)
                return
            }
            selectionPurpose = .recognizeText
            selection = nil
            stage = .selecting
        case .window:
            modeDockState.activeTab = nil
            modeDockState.secondaryLabel = L10n.t("窗口截图", "Window")
            selection = nil
            stage = .choosingWindow
            if let pt = mousePosition { updateHoveredWindow(at: pt) }
        case .fullScreen:
            modeDockState.activeTab = nil
            modeDockState.secondaryLabel = L10n.t("全屏截图", "Full Screen")
            capturedWindowImage = nil
            selection = bounds
            stage = .editing
        case .recordFullScreen:
            onRecordRegion?(bounds, .mp4)
            return
        case .recordWindow:
            modeDockState.activeTab = nil
            modeDockState.secondaryLabel = L10n.t("窗口录屏", "Rec Window")
            selectionPurpose = .recordWindow(.mp4)
            selection = nil
            stage = .choosingWindow
            if let pt = mousePosition { updateHoveredWindow(at: pt) }
        case .recordWindowGIF:
            modeDockState.activeTab = nil
            modeDockState.secondaryLabel = L10n.t("窗口 GIF", "Window GIF")
            selectionPurpose = .recordWindow(.gif)
            selection = nil
            stage = .choosingWindow
            if let pt = mousePosition { updateHoveredWindow(at: pt) }
        case .delayRegion3s:
            onStartDelayRegion3s?()
            return
        case .colorPicker:
            modeDockState.activeTab = nil
            modeDockState.secondaryLabel = L10n.t("屏幕取色", "Color Picker")
            selection = nil
            stage = .colorPicking
        case .measure:
            modeDockState.activeTab = nil
            modeDockState.secondaryLabel = L10n.t("像素测量", "Ruler")
            selection = nil
            stage = .measuring
        case .whiteboard:
            onStartWhiteboard?()
            return
        case .mirrorRegion:
            modeDockState.activeTab = nil
            modeDockState.secondaryLabel = L10n.t("区域镜像", "Area Mirror")
            if let rect = existingSelection, rect.width >= 48, rect.height >= 48 {
                onMirrorRegion?(rect)
                return
            }
            selectionPurpose = .mirrorArea
            selection = nil
            stage = .selecting
        case .mirrorWindow:
            modeDockState.activeTab = nil
            modeDockState.secondaryLabel = L10n.t("窗口镜像", "Window Mirror")
            selectionPurpose = .mirrorWindow
            selection = nil
            stage = .choosingWindow
            if let pt = mousePosition { updateHoveredWindow(at: pt) }
        case .openLibrary:
            onOpenLibrary?()
            return
        case .openSettings:
            onOpenSettings?()
            return
        case .cancel, .selectionAspect, .selectionSnapping:
            break
        }
        refresh()
    }

    private func refresh() {
        controls.update(
            isEditing: stage == .editing, selection: selection,
            canUndo: document.canUndo, canRedo: document.canRedo, dragging: drag != nil
        )
        window?.invalidateCursorRects(for: self)
        needsDisplay = true
    }
}
