import AppKit
import CaptureAirCore

@MainActor
final class EditorDocumentView: NSView, NSTextFieldDelegate {
    let model: ImageEditorModel
    var previewLayer: AnnotationLayer?
    private var dragStart: CGPoint?
    private var dragPoints: [CGPoint] = []
    private var groupOrigins: [UUID: AnnotationLayer] = [:]
    private(set) var groupPreview: [UUID: AnnotationLayer] = [:]
    private var movingLayerOrig: AnnotationLayer?
    private var dragBaseImage: CGImage?
    private(set) var dragForeground: [AnnotationLayer] = []
    private var draggedLayer: AnnotationLayer?
    private(set) var resizingLayerHandle: AnnotationLayer.ControlHandle?
    private let textEditor = AnnotationTextEditor()
    private var pendingEffect: AnnotationLayer?
    var cachedComposite: CGImage?
    var cachedOriginal: CGImage?
    private var cachedVersion: Int = -1
    private var lastIsCropping = false
    var cropDrag: (horizontal: NSRectEdge?, vertical: NSRectEdge?, origin: CGPoint, rect: CGRect)?
    var bandStart: CGFloat?
    private(set) var selectionPointer: CGPoint?
    private var selectionTrackingArea: NSTrackingArea?

    private var isSpaceHeld = false
    private var isPanning = false
    private var panStartScreen: NSPoint = .zero
    private var panStartClipOrigin: NSPoint = .zero

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    init(model: ImageEditorModel) {
        self.model = model
        super.init(frame: .zero)
        wantsLayer = true
        syncWithModel()
    }

    required init?(coder: NSCoder) { nil }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil {
            finishLayerDrag()
            if pendingEffect != nil {
                model.cancelPixelPreview()
                pendingEffect = nil
                cachedVersion = -1
            }
        }
        Task { @MainActor [weak self] in
            guard let self, let scroll = self.enclosingScrollView else { return }
            self.handleViewportChanged(scroll.contentView.bounds.size)
        }
    }

    override func updateTrackingAreas() {
        if let selectionTrackingArea { removeTrackingArea(selectionTrackingArea) }
        let area = NSTrackingArea(
            rect: .zero, options: [.inVisibleRect, .activeInKeyWindow, .mouseMoved, .mouseEnteredAndExited],
            owner: self
        )
        addTrackingArea(area)
        selectionTrackingArea = area
        super.updateTrackingAreas()
    }

    override func mouseEntered(with event: NSEvent) {
        updateSelectionPointer(convert(event.locationInWindow, from: nil))
    }

    override func mouseMoved(with event: NSEvent) {
        updateSelectionPointer(convert(event.locationInWindow, from: nil))
    }

    override func mouseExited(with event: NSEvent) {
        updateSelectionPointer(nil)
    }

    private func updateSelectionPointer(_ point: CGPoint?) {
        let previous = selectionPointer
        selectionPointer = point
        guard AirGlassRuntime.shared.isLiquidGlassActive, !model.showOriginalPreview,
              cropDrag == nil, resizingLayerHandle == nil else { return }

        if let draft = model.cropDraft, !model.isRemovingBand {
            let frame = cropViewRect(draft, in: imageViewRect)
            AirSelectionChrome.invalidateHover(on: frame, in: self, from: previous, to: point)
        } else if !model.isCropping,
                  let layer = model.document.state.layers.first(where: { $0.id == model.selectedLayerID }) {
            let frame = toViewRect(layer.boundingBox)
            AirSelectionChrome.invalidateHover(on: frame, in: self, from: previous, to: point)
        }
    }

    var scaleToView: CGFloat {
        CGFloat(model.zoom) / max(1, model.document.sourceScale)
    }

    var margin: CGFloat { PreviewZoomCalculator.defaultMargin }

    var activeImage: CGImage {
        if let cropPreview = model.cropPreview { return cropPreview }
        if model.showOriginalPreview {
            return cachedOriginal ?? model.document.sourceImage
        }
        return dragBaseImage ?? cachedComposite ?? model.document.sourceImage
    }

    var committedEffect: AnnotationLayer? {
        dragBaseImage == nil ? pendingEffect : nil
    }

    var livePreviewLayer: AnnotationLayer? {
        dragBaseImage == nil ? previewLayer : (draggedLayer ?? movingLayerOrig)
    }

    var layerBeingDragged: AnnotationLayer? { draggedLayer }

    func handleViewportChanged(_ viewportSize: CGSize) {
        guard viewportSize.width >= 120, viewportSize.height >= 120 else { return }
        refreshCachedImagesIfNeeded()
        let img = activeImage
        model.applyViewportLayout(
            viewportSize: viewportSize,
            imagePixelSize: CGSize(width: img.width, height: img.height)
        )
        syncWithModel()
    }

    private func refreshCachedImagesIfNeeded() {
        if dragBaseImage == nil, cachedVersion != model.document.version {
            if pendingEffect != nil {
                model.cancelPixelPreview()
                pendingEffect = nil
            }
            cachedComposite = model.renderPreviewImage()
            cachedOriginal = model.renderOriginalPreviewImage()
            cachedVersion = model.document.version
        }
    }

    func syncWithModel() {
        let cropModeChanged = lastIsCropping != model.isCropping
        if cropModeChanged {
            lastIsCropping = model.isCropping
            cropDrag = nil
            bandStart = nil
        }
        let versionChanged = dragBaseImage == nil && cachedVersion != model.document.version
        refreshCachedImagesIfNeeded()
        let img = activeImage
        let viewport = enclosingScrollView?.contentView.bounds.size ?? NSSize(width: 840, height: 640)
        if (!model.hasInitializedFit || versionChanged || cropModeChanged) && viewport.width >= 120 && viewport.height >= 120 {
            model.applyViewportLayout(
                viewportSize: viewport,
                imagePixelSize: CGSize(width: img.width, height: img.height)
            )
        }

        let contentW = CGFloat(img.width) * scaleToView + margin * 2
        let contentH = CGFloat(img.height) * scaleToView + margin * 2
        let nextSize = NSSize(
            width: max(contentW, viewport.width).rounded(),
            height: max(contentH, viewport.height).rounded()
        )
        if frame.size != nextSize {
            setFrameSize(nextSize)
        }
        if model.pendingScrollToTop, let clip = enclosingScrollView?.contentView {
            model.pendingScrollToTop = false
            let topX = max(0, ((nextSize.width - viewport.width) / 2).rounded())
            clip.scroll(to: NSPoint(x: topX, y: 0))
            enclosingScrollView?.reflectScrolledClipView(clip)
        }
        if let scroll = enclosingScrollView, let draft = model.cropDraft, let edge = model.takePendingCropEdge() {
            let crop = cropViewRect(draft, in: imageViewRect)
            let clip = scroll.contentView
            let targetY = edge == .top ? crop.minY - margin : crop.maxY + margin - clip.bounds.height
            let target = NSRect(x: clip.bounds.minX, y: targetY, width: clip.bounds.width, height: clip.bounds.height)
            clip.scroll(to: clip.constrainBoundsRect(target).origin)
            scroll.reflectScrolledClipView(clip)
        }
        needsDisplay = true
    }

    var imageViewRect: CGRect {
        let img = activeImage
        let w = (CGFloat(img.width) * scaleToView).rounded()
        let h = (CGFloat(img.height) * scaleToView).rounded()
        let x = max(margin, ((bounds.width - w) / 2).rounded())
        let y = max(margin, ((bounds.height - h) / 2).rounded())
        return CGRect(x: x, y: y, width: w, height: h)
    }

    var beautifyPaddingPixels: CGFloat {
        model.document.state.beautify.enabled && !model.showOriginalPreview ? model.document.state.beautify.padding : 0
    }

    /// Maps view point into cropped source-pixel space, accounting for Beautify canvas padding.
    func toSourcePixel(_ pt: CGPoint) -> CGPoint {
        let rect = imageViewRect
        let crop = model.document.state.cropRect
        let pad = beautifyPaddingPixels
        let px = (pt.x - rect.minX) / max(0.01, scaleToView) - pad + crop.minX
        let py = (pt.y - rect.minY) / max(0.01, scaleToView) - pad + crop.minY
        return CGPoint(x: px, y: py)
    }

    func toViewRect(_ pixelRect: CGRect) -> CGRect {
        let rect = imageViewRect
        let crop = model.document.state.cropRect
        let pad = beautifyPaddingPixels
        return CGRect(
            x: rect.minX + (pixelRect.minX - crop.minX + pad) * scaleToView,
            y: rect.minY + (pixelRect.minY - crop.minY + pad) * scaleToView,
            width: pixelRect.width * scaleToView,
            height: pixelRect.height * scaleToView
        )
    }


    override func draw(_ dirtyRect: NSRect) {
        drawContent(in: dirtyRect)
    }

    private func zoomAround(windowPoint: NSPoint, factor: Double) {
        guard let scroll = enclosingScrollView else {
            model.setCustomZoom(model.zoom * factor)
            return
        }
        let clip = scroll.contentView
        let clipPt = clip.convert(windowPoint, from: nil)
        let docPt = convert(windowPoint, from: nil)
        let oldRect = imageViewRect
        let fracX = oldRect.width > 0 ? (docPt.x - oldRect.minX) / oldRect.width : 0.5
        let fracY = oldRect.height > 0 ? (docPt.y - oldRect.minY) / oldRect.height : 0.5

        let target = PreviewZoomCalculator.clamp(model.zoom * factor)
        guard abs(target - model.zoom) > 0.001 else { return }
        model.setCustomZoom(target)
        syncWithModel()

        let newRect = imageViewRect
        let targetDocX = newRect.minX + fracX * newRect.width
        let targetDocY = newRect.minY + fracY * newRect.height
        let maxX = max(0, bounds.width - clip.bounds.width)
        let maxY = max(0, bounds.height - clip.bounds.height)
        let nextOrigin = NSPoint(
            x: min(max(0, (targetDocX - clipPt.x).rounded()), maxX),
            y: min(max(0, (targetDocY - clipPt.y).rounded()), maxY)
        )
        clip.scroll(to: nextOrigin)
        scroll.reflectScrolledClipView(clip)
        updateSelectionPointer(convert(windowPoint, from: nil))
    }

    override func magnify(with event: NSEvent) {
        let factor = max(0.5, 1.0 + Double(event.magnification))
        zoomAround(windowPoint: event.locationInWindow, factor: factor)
    }

    override func scrollWheel(with event: NSEvent) {
        if event.modifierFlags.contains(.command) {
            let delta = Double(event.scrollingDeltaY)
            if abs(delta) > 0.01 {
                let factor = delta > 0 ? 1.0 + min(0.25, delta * 0.015) : 1.0 / (1.0 + min(0.25, -delta * 0.015))
                zoomAround(windowPoint: event.locationInWindow, factor: factor)
                return
            }
        }
        super.scrollWheel(with: event)
        updateSelectionPointer(convert(event.locationInWindow, from: nil))
    }

    private func beginPan(with event: NSEvent) {
        guard let clip = enclosingScrollView?.contentView else { return }
        isPanning = true
        panStartScreen = NSEvent.mouseLocation
        panStartClipOrigin = clip.bounds.origin
        updateSelectionPointer(nil)
        NSCursor.closedHand.set()
    }

    private func updatePan() {
        guard isPanning, let scroll = enclosingScrollView else { return }
        let clip = scroll.contentView
        let cur = NSEvent.mouseLocation
        let dx = cur.x - panStartScreen.x
        let dy = cur.y - panStartScreen.y
        let maxX = max(0, bounds.width - clip.bounds.width)
        let maxY = max(0, bounds.height - clip.bounds.height)
        // `isFlipped == true`, while NSEvent.mouseLocation has +Y upward.
        let nextOrigin = NSPoint(
            x: min(max(0, (panStartClipOrigin.x - dx).rounded()), maxX),
            y: min(max(0, (panStartClipOrigin.y + dy).rounded()), maxY)
        )
        clip.scroll(to: nextOrigin)
        scroll.reflectScrolledClipView(clip)
    }

    private func endPan() {
        isPanning = false
        if isSpaceHeld {
            NSCursor.openHand.set()
        } else {
            NSCursor.arrow.set()
        }
    }

    override func otherMouseDown(with event: NSEvent) {
        beginPan(with: event)
    }

    override func otherMouseDragged(with event: NSEvent) {
        updatePan()
    }

    override func otherMouseUp(with event: NSEvent) {
        endPan()
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        finishLayerDrag()
        if isSpaceHeld {
            beginPan(with: event)
            return
        }
        if model.showOriginalPreview { return }

        let pt = convert(event.locationInWindow, from: nil)
        updateSelectionPointer(pt)
        if finishText(commit: true) { return }
        if let draft = model.cropDraft {
            beginCropDrag(at: pt, draft: draft)
            if cropDrag != nil { needsDisplay = true }
            return
        }

        if !model.pendingSuggestions.isEmpty {
            if let idx = model.pendingSuggestions.firstIndex(where: { toViewRect($0.rect).contains(pt) }) {
                model.pendingSuggestions[idx].selected.toggle()
                needsDisplay = true
                return
            }
        }

        let px = toSourcePixel(pt)
        let hitTolerance = 16 / max(0.01, scaleToView)

        if model.tool == .move, event.modifierFlags.contains(.shift),
           let hit = model.document.topmostLayer(at: px, tolerance: hitTolerance) {
            model.toggleLayer(hit)
            needsDisplay = true
            return
        }

        if model.selectedLayerIDs.count == 1, let selID = model.selectedLayerID,
           let selected = model.document.state.layers.first(where: { $0.id == selID }),
           let handle = selected.hitTestHandle(px, tolerance: hitTolerance) {
            movingLayerOrig = selected
            prepareLayerDragPreview(selected)
            resizingLayerHandle = handle
            dragStart = px
            needsDisplay = true
            return
        }

        let hitLayer = model.document.topmostLayer(at: px, tolerance: hitTolerance)

        // Double-click any existing text / callout layer to re-edit in place in ANY tool!
        if event.clickCount == 2, let hitLayer, let text = AnnotationTextEditor.ExistingText(hitLayer) {
            beginEditingExistingTextLayer(text)
            return
        }

        // Direct layer drag without switching tools when holding Option (⌥) or clicking the selected layer.
        let wantsDirectLayerDrag = model.tool == .move
            || event.modifierFlags.contains(.option)
            || (hitLayer != nil && hitLayer?.id == model.selectedLayerID)

        if wantsDirectLayerDrag, let hitLayer {
            if !model.selectedLayerIDs.contains(hitLayer.id) { model.selectedLayerID = hitLayer.id }
            if model.selectedLayerIDs.count > 1, let bottom = model.selectedLayers.first {
                groupOrigins = Dictionary(model.selectedLayers.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
                movingLayerOrig = bottom
                prepareLayerDragPreview(bottom)
                needsDisplay = true
                dragStart = px
                return
            }
            model.selectedLayerID = hitLayer.id
            model.color = hitLayer.color
            movingLayerOrig = hitLayer
            prepareLayerDragPreview(hitLayer)
            resizingLayerHandle = hitLayer.hitTestHandle(px, tolerance: hitTolerance)
            dragStart = px
            needsDisplay = true
            return
        }

        if model.tool == .move {
            model.selectedLayerID = nil
            if event.clickCount == 2 {
                if model.zoomMode == .fitWindow {
                    model.setCustomZoom(1.0)
                } else {
                    model.setZoomMode(.fitWindow)
                }
                return
            }
            // Dragging empty canvas in Move tool pans smoothly when zoomed in.
            beginPan(with: event)
            needsDisplay = true
            return
        }

        if model.tool == .stepNumber {
            let layer = AnnotationLayer(shape: .stepNumber(px), color: model.color, strokeWidth: model.stroke.points * model.document.sourceScale)
            model.document.appendLayer(layer)
            syncWithModel()
            return
        }

        if model.tool == .stamp {
            let layer = AnnotationLayer(
                shape: .stamp(kind: model.stampKind, center: px),
                color: model.color,
                strokeWidth: model.stroke.points * model.document.sourceScale
            )
            model.document.appendLayer(layer)
            syncWithModel()
            return
        }

        if model.tool.isTextBased {
            beginText(at: pt, pixelOrigin: px)
            return
        }

        dragStart = px
        dragPoints = [px]
    }

    override func mouseDragged(with event: NSEvent) {
        if isPanning {
            updatePan()
            return
        }
        if model.isCropping {
            if cropDrag != nil || bandStart != nil { autoscroll(with: event) }
            let point = convert(event.locationInWindow, from: nil)
            selectionPointer = point
            updateCropDrag(at: point)
            return
        }
        guard let start = dragStart else { return }
        let pt = convert(event.locationInWindow, from: nil)
        let end = toSourcePixel(pt)

        if !groupOrigins.isEmpty {
            if dragBaseImage != nil {
                let moved = groupOrigins.mapValues { $0.translated(dx: end.x - start.x, dy: end.y - start.y) }
                for (id, layer) in moved {
                    let previous = groupPreview[id] ?? groupOrigins[id] ?? layer
                    let pad = max(24, layer.strokeWidth * scaleToView + 10)
                    let dirty = previous.boundingBox.union(layer.boundingBox)
                    setNeedsDisplay(toViewRect(dirty).insetBy(dx: -pad, dy: -pad))
                }
                groupPreview = moved
                draggedLayer = movingLayerOrig.flatMap { moved[$0.id] }
                return
            }
            model.document.mutateContinuously { state in
                for index in state.layers.indices {
                    guard let original = groupOrigins[state.layers[index].id] else { continue }
                    state.layers[index] = original.translated(dx: end.x - start.x, dy: end.y - start.y)
                }
            }
            syncWithModel()
            return
        }
        if let orig = movingLayerOrig {
            let updated: AnnotationLayer
            if let handle = resizingLayerHandle {
                updated = orig.resized(handle: handle, to: end, shiftSnap: event.modifierFlags.contains(.shift))
            } else {
                updated = orig.translated(dx: end.x - start.x, dy: end.y - start.y)
            }
            if dragBaseImage == nil {
                model.document.updateLayer(updated, continuously: true)
                syncWithModel()
            } else {
                let previous = draggedLayer ?? orig
                guard updated != previous else { return }
                draggedLayer = updated
                let padding = max(24, updated.strokeWidth * scaleToView + 10)
                let changed = toViewRect(updated.boundingBox.union(previous.boundingBox))
                setNeedsDisplay(changed.insetBy(dx: -padding, dy: -padding))
            }
            return
        }

        if model.tool == .brush || model.tool == .highlighter { dragPoints.append(end) }
        let sw = model.stroke.points * model.document.sourceScale
        let shape = AnnotationDrag.shape(
            for: model.tool, startPixel: start, endPixel: end,
            points: dragPoints, shiftHeld: event.modifierFlags.contains(.shift),
            sourceScale: model.document.sourceScale
        )
        previewLayer = shape.map { AnnotationLayer(shape: $0, color: model.color, strokeWidth: sw) }
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        if isPanning {
            endPan()
            return
        }
        let point = convert(event.locationInWindow, from: nil)
        selectionPointer = visibleRect.contains(point) ? point : nil
        if model.isCropping {
            updateCropDrag(at: point)
            cropDrag = nil
            bandStart = nil
            return
        }
        if let previewLayer {
            let base = pendingEffect == nil && cachedVersion == model.document.version ? cachedComposite : nil
            model.document.appendLayer(previewLayer)
            if let base { settleEffectIfPossible(previewLayer, over: base) }
            self.previewLayer = nil
            syncWithModel()
        }
        dragStart = nil
        dragPoints.removeAll()
        if movingLayerOrig != nil {
            finishLayerDrag()
            syncWithModel()
        }
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53, movingLayerOrig != nil {
            finishLayerDrag(cancel: true)
            dragStart = nil
            syncWithModel()
            return
        }
        if event.keyCode == 53, model.selectedLayerIDs.count > 1 {
            model.selectedLayerIDs = []
            needsDisplay = true
            return
        }
        if event.keyCode == 49 && !textEditor.isEditing { // Space to pan
            if !isSpaceHeld {
                isSpaceHeld = true
                NSCursor.openHand.set()
            }
            return
        }
        if model.isCropping {
            switch event.keyCode {
            case 36, 76: model.endCrop(apply: true)
            case 53: model.endCrop(apply: false)
            default: super.keyDown(with: event)
            }
            return
        }
        if event.keyCode == 51 || event.keyCode == 117 { // Backspace / Delete
            model.deleteSelectedLayer()
            syncWithModel()
            return
        }
        if !textEditor.isEditing, [123, 124, 125, 126].contains(event.keyCode),
           model.selectedLayerID != nil {
            let step: CGFloat = (event.modifierFlags.contains(.shift) ? 10 : 1) * model.document.sourceScale
            let dx: CGFloat = event.keyCode == 123 ? -step : event.keyCode == 124 ? step : 0
            let dy: CGFloat = event.keyCode == 126 ? -step : event.keyCode == 125 ? step : 0
            model.editSelection { $0 = $0.translated(dx: dx, dy: dy) }
            syncWithModel()
            return
        }
        super.keyDown(with: event)
    }

    private func finishLayerDrag(cancel: Bool = false) {
        guard movingLayerOrig != nil else { return }
        let preview = draggedLayer
        let base = dragBaseImage
        movingLayerOrig = nil
        let moved = groupPreview
        groupPreview = [:]
        groupOrigins.removeAll()
        dragBaseImage = nil
        dragForeground = []
        draggedLayer = nil
        resizingLayerHandle = nil
        if !moved.isEmpty {
            if !cancel {
                model.document.mutate { state in
                    for i in state.layers.indices {
                        if let layer = moved[state.layers[i].id] { state.layers[i] = layer }
                    }
                }
            }
        } else if let preview {
            if !cancel {
                model.document.updateLayer(preview)
                if let base { settleEffectIfPossible(preview, over: base) }
            }
        } else if cancel {
            model.document.cancelContinuousEdit()
        } else {
            model.document.finishContinuousEdit()
        }
        needsDisplay = true
    }

    // Keep the released patch visible over the exact drag base until the full bitmap is ready.
    private func settleEffectIfPossible(_ layer: AnnotationLayer, over base: CGImage) {
        guard window != nil, model.document.supportsPixelEffectPreview,
              model.document.state.layers.last == layer else { return }
        pendingEffect = layer
        cachedComposite = base
        let version = model.document.version
        cachedVersion = version
        let task = model.preparePixelPreview()
        Task { [weak self] in
            guard let image = await task.value, let self, !task.isCancelled,
                  self.model.document.version == version, self.pendingEffect == layer else { return }
            self.cachedComposite = image
            self.pendingEffect = nil
            let patch = self.toViewRect(layer.boundingBox)
            let pad = max(4, 2 * self.scaleToView)
            self.setNeedsDisplay(patch.insetBy(dx: -pad, dy: -pad))
        }
    }

    private func prepareLayerDragPreview(_ layer: AnnotationLayer) {
        // Keep lower layers in a static bitmap and replay upper vectors in the dirty region.
        // Global masks, transforms and sampled foreground effects use the full renderer.
        let state = model.document.state
        guard let index = state.layers.firstIndex(where: { $0.id == layer.id }), state.quarterTurns == 0,
              !state.beautify.enabled, !state.watermark.enabled, !state.retro.enabled else { return }
        switch layer.shape {
        case .arrow, .line, .rectangle, .ellipse, .brush, .highlighter, .solidRedact, .backgroundErase, .blur, .mosaic:
            let foreground = state.layers.dropFirst(index + 1)
            guard foreground.allSatisfy({ upper in
                switch upper.shape {
                case .arrow, .line, .rectangle, .ellipse, .brush, .highlighter, .solidRedact, .backgroundErase: true
                default: false
                }
            }) else { return }
            if index == 0 {
                dragBaseImage = model.renderOriginalPreviewImage()
            } else {
                let base = ImageDocument(sourceImage: model.document.sourceImage,
                                         sourceScale: model.document.sourceScale,
                                         cropRect: state.cropRect, layers: Array(state.layers.prefix(index)))
                dragBaseImage = try? base.renderComposite()
            }
            if dragBaseImage != nil { dragForeground = Array(foreground) }
        default: break
        }
    }

    override func keyUp(with event: NSEvent) {
        if event.keyCode == 49 {
            isSpaceHeld = false
            if !isPanning { NSCursor.arrow.set() }
            return
        }
        super.keyUp(with: event)
    }

    private func beginEditingExistingTextLayer(_ text: AnnotationTextEditor.ExistingText) {
        model.selectedLayerID = text.id
        model.color = text.color
        let viewOrigin = toViewRect(CGRect(origin: text.origin, size: .zero)).origin
        beginText(at: viewOrigin, pixelOrigin: text.origin, existing: text)
    }

    private func beginText(at viewPoint: CGPoint, pixelOrigin: CGPoint, existing: AnnotationTextEditor.ExistingText? = nil) {
        let isCallout = existing?.isCallout ?? (model.tool == .callout)
        let fontSize = existing?.fontSize ?? (model.fontSize.points * model.document.sourceScale)
        let viewFont = max(12, fontSize * scaleToView)
        let frame = CGRect(x: viewPoint.x, y: viewPoint.y, width: 260, height: max(26, viewFont * 1.45))
        let placeholder = isCallout
            ? L10n.t("输入批注标签，回车添加", "Enter callout text, Return to add")
            : L10n.t("输入文字，回车添加", "Enter text, Return to add")
        textEditor.begin(
            in: self, frame: frame, fontSize: viewFont, pixelOrigin: pixelOrigin,
            isCallout: isCallout, color: model.color, existing: existing,
            placeholder: placeholder, compact: false
        ) { addSubview($0) }
    }

    @discardableResult
    private func finishText(commit: Bool) -> Bool {
        guard let draft = textEditor.end(in: self) else { return false }
        if commit {
            let fontSize = model.fontSize.points * model.document.sourceScale
            let strokeWidth = model.stroke.points * model.document.sourceScale
            let outcome = draft.apply(to: &model.document, fontSize: fontSize, color: model.color, strokeWidth: strokeWidth)
            if outcome == .removedSelection { model.selectedLayerID = nil }
            if outcome != .unchanged { syncWithModel() }
        }
        return true
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        if selector == #selector(insertNewline(_:)) { return finishText(commit: true) }
        if selector == #selector(cancelOperation(_:)) { return finishText(commit: false) }
        return false
    }
}
