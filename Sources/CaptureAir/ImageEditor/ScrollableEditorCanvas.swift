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
