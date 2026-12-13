import AppKit
import SwiftUI

/// Continues delivering pointer positions when a drag leaves the bounds of a floating preview or track.
struct AirDragSurface: NSViewRepresentable {
    let onMove: (CGPoint, CGPoint) -> Void
    let onEnd: () -> Void

    func makeNSView(context: Context) -> TrackView { TrackView() }

    func updateNSView(_ view: TrackView, context: Context) {
        view.onMove = onMove
        view.onEnd = onEnd
    }

    final class TrackView: NSView {
        var onMove: ((CGPoint, CGPoint) -> Void)?
        var onEnd: (() -> Void)?
        private var origin: CGPoint?

        override var isFlipped: Bool { true }

        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        override func mouseDown(with event: NSEvent) {
            let position = convert(event.locationInWindow, from: nil)
            origin = position
            onMove?(position, position)
        }

        override func mouseDragged(with event: NSEvent) {
            guard let origin else { return }
            onMove?(origin, convert(event.locationInWindow, from: nil))
        }

        override func mouseUp(with event: NSEvent) {
            mouseDragged(with: event)
            origin = nil
            onEnd?()
        }
    }
}
