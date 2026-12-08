import AppKit
import CaptureAirCore
import SwiftUI

/// AppKit scrollable & zoomable studio canvas that renders in true source-pixel space,
/// auto-fits to viewport, and supports pinch-to-zoom, ⌘+scroll zoom, and Space+drag panning.
struct ScrollableEditorCanvas: NSViewRepresentable {
    let model: ImageEditorModel
    let documentVersion: Int
    let zoom: Double
    let zoomMode: PreviewZoomMode
    let isCropping: Bool
    let cropRevealRequestID: Int
    let showOriginalPreview: Bool
    let selectedLayerID: UUID?
    let pendingSuggestionCount: Int

    private static let studioCanvasColor = NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(srgbRed: 0.10, green: 0.11, blue: 0.14, alpha: 1.0)
            : NSColor(srgbRed: 0.92, green: 0.935, blue: 0.955, alpha: 1.0)
    }

    final class Coordinator: NSObject {
        var frameObserver: NSObjectProtocol?

        deinit {
            if let frameObserver {
                NotificationCenter.default.removeObserver(frameObserver)
            }
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = true
        scroll.backgroundColor = Self.studioCanvasColor
        scroll.contentView.postsFrameChangedNotifications = true

        let canvas = EditorDocumentView(model: model)
        scroll.documentView = canvas

        context.coordinator.frameObserver = NotificationCenter.default.addObserver(
            forName: NSView.frameDidChangeNotification,
            object: scroll.contentView,
            queue: .main
        ) { [weak scroll, weak canvas] _ in
            Task { @MainActor in
                guard let scroll, let canvas else { return }
                canvas.handleViewportChanged(scroll.contentView.bounds.size)
            }
        }
        return scroll
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        _ = (documentVersion, zoom, zoomMode, isCropping, cropRevealRequestID, showOriginalPreview, selectedLayerID, pendingSuggestionCount)
        guard let canvas = scrollView.documentView as? EditorDocumentView else { return }
        canvas.syncWithModel()
    }
}

@MainActor
private final class EditorDocumentView: NSView, NSTextFieldDelegate {
    private let model: ImageEditorModel
    private var previewLayer: AnnotationLayer?
    private var dragStart: CGPoint?
    private var dragPoints: [CGPoint] = []
    private var movingLayerOrig: AnnotationLayer?
    private var resizingLayerHandle: AnnotationLayer.ControlHandle?
    private var textField: NSTextField?
    private var textPixelOrigin: CGPoint?
    private var editingTextLayerID: UUID?
    private var editingTextLayerIsCallout = false
    private var editingTextLayerFontSize: CGFloat?
    private var editingTextLayerColor: AnnotationColor?
    private var cachedComposite: CGImage?
    private var cachedOriginal: CGImage?
    private var cachedVersion: Int = -1
    private var lastIsCropping = false
    private var cropDrag: (horizontal: NSRectEdge?, vertical: NSRectEdge?, origin: CGPoint, rect: CGRect)?
    private var bandStart: CGFloat?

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
        Task { @MainActor [weak self] in
            guard let self, let scroll = self.enclosingScrollView else { return }
            self.handleViewportChanged(scroll.contentView.bounds.size)
        }
    }

    private var scaleToView: CGFloat {
        CGFloat(model.zoom) / max(1, model.document.sourceScale)
    }

    private var margin: CGFloat { PreviewZoomCalculator.defaultMargin }

    private var activeImage: CGImage {
        if let cropPreview = model.cropPreview { return cropPreview }
        if model.showOriginalPreview {
            return cachedOriginal ?? model.document.sourceImage
        }
        return cachedComposite ?? model.document.sourceImage
    }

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
        if cachedVersion != model.document.version {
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
        let versionChanged = cachedVersion != model.document.version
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

    private var imageViewRect: CGRect {
        let img = activeImage
        let w = (CGFloat(img.width) * scaleToView).rounded()
        let h = (CGFloat(img.height) * scaleToView).rounded()
        let x = max(margin, ((bounds.width - w) / 2).rounded())
        let y = max(margin, ((bounds.height - h) / 2).rounded())
        return CGRect(x: x, y: y, width: w, height: h)
    }

    private var beautifyPaddingPixels: CGFloat {
        model.document.state.beautify.enabled && !model.showOriginalPreview ? model.document.state.beautify.padding : 0
    }

    /// Maps view point into cropped source-pixel space, accounting for Beautify canvas padding.
    private func toSourcePixel(_ pt: CGPoint) -> CGPoint {
        let rect = imageViewRect
        let crop = model.document.state.cropRect
        let pad = beautifyPaddingPixels
        let px = (pt.x - rect.minX) / max(0.01, scaleToView) - pad + crop.minX
        let py = (pt.y - rect.minY) / max(0.01, scaleToView) - pad + crop.minY
        return CGPoint(x: px, y: py)
    }

    private func toViewRect(_ pixelRect: CGRect) -> CGRect {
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

    private func drawTransparencyCheckerboard(in rect: CGRect, context: CGContext) {
        let tile: CGFloat = 10
        let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let c1 = isDark ? NSColor(white: 0.16, alpha: 1).cgColor : NSColor(white: 0.96, alpha: 1).cgColor
        let c2 = isDark ? NSColor(white: 0.21, alpha: 1).cgColor : NSColor(white: 0.88, alpha: 1).cgColor
        context.saveGState()
        context.clip(to: rect)
        context.setFillColor(c1)
        context.fill(rect)
        context.setFillColor(c2)
        var y = rect.minY
        var row = 0
        while y < rect.maxY {
            var x = rect.minX + (row % 2 == 0 ? 0 : tile)
            while x < rect.maxX {
                context.fill(CGRect(x: x, y: y, width: tile, height: tile))
                x += tile * 2
            }
            y += tile
            row += 1
        }
        context.restoreGState()
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        let drawRect = imageViewRect
        let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let needsChecker = !model.isCropping && model.document.state.beautify.enabled
            && !model.showOriginalPreview
            && model.document.state.beautify.background == .transparent

        // Subtle studio artboard shadow so white screenshots stand out cleanly from the canvas.
        context.saveGState()
        let shadowColor = NSColor.black.withAlphaComponent(isDark ? 0.50 : 0.16).cgColor
        context.setShadow(offset: CGSize(width: 0, height: -6), blur: 20, color: shadowColor)
        context.setFillColor(needsChecker ? NSColor.clear.cgColor : (isDark ? NSColor(white: 0.14, alpha: 1).cgColor : NSColor.white.cgColor))
        context.fill(drawRect)
        context.restoreGState()

        if needsChecker {
            drawTransparencyCheckerboard(in: drawRect, context: context)
        }

        let img = activeImage
        context.saveGState()
        context.translateBy(x: 0, y: drawRect.minY + drawRect.maxY)
        context.scaleBy(x: 1, y: -1)
        context.interpolationQuality = scaleToView >= 1.5 ? .none : .high
        context.draw(img, in: drawRect)
        context.restoreGState()

        // Crisp 1px framing hairline around the screenshot.
        let frameBorder = NSBezierPath(rect: drawRect.insetBy(dx: 0.5, dy: 0.5))
        (isDark ? NSColor.white.withAlphaComponent(0.12) : NSColor.black.withAlphaComponent(0.10)).setStroke()
        frameBorder.lineWidth = 1
        frameBorder.stroke()

        if let draft = model.cropDraft {
            drawCrop(draft, in: drawRect, context: context)
            return
        }
        if model.showOriginalPreview { return }

        // Draw live drag preview overlay & selection outline.
        if let previewLayer {
            context.saveGState()
            let crop = model.document.state.cropRect
            let pad = beautifyPaddingPixels
            let contentClip = CGRect(
                x: drawRect.minX + pad * scaleToView,
                y: drawRect.minY + pad * scaleToView,
                width: crop.width * scaleToView,
                height: crop.height * scaleToView
            )
            context.clip(to: contentClip)
            context.translateBy(
                x: drawRect.minX + (pad - crop.minX) * scaleToView,
                y: drawRect.minY + (pad - crop.minY) * scaleToView
            )
            context.scaleBy(x: scaleToView, y: scaleToView)
            ImageDocument.draw(layer: previewLayer, stepIndex: model.document.state.layers.count + 1,
                               in: context, sourceImage: model.document.sourceImage)
            context.restoreGState()
        }

        if let selID = model.selectedLayerID,
           let layer = model.document.state.layers.first(where: { $0.id == selID }) {
            let box = toViewRect(layer.boundingBox)
            NSColor.systemBlue.setStroke()
            let path = NSBezierPath(rect: box)
            path.lineWidth = 1.5
            path.setLineDash([4, 3], count: 2, phase: 0)
            path.stroke()

            let handleR: CGFloat = 5.0
            for item in layer.controlHandles {
                let viewPt = toViewRect(CGRect(origin: item.point, size: .zero)).origin
                let hRect = CGRect(x: viewPt.x - handleR, y: viewPt.y - handleR, width: handleR * 2, height: handleR * 2)
                let circle = NSBezierPath(ovalIn: hRect)
                NSColor.white.setFill()
                circle.fill()
                NSColor.systemBlue.setStroke()
                circle.lineWidth = 1.8
                circle.stroke()
            }
        }

        for suggestion in model.pendingSuggestions {
            let box = toViewRect(suggestion.rect)
            (suggestion.selected ? NSColor.systemOrange : NSColor.systemGray).withAlphaComponent(0.28).setFill()
            box.fill()
            (suggestion.selected ? NSColor.systemOrange : NSColor.systemGray).setStroke()
            NSBezierPath(rect: box).stroke()
        }
    }

    private func cropViewRect(_ draft: CGRect, in image: CGRect) -> CGRect {
        CGRect(x: image.minX + draft.minX * image.width, y: image.minY + draft.minY * image.height,
               width: draft.width * image.width, height: draft.height * image.height)
    }

    private func drawCrop(_ draft: CGRect, in image: CGRect, context: CGContext) {
        guard !draft.isEmpty else { return }
        let frame = cropViewRect(draft, in: image)
        context.saveGState()
        defer { context.restoreGState() }
        if model.isRemovingBand {
            context.setFillColor(NSColor.systemRed.withAlphaComponent(0.25).cgColor)
            context.fill(frame)
            context.setStrokeColor(NSColor.systemRed.cgColor)
            context.setLineWidth(2)
            context.stroke(frame)
            return
        }
        context.addRect(image)
        context.addRect(frame)
        context.setFillColor(NSColor.black.withAlphaComponent(0.55).cgColor)
        context.fillPath(using: .evenOdd)
        context.setStrokeColor(NSColor.systemBlue.cgColor)
        context.setLineWidth(2)
        context.stroke(frame)
        context.setFillColor(NSColor.white.cgColor)
        let corners = [CGPoint(x: frame.minX, y: frame.minY), CGPoint(x: frame.maxX, y: frame.minY),
                       CGPoint(x: frame.minX, y: frame.maxY), CGPoint(x: frame.maxX, y: frame.maxY)]
        let edgeCenters = [CGPoint(x: frame.midX, y: frame.minY), CGPoint(x: frame.midX, y: frame.maxY),
                           CGPoint(x: frame.minX, y: frame.midY), CGPoint(x: frame.maxX, y: frame.midY)]
        for point in corners + edgeCenters {
            let handle = CGRect(x: point.x - 4, y: point.y - 4, width: 8, height: 8)
            context.fill(handle)
            context.stroke(handle)
        }
    }

    private func beginCropDrag(at point: CGPoint, draft: CGRect) {
        let image = imageViewRect
        let frame = cropViewRect(draft, in: image)
        let tolerance: CGFloat = 10
        let nearFrame = !draft.isEmpty && frame.insetBy(dx: -tolerance, dy: -tolerance).contains(point)
        let vertical: NSRectEdge? = nearFrame && min(abs(point.y - frame.minY), abs(point.y - frame.maxY)) <= tolerance
            ? (point.y <= frame.midY ? .minY : .maxY) : nil
        if model.isRemovingBand {
            if let vertical {
                cropDrag = (nil, vertical, point, draft)
            } else if image.contains(point) {
                bandStart = (point.y - image.minY) / max(1, image.height)
                updateCropDrag(at: point)
            }
            return
        }
        guard nearFrame else { return }
        let horizontal: NSRectEdge? = min(abs(point.x - frame.minX), abs(point.x - frame.maxX)) <= tolerance
            ? (point.x <= frame.midX ? .minX : .maxX) : nil
        guard horizontal != nil || vertical != nil else { return }
        cropDrag = (horizontal, vertical, point, draft)
    }

    private func updateCropDrag(at point: CGPoint) {
        let image = imageViewRect
        if let bandStart {
            let end = min(1, max(0, (point.y - image.minY) / max(1, image.height)))
            model.cropDraft = CGRect(x: 0, y: min(bandStart, end), width: 1, height: abs(end - bandStart))
            needsDisplay = true
            return
        }
        guard let drag = cropDrag else { return }
        let minWidth = min(1, 4 / CGFloat(activeImage.width))
        let minHeight = min(1, 4 / CGFloat(activeImage.height))
        let dx = (point.x - drag.origin.x) / max(1, image.width)
        let dy = (point.y - drag.origin.y) / max(1, image.height)
        var (left, right, top, bottom) = (drag.rect.minX, drag.rect.maxX, drag.rect.minY, drag.rect.maxY)
        if drag.horizontal == .minX { left = max(0, min(right - minWidth, left + dx)) }
        if drag.horizontal == .maxX { right = min(1, max(left + minWidth, right + dx)) }
        if drag.vertical == .minY { top = max(0, min(bottom - minHeight, top + dy)) }
        if drag.vertical == .maxY { bottom = min(1, max(top + minHeight, bottom + dy)) }
        model.cropDraft = CGRect(x: left, y: top, width: right - left, height: bottom - top)
        needsDisplay = true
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
    }

    private func beginPan(with event: NSEvent) {
        guard let clip = enclosingScrollView?.contentView else { return }
        isPanning = true
        panStartScreen = NSEvent.mouseLocation
        panStartClipOrigin = clip.bounds.origin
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
        if isSpaceHeld {
            beginPan(with: event)
            return
        }
        if model.showOriginalPreview { return }

        let pt = convert(event.locationInWindow, from: nil)
        if finishText(commit: true) { return }
        if let draft = model.cropDraft {
            beginCropDrag(at: pt, draft: draft)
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

        // First: check control handles on the currently selected layer (in ANY tool!)
        if let selID = model.selectedLayerID,
           let selected = model.document.state.layers.first(where: { $0.id == selID }),
           let handle = selected.hitTestHandle(px, tolerance: hitTolerance) {
            movingLayerOrig = selected
            resizingLayerHandle = handle
            dragStart = px
            needsDisplay = true
            return
        }

        let hitLayer = model.document.topmostLayer(at: px, tolerance: hitTolerance)

        // Double-click any existing text / callout layer to re-edit in place in ANY tool!
        if event.clickCount == 2, let hitLayer, isEditableTextLayer(hitLayer) {
            beginEditingExistingTextLayer(hitLayer)
            return
        }

        // Direct layer drag without switching tools when holding Option (⌥) or clicking the selected layer.
        let wantsDirectLayerDrag = model.tool == .move
            || event.modifierFlags.contains(.option)
            || (hitLayer != nil && hitLayer?.id == model.selectedLayerID)

        if wantsDirectLayerDrag, let hitLayer {
            model.selectedLayerID = hitLayer.id
            model.color = hitLayer.color
            movingLayerOrig = hitLayer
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
            updateCropDrag(at: convert(event.locationInWindow, from: nil))
            return
        }
        guard let start = dragStart else { return }
        let pt = convert(event.locationInWindow, from: nil)
        let end = toSourcePixel(pt)

        if let orig = movingLayerOrig {
            if let handle = resizingLayerHandle {
                let updated = orig.resized(handle: handle, to: end, shiftSnap: event.modifierFlags.contains(.shift))
                model.document.updateLayer(updated)
            } else {
                let moved = orig.translated(dx: end.x - start.x, dy: end.y - start.y)
                model.document.updateLayer(moved)
            }
            syncWithModel()
            return
        }

        let shiftHeld = event.modifierFlags.contains(.shift)
        let rect: CGRect = {
            if shiftHeld && (model.tool == .rectangle || model.tool == .ellipse) {
                let dx = end.x - start.x
                let dy = end.y - start.y
                let side = max(abs(dx), abs(dy))
                let target = CGPoint(x: start.x + (dx >= 0 ? side : -side), y: start.y + (dy >= 0 ? side : -side))
                return CGRect(spanning: start, target)
            }
            return CGRect(spanning: start, end)
        }()
        let snappedEnd: CGPoint = {
            guard shiftHeld && (model.tool == .line || model.tool == .arrow) else { return end }
            let dx = end.x - start.x
            let dy = end.y - start.y
            let dist = hypot(dx, dy)
            let angle = (atan2(dy, dx) / (.pi / 4)).rounded() * (.pi / 4)
            return CGPoint(x: start.x + cos(angle) * dist, y: start.y + sin(angle) * dist)
        }()
        let sw = model.stroke.points * model.document.sourceScale
        let shape: AnnotationLayer.Shape?
        switch model.tool {
        case .arrow: shape = hypot(snappedEnd.x - start.x, snappedEnd.y - start.y) >= 6 ? .arrow(start: start, tip: snappedEnd) : nil
        case .line: shape = hypot(snappedEnd.x - start.x, snappedEnd.y - start.y) >= 6 ? .line(start: start, end: snappedEnd) : nil
        case .rectangle: shape = rect.width >= 4 && rect.height >= 4 ? .rectangle(rect) : nil
        case .ellipse: shape = rect.width >= 4 && rect.height >= 4 ? .ellipse(rect) : nil
        case .spotlight: shape = rect.width >= 8 && rect.height >= 8 ? .spotlight(rect) : nil
        case .loupe:
            let radius = hypot(end.x - start.x, end.y - start.y)
            shape = radius >= 18 * model.document.sourceScale
                ? .loupe(center: start, radius: radius, magnification: 2.0) : nil
        case .solidRedact: shape = rect.width >= 4 && rect.height >= 4 ? .solidRedact(rect) : nil
        case .blur: shape = rect.width >= 4 && rect.height >= 4 ? .blur(rect: rect, radius: max(10, 9 * model.document.sourceScale)) : nil
        case .mosaic: shape = rect.width >= 4 && rect.height >= 4 ? .mosaic(rect: rect, blockSize: max(12, 11 * model.document.sourceScale)) : nil
        case .brush:
            dragPoints.append(end)
            shape = dragPoints.count >= 2 ? .brush(dragPoints) : nil
        case .highlighter:
            dragPoints.append(end)
            shape = dragPoints.count >= 2 ? .highlighter(dragPoints) : nil
        default:
            shape = nil
        }
        previewLayer = shape.map { AnnotationLayer(shape: $0, color: model.color, strokeWidth: sw) }
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        if isPanning {
            endPan()
            return
        }
        if model.isCropping {
            updateCropDrag(at: convert(event.locationInWindow, from: nil))
            cropDrag = nil
            bandStart = nil
            return
        }
        if let previewLayer {
            model.document.appendLayer(previewLayer)
            self.previewLayer = nil
            syncWithModel()
        }
        dragStart = nil
        dragPoints.removeAll()
        movingLayerOrig = nil
        resizingLayerHandle = nil
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 49 && textField == nil { // Space to pan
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
        if textField == nil, [123, 124, 125, 126].contains(event.keyCode),
           let selID = model.selectedLayerID,
           let layer = model.document.state.layers.first(where: { $0.id == selID }) {
            let step: CGFloat = (event.modifierFlags.contains(.shift) ? 10 : 1) * model.document.sourceScale
            let dx: CGFloat = event.keyCode == 123 ? -step : event.keyCode == 124 ? step : 0
            let dy: CGFloat = event.keyCode == 126 ? -step : event.keyCode == 125 ? step : 0
            model.document.updateLayer(layer.translated(dx: dx, dy: dy))
            syncWithModel()
            return
        }
        super.keyDown(with: event)
    }

    override func keyUp(with event: NSEvent) {
        if event.keyCode == 49 {
            isSpaceHeld = false
            if !isPanning { NSCursor.arrow.set() }
            return
        }
        super.keyUp(with: event)
    }

    private func isEditableTextLayer(_ layer: AnnotationLayer) -> Bool {
        switch layer.shape {
        case .text, .callout: return true
        default: return false
        }
    }

    private func beginEditingExistingTextLayer(_ layer: AnnotationLayer) {
        let initialText: String
        let origin: CGPoint
        let fontSize: CGFloat
        let isCallout: Bool
        switch layer.shape {
        case .text(let content, let o, let fs):
            initialText = content; origin = o; fontSize = fs; isCallout = false
        case .callout(let content, let o, let fs):
            initialText = content; origin = o; fontSize = fs; isCallout = true
        default:
            return
        }
        model.selectedLayerID = layer.id
        model.color = layer.color
        editingTextLayerID = layer.id
        editingTextLayerIsCallout = isCallout
        editingTextLayerFontSize = fontSize
        editingTextLayerColor = layer.color
        let viewOrigin = toViewRect(CGRect(origin: origin, size: .zero)).origin
        presentTextField(
            at: viewOrigin,
            pixelOrigin: origin,
            initialText: initialText,
            isCallout: isCallout,
            color: layer.color,
            pixelFontSize: fontSize
        )
    }

    private func beginText(at viewPt: CGPoint, pixelOrigin: CGPoint) {
        editingTextLayerID = nil
        editingTextLayerIsCallout = model.tool == .callout
        editingTextLayerFontSize = nil
        editingTextLayerColor = nil
        presentTextField(
            at: viewPt,
            pixelOrigin: pixelOrigin,
            initialText: "",
            isCallout: model.tool == .callout,
            color: model.color,
            pixelFontSize: model.fontSize.points * model.document.sourceScale
        )
    }

    private func presentTextField(
        at viewPt: CGPoint,
        pixelOrigin: CGPoint,
        initialText: String,
        isCallout: Bool,
        color: AnnotationColor,
        pixelFontSize: CGFloat
    ) {
        let viewFont = max(12, pixelFontSize * scaleToView)
        let field = NSTextField(frame: CGRect(x: viewPt.x, y: viewPt.y, width: 260, height: max(26, viewFont * 1.45)))
        field.stringValue = initialText
        field.placeholderString = isCallout
            ? L10n.t("输入批注标签，回车添加", "Enter callout text, Return to add")
            : L10n.t("输入文字，回车添加", "Enter text, Return to add")
        field.font = .systemFont(ofSize: viewFont, weight: .semibold)
        if isCallout {
            field.textColor = (color == .white || color == .yellow) ? .black : .white
            field.backgroundColor = color.nsColor
        } else {
            field.textColor = color.nsColor
            field.backgroundColor = NSColor.black.withAlphaComponent(0.35)
        }
        field.drawsBackground = true
        field.isBezeled = false
        field.delegate = self
        textField = field
        textPixelOrigin = pixelOrigin
        addSubview(field)
        window?.makeFirstResponder(field)
        field.currentEditor()?.selectAll(nil)
    }

    @discardableResult
    private func finishText(commit: Bool) -> Bool {
        guard let field = textField, let origin = textPixelOrigin else { return false }
        let value = (field.currentEditor()?.string ?? field.stringValue).trimmingCharacters(in: .whitespacesAndNewlines)
        let existingID = editingTextLayerID
        let isCallout = editingTextLayerIsCallout
        let preservedFont = editingTextLayerFontSize ?? (model.fontSize.points * model.document.sourceScale)
        let preservedColor = editingTextLayerColor ?? model.color
        textField = nil
        textPixelOrigin = nil
        editingTextLayerID = nil
        editingTextLayerFontSize = nil
        editingTextLayerColor = nil
        window?.makeFirstResponder(self)
        field.removeFromSuperview()
        if commit {
            if let existingID {
                if value.isEmpty {
                    model.document.removeLayer(id: existingID)
                    model.selectedLayerID = nil
                } else if var existing = model.document.state.layers.first(where: { $0.id == existingID }) {
                    existing.shape = isCallout
                        ? .callout(content: value, origin: origin, fontSize: preservedFont)
                        : .text(content: value, origin: origin, fontSize: preservedFont)
                    existing.color = preservedColor
                    model.document.updateLayer(existing)
                }
                syncWithModel()
            } else if !value.isEmpty {
                let shape: AnnotationLayer.Shape = isCallout
                    ? .callout(content: value, origin: origin, fontSize: preservedFont)
                    : .text(content: value, origin: origin, fontSize: preservedFont)
                let layer = AnnotationLayer(
                    shape: shape,
                    color: model.color,
                    strokeWidth: model.stroke.points * model.document.sourceScale
                )
                model.document.appendLayer(layer)
                syncWithModel()
            }
        }
        return true
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        if selector == #selector(insertNewline(_:)) { return finishText(commit: true) }
        if selector == #selector(cancelOperation(_:)) { return finishText(commit: false) }
        return false
    }
}
