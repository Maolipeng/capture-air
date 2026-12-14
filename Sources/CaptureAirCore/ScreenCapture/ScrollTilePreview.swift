import AppKit
import SwiftUI

package struct ScrollTilePreview: View {
    let tiles: [ScrollPreviewTile]
    let latestEdge: ScrollCaptureEdge
    let followsLatest: Bool
    let onManualScroll: () -> Void

    package init(tiles: [ScrollPreviewTile], latestEdge: ScrollCaptureEdge,
                 followsLatest: Bool, onManualScroll: @escaping () -> Void) {
        self.tiles = tiles
        self.latestEdge = latestEdge
        self.followsLatest = followsLatest
        self.onManualScroll = onManualScroll
    }

    package var body: some View {
        ScrollPreviewViewport(tiles: tiles, latestEdge: latestEdge, followsLatest: followsLatest,
                              onManualScroll: onManualScroll)
    }
}

private struct ScrollPreviewViewport: NSViewRepresentable {
    let tiles: [ScrollPreviewTile]
    let latestEdge: ScrollCaptureEdge
    let followsLatest: Bool
    let onManualScroll: () -> Void

    func makeNSView(context: Context) -> PreviewScrollView {
        PreviewScrollView()
    }

    func updateNSView(_ view: PreviewScrollView, context: Context) {
        view.onManualScroll = onManualScroll
        view.update(tiles: tiles, latestEdge: latestEdge, followsLatest: followsLatest)
    }
}

private final class PreviewScrollView: NSScrollView {
    private let canvas = PreviewDocumentView()
    private var tiles: [ScrollPreviewTile] = []
    private var latestEdge: ScrollCaptureEdge = .bottom
    private var followsLatest = true
    private var updateScheduled = false
    private var lastViewportSize = CGSize.zero
    var onManualScroll: (() -> Void)?

    init() {
        super.init(frame: .zero)
        documentView = canvas
        drawsBackground = false
        hasVerticalScroller = true
        autohidesScrollers = true
        scrollerStyle = .overlay
        verticalScrollElasticity = .none
        setAccessibilityLabel(L10n.t("滚动长截图预览", "Scrolling Capture Preview"))
    }

    required init?(coder: NSCoder) { nil }

    func update(tiles newTiles: [ScrollPreviewTile], latestEdge: ScrollCaptureEdge, followsLatest: Bool) {
        let sameTiles = newTiles.count == tiles.count && zip(newTiles, tiles).allSatisfy {
            $0.id == $1.id && $0.image === $1.image
        }
        guard !sameTiles || followsLatest != self.followsLatest || latestEdge != self.latestEdge else { return }
        tiles = newTiles
        self.latestEdge = latestEdge
        self.followsLatest = followsLatest
        scheduleUpdate()
    }

    override func layout() {
        super.layout()
        if lastViewportSize != contentView.bounds.size {
            scheduleUpdate()
        }
    }

    override func scrollWheel(with event: NSEvent) {
        if followsLatest, event.scrollingDeltaY != 0 {
            followsLatest = false
            onManualScroll?()
        }
        super.scrollWheel(with: event)
    }

    private func scheduleUpdate() {
        guard !updateScheduled else { return }
        updateScheduled = true
        // Apply the most recent preview outside the hosting view's layout pass.
        DispatchQueue.main.async { [weak self] in self?.applyUpdate() }
    }

    private func applyUpdate() {
        updateScheduled = false
        let viewport = contentView.bounds.size
        lastViewportSize = viewport
        guard viewport.width > 8, viewport.height > 0 else { return }
        let oldOrigin = contentView.bounds.origin
        let anchor = followsLatest ? nil : canvas.anchor(at: oldOrigin.y)
        canvas.update(tiles: tiles, width: viewport.width, latestEdge: latestEdge)
        let bottom = max(0, canvas.bounds.height - viewport.height)
        let targetY = followsLatest ? (latestEdge == .top ? 0 : bottom)
            : min(anchor.flatMap { canvas.position(for: $0) } ?? oldOrigin.y, bottom)
        let target = contentView.constrainBoundsRect(CGRect(origin: CGPoint(x: 0, y: targetY), size: viewport))
        if target.origin != contentView.bounds.origin {
            contentView.scroll(to: target.origin)
            reflectScrolledClipView(contentView)
        }
    }
}

private final class PreviewDocumentView: NSView {
    private var slices: [(tile: ScrollPreviewTile, rect: CGRect)] = []
    private var latestEdge: ScrollCaptureEdge = .bottom
    override var isFlipped: Bool { true }

    func anchor(at y: CGFloat) -> (id: URL, offset: CGFloat)? {
        guard let slice = slices.first(where: { $0.rect.minY <= y && y < $0.rect.maxY }) else { return nil }
        return (slice.tile.id, y - slice.rect.minY)
    }

    func position(for anchor: (id: URL, offset: CGFloat)) -> CGFloat? {
        guard let slice = slices.first(where: { $0.tile.id == anchor.id }) else { return nil }
        return slice.rect.minY + min(anchor.offset, slice.rect.height - 1)
    }

    func update(tiles: [ScrollPreviewTile], width: CGFloat, latestEdge: ScrollCaptureEdge) {
        self.latestEdge = latestEdge
        let imageWidth = width - 8
        var y = CGFloat.zero
        slices = tiles.map { tile in
            let height = (imageWidth * CGFloat(tile.image.height) / CGFloat(tile.image.width)).rounded()
            let rect = CGRect(x: 4, y: y, width: imageWidth, height: max(1, height))
            y = rect.maxY
            return (tile, rect)
        }
        let size = CGSize(width: width, height: y)
        if frame.size != size { setFrameSize(size) }
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        for slice in slices where slice.rect.intersects(dirtyRect) {
            NSImage(cgImage: slice.tile.image, size: slice.rect.size).draw(
                in: slice.rect, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil
            )
        }
        let latest = latestEdge == .top ? slices.first : slices.last
        if slices.count > 1, let latest, latest.rect.intersects(dirtyRect) {
            NSColor.systemCyan.setFill()
            let y = latestEdge == .top ? latest.rect.maxY - 2 : latest.rect.minY
            CGRect(x: latest.rect.minX, y: y, width: latest.rect.width, height: 2).fill()
        }
    }
}
