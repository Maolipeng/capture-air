import AppKit
import CaptureAirCore
import SwiftUI

struct ScrollCapturePreview: View {
    let progress: ScrollProgress
    @Binding var showSeam: Bool
    var previewHeight: CGFloat = 232
    var onClose: (() -> Void)?
    let setSeam: (Int, ScrollSeamPreview.ID) -> Void
    let isFinishing: Bool
    @State private var followsLatest = true

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 4) {
                if onClose != nil { AirPanelDragGrip(height: 20) }
                Text(showSeam ? L10n.t("最近接缝", "Latest Seam") : L10n.t("实时预览", "Live Preview"))
                    .font(AirType.caption)
                    .foregroundStyle(progress.phase == .overlapLost ? AirTheme.adaptiveAmber : .secondary)
                    .lineLimit(1)
                    .help(progress.status)
                Spacer(minLength: 4)
                if !followsLatest && !showSeam {
                        AirIconButton(icon: progress.latestEdge == .top ? "arrow.up.to.line" : "arrow.down.to.line",
                                      title: L10n.t("回到最新", "Jump to Latest"),
                                      size: CGSize(width: 20, height: 20)) { followsLatest = true }
                }
                if progress.seamRange != nil {
                    Button(showSeam ? L10n.t("长图", "Full") : L10n.t("接缝", "Seam")) { showSeam.toggle() }
                        .controlSize(.mini)
                }
                if let onClose {
                    AirIconButton(icon: "xmark", title: L10n.t("隐藏预览", "Hide Preview"),
                                  size: CGSize(width: 20, height: 20), action: onClose)
                }
            }
            .frame(height: 20)

            Group {
                if showSeam {
                    if let preview = progress.seamPreview, let row = progress.seam, let range = progress.seamRange {
                        ScrollSeamGuide(preview: preview, row: row, range: range, enabled: !isFinishing) {
                            setSeam($0, preview.id)
                        }
                        .id(preview.id)
                    } else {
                        placeholder(L10n.t("正在读取最近接缝…", "Loading the latest seam…"))
                    }
                } else if progress.previewTiles.isEmpty {
                    placeholder(L10n.t("首帧就绪后显示长图预览", "Preview begins with the first captured frame"))
                } else {
                    ScrollPreviewViewport(tiles: progress.previewTiles, latestEdge: progress.latestEdge, followsLatest: followsLatest) {
                        followsLatest = false
                    }
                }
            }
            .frame(height: previewHeight)
            .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 8))
            .clipShape(RoundedRectangle(cornerRadius: 8))
            .overlay {
                RoundedRectangle(cornerRadius: 8)
                    .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
                    .allowsHitTesting(false)
            }
        }
        .onChange(of: progress.seamRange == nil) { _, noSeam in
            if noSeam { showSeam = false }
        }
    }

    private func placeholder(_ message: String) -> some View {
        Text(message)
            .font(AirType.caption)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct ScrollSeamGuide: View {
    let preview: ScrollSeamPreview
    let row: Int
    let range: ClosedRange<Int>
    let enabled: Bool
    let commit: (Int) -> Void

    @Environment(\.colorScheme) private var scheme
    @State private var draft: Int?
    @State private var dragging = false

    var body: some View {
        GeometryReader { geometry in
            let fit = min(geometry.size.width / CGFloat(preview.image.width),
                          geometry.size.height / CGFloat(preview.image.height))
            let width = CGFloat(preview.image.width) * fit
            let height = CGFloat(preview.image.height) * fit
            let rows = max(1, preview.endRow - preview.startRow)
            let guideY = height * CGFloat((draft ?? row) - preview.startRow) / CGFloat(rows)

            ZStack(alignment: .topLeading) {
                Image(decorative: preview.image, scale: 1)
                    .resizable()
                    .frame(width: width, height: height)
                Rectangle()
                    .fill(.black.opacity(0.6))
                    .frame(height: 3)
                    .offset(y: guideY - 1.5)
                Rectangle()
                    .fill(AirTheme.iceAction)
                    .frame(height: 1)
                    .offset(y: guideY - 0.5)
                Image(systemName: "arrow.up.and.down")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(AirTheme.floatingInk(scheme))
                    .frame(width: 24, height: 22)
                    .airGlassSurface(in: Capsule(), variant: .regular, includeBehindWindowBacking: false,
                                     shadowRadius: 4, shadowY: 1)
                    .position(x: width / 2, y: min(max(guideY, 11), height - 11))

                if enabled && range.lowerBound < range.upperBound && height > 0 {
                    AirDragSurface(onMove: { origin, point in
                        dragging = true
                        let originalY = height * CGFloat(row - preview.startRow) / CGFloat(rows)
                        let y = abs(origin.y - originalY) <= 12 ? originalY + point.y - origin.y : point.y
                        let normalized = min(max(y / height, 0), 1)
                        let target = preview.startRow + Int((CGFloat(rows) * normalized).rounded())
                        draft = min(range.upperBound, max(range.lowerBound, target))
                    }, onEnd: {
                        dragging = false
                        if let draft, draft != row {
                            commit(draft)
                        } else {
                            draft = nil
                        }
                    })
                    .accessibilityHidden(true)
                }
            }
            .frame(width: width, height: height)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .help(L10n.t("上下拖动接缝线，松开后应用", "Drag the seam line and release to apply"))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(L10n.t("最近拼接接缝", "Latest Stitch Seam"))
        .accessibilityValue("\(draft ?? row) px")
        .accessibilityAdjustableAction { direction in
            guard enabled else { return }
            switch direction {
            case .increment: commit(min(range.upperBound, row + 4))
            case .decrement: commit(max(range.lowerBound, row - 4))
            @unknown default: break
            }
        }
        .onChange(of: row) { _, _ in
            if !dragging { draft = nil }
        }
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
