import AppKit
import CaptureAirCore

struct CaptureAreaSelection {
    private let screenFrame: CGRect
    private let captureBounds: CGRect
    private let windowEdges: [CGRect]
    private let localWindowEdges: [CGRect]
    private var globalStart: CGPoint?
    private var globalRect: CGRect?

    init(screenFrame: CGRect, captureBounds: CGRect, windowEdges: [CGRect], localWindowEdges: [CGRect]) {
        self.screenFrame = screenFrame
        self.captureBounds = captureBounds
        self.windowEdges = windowEdges
        self.localWindowEdges = localWindowEdges
    }

    mutating func begin(at point: CGPoint, allowsCrossScreen: Bool) {
        globalStart = allowsCrossScreen ? screenPoint(point) : nil
    }

    mutating func update(
        from start: CGPoint, to pointer: CGPoint, within bounds: CGRect,
        aspect: CGFloat?, snap: Bool, allowsCrossScreen: Bool
    ) -> (local: CGRect, global: CGRect?) {
        let bounded = bounds.clampedPoint(pointer)
        let snapping = snap && hypot(pointer.x - start.x, pointer.y - start.y) >= 3
        if allowsCrossScreen, let globalStart {
            let globalPointer = screenPoint(pointer)
            let end = snapping
                ? CaptureSelectionGeometry.snappedEndpoint(globalPointer, edges: windowEdges) : globalPointer
            let global = CaptureSelectionGeometry.draggedRect(from: globalStart, to: end, in: captureBounds, aspect: aspect)
            globalRect = global
            let local = visiblePart(of: global)
                ?? CaptureSelectionGeometry.draggedRect(from: start, to: bounded, in: bounds, aspect: aspect)
            return (local, global)
        }
        let end = snapping ? CaptureSelectionGeometry.snappedEndpoint(bounded, edges: localWindowEdges) : bounded
        return (CaptureSelectionGeometry.draggedRect(from: start, to: end, in: bounds, aspect: aspect), nil)
    }

    mutating func end() -> CGRect? {
        defer {
            globalRect = nil
            globalStart = nil
        }
        return globalRect
    }

    func visiblePart(of global: CGRect) -> CGRect? {
        let inter = screenFrame.intersection(global.standardized)
        guard !inter.isNull, inter.width >= 1, inter.height >= 1 else { return nil }
        return CGRect(
            x: inter.minX - screenFrame.minX, y: screenFrame.maxY - inter.maxY,
            width: inter.width, height: inter.height
        )
    }

    private func screenPoint(_ point: CGPoint) -> CGPoint {
        CGPoint(x: screenFrame.minX + point.x, y: screenFrame.maxY - point.y)
    }
}
