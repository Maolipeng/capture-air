import AppKit
import CoreGraphics

public enum CollageLayout: String, CaseIterable, Sendable, Identifiable {
    case horizontal
    case vertical
    case grid2x2

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .horizontal: L10n.t("横向对比", "Horizontal")
        case .vertical: L10n.t("纵向拼接", "Vertical")
        case .grid2x2: L10n.t("2×2 网格", "2×2 Grid")
        }
    }
}

public struct CollageItem: @unchecked Sendable {
    public let image: CGImage
    public var label: String

    public init(image: CGImage, label: String = "") {
        self.image = image
        self.label = label
    }
}

public struct CollageOptions: Sendable, Equatable {
    public var layout: CollageLayout
    public var spacing: CGFloat
    public var padding: CGFloat
    public var cornerRadius: CGFloat
    public var background: BackgroundPreset

    public init(
        layout: CollageLayout = .horizontal,
        spacing: CGFloat = 24,
        padding: CGFloat = 32,
        cornerRadius: CGFloat = 12,
        background: BackgroundPreset = .slate
    ) {
        self.layout = layout
        self.spacing = spacing
        self.padding = padding
        self.cornerRadius = cornerRadius
        self.background = background
    }
}

public enum ImageCollage {
    /// Stitches 2–4 images into a clean comparison collage with optional captions.
    @MainActor
    public static func render(items: [CollageItem], options: CollageOptions) throws -> CGImage {
        let clamped = Array(items.prefix(4))
        guard clamped.count >= 2 else { throw CaptureError.unableToRender }

        let hasLabels = clamped.contains { !$0.label.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        let labelHeight: CGFloat = hasLabels ? 42 : 0
        let pad = options.padding
        let gap = options.spacing
        let cs = ImageDocument.compatibleColorSpace(for: clamped[0].image)

        let placements: [(item: CollageItem, rect: CGRect)]
        let canvasSize: CGSize

        switch options.layout {
        case .horizontal:
            let targetH = CGFloat(clamped.map { $0.image.height }.min() ?? 400)
            var x = pad
            var list: [(CollageItem, CGRect)] = []
            for item in clamped {
                let ratio = CGFloat(item.image.width) / max(1, CGFloat(item.image.height))
                let w = (targetH * ratio).rounded()
                list.append((item, CGRect(x: x, y: pad, width: w, height: targetH)))
                x += w + gap
            }
            placements = list
            canvasSize = CGSize(width: x - gap + pad, height: pad * 2 + targetH + labelHeight)

        case .vertical:
            let targetW = CGFloat(clamped.map { $0.image.width }.min() ?? 600)
            var y = pad
            var list: [(CollageItem, CGRect)] = []
            for item in clamped {
                let ratio = CGFloat(item.image.height) / max(1, CGFloat(item.image.width))
                let h = (targetW * ratio).rounded()
                list.append((item, CGRect(x: pad, y: y, width: targetW, height: h)))
                y += h + labelHeight + gap
            }
            placements = list
            canvasSize = CGSize(width: pad * 2 + targetW, height: y - gap + pad)

        case .grid2x2:
            let cols = 2
            let rows = (clamped.count + 1) / 2
            let cellW = CGFloat(clamped.map { $0.image.width }.min() ?? 480)
            let cellH = CGFloat(clamped.map { $0.image.height }.min() ?? 320)
            var list: [(CollageItem, CGRect)] = []
            for (idx, item) in clamped.enumerated() {
                let c = idx % cols
                let r = idx / cols
                let x = pad + CGFloat(c) * (cellW + gap)
                let y = pad + CGFloat(r) * (cellH + labelHeight + gap)
                list.append((item, CGRect(x: x, y: y, width: cellW, height: cellH)))
            }
            placements = list
            canvasSize = CGSize(
                width: pad * 2 + CGFloat(cols) * cellW + CGFloat(cols - 1) * gap,
                height: pad * 2 + CGFloat(rows) * (cellH + labelHeight) + CGFloat(rows - 1) * gap
            )
        }

        let outW = max(1, Int(canvasSize.width.rounded()))
        let outH = max(1, Int(canvasSize.height.rounded()))
        guard let ctx = ImageDocument.bitmap(width: outW, height: outH, colorSpace: cs) else {
            throw CaptureError.unableToRender
        }

        // Fill background (CGContext bottom-left origin).
        let fullRect = CGRect(x: 0, y: 0, width: outW, height: outH)
        let colors = options.background.gradientColors
        if colors.count == 1 {
            ctx.setFillColor(colors[0])
            ctx.fill(fullRect)
        } else if colors.count >= 2,
                  let grad = CGGradient(colorsSpace: cs, colors: colors as CFArray, locations: [0, 1]) {
            ctx.drawLinearGradient(grad, start: CGPoint(x: 0, y: CGFloat(outH)),
                                   end: CGPoint(x: CGFloat(outW), y: 0), options: [])
        }

        for (item, topLeftRect) in placements {
            // Convert top-left layout rect to CG bottom-left rect.
            let cgRect = CGRect(
                x: topLeftRect.minX,
                y: CGFloat(outH) - topLeftRect.maxY,
                width: topLeftRect.width,
                height: topLeftRect.height
            )

            ctx.saveGState()
            let clipPath = CGPath(roundedRect: cgRect, cornerWidth: options.cornerRadius, cornerHeight: options.cornerRadius, transform: nil)
            ctx.addPath(clipPath)
            ctx.clip()
            ctx.interpolationQuality = .high
            // Aspect-fit inside cell for grid mode so nothing stretches.
            let imgW = CGFloat(item.image.width)
            let imgH = CGFloat(item.image.height)
            let fit = min(cgRect.width / max(1, imgW), cgRect.height / max(1, imgH))
            let drawW = imgW * fit
            let drawH = imgH * fit
            let drawRect = CGRect(x: cgRect.midX - drawW / 2, y: cgRect.midY - drawH / 2, width: drawW, height: drawH)
            ctx.draw(item.image, in: drawRect)
            ctx.restoreGState()

            let text = item.label.trimmingCharacters(in: .whitespacesAndNewlines)
            if !text.isEmpty {
                let textColor: NSColor = (options.background == .solidWhite || options.background == .slate)
                    ? NSColor(white: 0.15, alpha: 1)
                    : .white
                let attrs: [NSAttributedString.Key: Any] = [
                    .font: NSFont.systemFont(ofSize: 22, weight: .semibold),
                    .foregroundColor: textColor
                ]
                let ns = text as NSString
                let size = ns.size(withAttributes: attrs)
                NSGraphicsContext.saveGraphicsState()
                NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
                ns.draw(at: CGPoint(x: cgRect.midX - size.width / 2, y: cgRect.minY - size.height - 10), withAttributes: attrs)
                NSGraphicsContext.restoreGraphicsState()
            }
        }

        guard let out = ctx.makeImage() else { throw CaptureError.unableToRender }
        return out
    }
}
