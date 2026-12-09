import AppKit
import CaptureAirCore
import SwiftUI

@MainActor
final class QuickOverlayDragFile {
    let url: URL
    private let ownsFile: Bool

    init(url: URL, ownsFile: Bool = false) {
        self.url = url
        self.ownsFile = ownsFile
    }

    func keepAvailableAfterDrop() {
        guard ownsFile else { return }
        // A receiving app can read the file URL asynchronously after accepting the drop.
        DispatchQueue.main.asyncAfter(deadline: .now() + 120) {
            withExtendedLifetime(self) {}
        }
    }

    deinit {
        if ownsFile { try? FileManager.default.removeItem(at: url) }
    }
}

/// AppKit NSDraggingSource thumbnail enabling direct file drag into browsers, IM, Finder, or Terminal.
struct DraggableThumbnailView: NSViewRepresentable {
    let image: CGImage
    let dragFile: QuickOverlayDragFile
    let onPreview: () -> Void
    let onDragDelivered: () -> Void

    func makeNSView(context: Context) -> DraggableImageNSView {
        DraggableImageNSView(image: image, dragFile: dragFile, onPreview: onPreview, onDragDelivered: onDragDelivered)
    }

    func updateNSView(_ nsView: DraggableImageNSView, context: Context) {
        nsView.update(image: image, dragFile: dragFile, onPreview: onPreview, onDragDelivered: onDragDelivered)
    }
}

@MainActor
final class DraggableImageNSView: NSView, NSDraggingSource {
    private var cgImage: CGImage
    private var dragFile: QuickOverlayDragFile
    private var onPreview: () -> Void
    private var onDragDelivered: () -> Void
    private var dragStart: CGPoint?
    private var activeDrag: (file: QuickOverlayDragFile, onDelivered: () -> Void)?

    init(image: CGImage, dragFile: QuickOverlayDragFile, onPreview: @escaping () -> Void, onDragDelivered: @escaping () -> Void) {
        self.cgImage = image
        self.dragFile = dragFile
        self.onPreview = onPreview
        self.onDragDelivered = onDragDelivered
        super.init(frame: .zero)
        toolTip = L10n.t("拖动发送，点选后按空格预览", "Drag to send, or click and press Space to preview")
    }

    required init?(coder: NSCoder) { nil }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var acceptsFirstResponder: Bool { true }

    func update(image: CGImage, dragFile: QuickOverlayDragFile, onPreview: @escaping () -> Void, onDragDelivered: @escaping () -> Void) {
        self.cgImage = image
        self.dragFile = dragFile
        self.onPreview = onPreview
        self.onDragDelivered = onDragDelivered
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.black.withAlphaComponent(0.14).setFill()
        bounds.fill()
        let imgW = CGFloat(cgImage.width)
        let imgH = CGFloat(cgImage.height)
        let fit = min(bounds.width / max(1, imgW), bounds.height / max(1, imgH))
        let drawW = imgW * fit
        let drawH = imgH * fit
        let rect = CGRect(x: bounds.midX - drawW / 2, y: bounds.midY - drawH / 2, width: drawW, height: drawH)
        NSImage(cgImage: cgImage, size: rect.size).draw(in: rect)
    }

    override func mouseDown(with event: NSEvent) {
        dragStart = convert(event.locationInWindow, from: nil)
    }

    override func mouseUp(with event: NSEvent) {
        guard dragStart != nil else { return }
        dragStart = nil
        window?.makeKey()
        window?.makeFirstResponder(self)
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 49, event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty {
            onPreview()
        } else {
            super.keyDown(with: event)
        }
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start = dragStart else { return }
        let current = convert(event.locationInWindow, from: nil)
        guard hypot(current.x - start.x, current.y - start.y) >= 4 else { return }
        dragStart = nil

        activeDrag = (dragFile, onDragDelivered)
        let draggingItem = NSDraggingItem(pasteboardWriter: dragFile.url as NSURL)
        let preview = NSImage(cgImage: cgImage, size: bounds.size)
        draggingItem.setDraggingFrame(bounds, contents: preview)
        beginDraggingSession(with: [draggingItem], event: event, source: self)
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        .copy
    }

    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        let completedDrag = activeDrag
        activeDrag = nil
        guard !operation.isEmpty, let completedDrag else { return }
        completedDrag.file.keepAvailableAfterDrop()
        completedDrag.onDelivered()
    }
}
