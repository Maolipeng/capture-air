import AppKit
import CaptureAirCore
import SwiftUI

struct OCRImagePreview: NSViewRepresentable {
    let image: CGImage
    let blocks: [RecognizedTextBlock]
    let selectedID: UUID?
    let onSelect: (RecognizedTextBlock) -> Void

    func makeNSView(context: Context) -> PreviewScrollView { PreviewScrollView() }

    func updateNSView(_ view: PreviewScrollView, context: Context) {
        view.update(image: image, blocks: blocks, selectedID: selectedID, onSelect: onSelect)
    }

    final class PreviewScrollView: NSScrollView {
        private let preview = ImageView()
        private var pendingSelectionScroll = false

        init() {
            super.init(frame: .zero)
            drawsBackground = false
            hasVerticalScroller = true
            autohidesScrollers = true
            scrollerStyle = .overlay
            documentView = preview
        }

        required init?(coder: NSCoder) { nil }

        func update(image: CGImage, blocks: [RecognizedTextBlock], selectedID: UUID?,
                    onSelect: @escaping (RecognizedTextBlock) -> Void) {
            let newImage = preview.source !== image
            let selectionChanged = preview.selectedID != selectedID
            if newImage {
                preview.source = image
                preview.image = NSImage(cgImage: image, size: NSSize(width: image.width, height: image.height))
            }
            if newImage || preview.blocks != blocks || selectionChanged {
                preview.blocks = blocks
                preview.selectedID = selectedID
                preview.needsDisplay = true
            }
            preview.onSelect = onSelect
            if newImage { contentView.scroll(to: .zero) }
            if selectionChanged || newImage {
                pendingSelectionScroll = selectedID != nil
            }
            needsLayout = true
        }

        override func layout() {
            super.layout()
            guard let image = preview.source, contentSize.width > 0, contentSize.height > 0 else { return }
            let width = min(CGFloat(image.width), contentSize.width)
            let height = CGFloat(image.height) * width / CGFloat(image.width)
            let visibleHeight = contentSize.height
            let previousWidth = preview.bounds.width
            let previousOffset = contentView.bounds.minY
            preview.imageRect = CGRect(x: (contentSize.width - width) / 2, y: max(0, (visibleHeight - height) / 2),
                                       width: width, height: height)
            preview.setFrameSize(CGSize(width: contentSize.width, height: max(visibleHeight, height)))

            if pendingSelectionScroll, let selected = preview.blocks.first(where: { $0.id == preview.selectedID }) {
                let anchor = preview.rect(for: selected).midY
                scroll(to: anchor - visibleHeight / 2)
                pendingSelectionScroll = false
            } else if previousWidth > 0, previousWidth != contentSize.width {
                scroll(to: previousOffset * contentSize.width / previousWidth)
            }
        }

        private func scroll(to offset: CGFloat) {
            let maxOffset = max(0, preview.bounds.height - contentSize.height)
            contentView.scroll(to: CGPoint(x: 0, y: min(max(0, offset), maxOffset)))
            reflectScrolledClipView(contentView)
        }
    }

    private final class ImageView: NSView {
        var source: CGImage?
        var image: NSImage?
        var imageRect = CGRect.zero
        var blocks: [RecognizedTextBlock] = []
        var selectedID: UUID?
        var onSelect: ((RecognizedTextBlock) -> Void)?

        override var isFlipped: Bool { true }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        override func draw(_ dirtyRect: NSRect) {
            image?.draw(in: imageRect, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true,
                        hints: [.interpolation: NSImageInterpolation.high])
            for block in blocks {
                let bounds = rect(for: block).insetBy(dx: -2, dy: -2)
                guard bounds.intersects(dirtyRect) else { continue }
                let selected = block.id == selectedID
                let path = NSBezierPath(roundedRect: bounds, xRadius: 3, yRadius: 3)
                if selected {
                    NSColor.systemTeal.withAlphaComponent(0.21).setFill()
                    path.fill()
                }
                NSColor.black.withAlphaComponent(selected ? 0.7 : 0.38).setStroke()
                path.lineWidth = selected ? 3.5 : 1.8
                path.stroke()
                (selected ? NSColor(srgbRed: 0.79, green: 0.94, blue: 0.98, alpha: 1) : NSColor.white.withAlphaComponent(0.62)).setStroke()
                path.lineWidth = selected ? 1.7 : 0.8
                path.stroke()
            }
        }

        override func mouseDown(with event: NSEvent) {
            let position = convert(event.locationInWindow, from: nil)
            let hit = blocks.first { rect(for: $0).contains(position) }
                ?? blocks.first { rect(for: $0).insetBy(dx: -4, dy: -4).contains(position) }
            if let hit { onSelect?(hit) }
        }

        func rect(for block: RecognizedTextBlock) -> CGRect {
            guard let source else { return .zero }
            let scale = imageRect.width / CGFloat(source.width)
            return block.rect.applying(CGAffineTransform(scaleX: scale, y: scale))
                .offsetBy(dx: imageRect.minX, dy: imageRect.minY)
        }
    }
}

struct OCRBlockList: View {
    let blocks: [RecognizedTextBlock]
    @Binding var selectedID: UUID?
    let monospaced: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 2) {
                    ForEach(blocks) { block in
                        let selected = selectedID == block.id
                        Button {
                            selectedID = block.id
                        } label: {
                            Text(block.text)
                                .font(monospaced ? .system(.body, design: .monospaced) : AirType.body)
                                .multilineTextAlignment(.leading)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 5)
                                .airSelectionLens(active: selected, in: RoundedRectangle(cornerRadius: 6),
                                                  scheme: scheme, fallback: AirTheme.trayFill(scheme))
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(selected ? .isSelected : [])
                        .id(block.id)
                    }
                }
                .padding(5)
            }
            .onChange(of: selectedID, initial: true) { _, id in
                guard let id else { return }
                withAnimation(reduceMotion ? nil : AirTheme.gentleEase) { proxy.scrollTo(id, anchor: .center) }
            }
        }
    }
}
