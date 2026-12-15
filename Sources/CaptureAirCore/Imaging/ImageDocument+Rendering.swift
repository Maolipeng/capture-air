import AppKit
import CoreImage

public struct SampledColor: Sendable, Equatable {
    public let r: UInt8
    public let g: UInt8
    public let b: UInt8
    public let a: UInt8

    public init(r: UInt8, g: UInt8, b: UInt8, a: UInt8 = 255) {
        self.r = r; self.g = g; self.b = b; self.a = a
    }

    public var hexString: String {
        String(format: "#%02X%02X%02X", r, g, b)
    }

    public var rgbString: String {
        "rgb(\(r), \(g), \(b))"
    }

    public var nsColor: NSColor {
        NSColor(srgbRed: CGFloat(r) / 255, green: CGFloat(g) / 255, blue: CGFloat(b) / 255, alpha: CGFloat(a) / 255)
    }
}

extension ImageDocument {
    /// Shared thread-safe Core Image context reused across the entire app to avoid duplicate Metal pipelines.
    public static let sharedCIContext = CIContext(options: [.cacheIntermediates: false])
    private static var ciContext: CIContext { sharedCIContext }

    /// Renders cropped + redacted + rotated image without decorative padding/watermark for OCR/QR/AI/diff.
    @MainActor
    public func renderForAnalysis() throws -> CGImage {
        try renderComposite(scale: .original2x, includeDecorations: false)
    }

    /// Returns the captured pixels for the original selection, before rendering any editor state.
    public func renderUneditedCapture() throws -> CGImage {
        let selection = state.cropRect.integral.intersection(fullBounds)
        guard canExportUneditedOriginal, !selection.isEmpty,
              let original = sourceImage.cropping(to: selection) else {
            throw CaptureError.unableToRender
        }
        return original
    }

    /// Renders the final image at the requested export scale.
    @MainActor
    public func renderComposite(scale: ExportScale = .original2x, includeDecorations: Bool = true) throws -> CGImage {
        var result = try renderLayers { layer, step, context in
            Self.draw(layer: layer, stepIndex: step, in: context, sourceImage: sourceImage)
        }
        let colorSpace = Self.compatibleColorSpace(for: sourceImage)
        if state.quarterTurns != 0 {
            result = try Self.rotate(result, quarterTurns: state.quarterTurns, colorSpace: colorSpace)
        }

        if includeDecorations && state.retro.enabled {
            result = Self.applyRetro(result, intensity: state.retro.intensity) ?? result
        }

        if includeDecorations && state.watermark.enabled && !state.watermark.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            result = try Self.applyWatermark(result, style: state.watermark, colorSpace: colorSpace)
        }

        if includeDecorations && state.beautify.enabled {
            result = try Self.applyBeautify(result, style: state.beautify, scale: sourceScale, colorSpace: colorSpace)
        }

        return try scaledForExport(result, scale: scale)
    }

    /// Only these documents can bypass AppKit and the decoration pass entirely.
    package var supportsPixelEffectPreview: Bool {
        state.quarterTurns == 0 && !state.retro.enabled && !state.watermark.enabled
            && !state.beautify.enabled && !state.layers.isEmpty && state.layers.allSatisfy {
                switch $0.shape {
                case .blur, .mosaic: true
                default: false
                }
            }
    }

    package func renderPixelEffectPreview() throws -> CGImage {
        guard supportsPixelEffectPreview else { throw CaptureError.unableToRender }
        try Task.checkCancellation()
        return try renderLayers { layer, _, context in
            try Task.checkCancellation()
            Self.drawPixelEffect(layer, in: context, sourceImage: sourceImage, previewScale: nil)
        }
    }

    private func renderLayers(_ drawLayer: (AnnotationLayer, Int, CGContext) throws -> Void) throws -> CGImage {
        let pixelCrop = state.cropRect.integral.intersection(fullBounds)
        guard pixelCrop.width >= 1, pixelCrop.height >= 1,
              let cropped = sourceImage.cropping(to: pixelCrop) else {
            throw CaptureError.unableToRender
        }

        let width = cropped.width
        let height = cropped.height
        let colorSpace = Self.compatibleColorSpace(for: sourceImage)
        guard let context = Self.bitmap(width: width, height: height, colorSpace: colorSpace) else {
            throw CaptureError.unableToRender
        }

        context.draw(cropped, in: CGRect(x: 0, y: 0, width: width, height: height))

        // Flip coordinate system to top-left origin in source-pixel space.
        context.saveGState()
        context.translateBy(x: -pixelCrop.minX, y: pixelCrop.maxY)
        context.scaleBy(x: 1, y: -1)

        let spotlights = state.layers.compactMap { layer -> CGRect? in
            if case .spotlight(let rect) = layer.shape { return rect }
            return nil
        }
        if !spotlights.isEmpty {
            let mask = CGMutablePath()
            mask.addRect(pixelCrop)
            for rect in spotlights { mask.addRect(rect) }
            context.saveGState()
            context.addPath(mask)
            context.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.56))
            context.fillPath(using: .evenOdd)
            context.restoreGState()
        }

        var stepCounter = 0
        for layer in state.layers {
            if case .stepNumber = layer.shape {
                stepCounter += 1
            }
            try drawLayer(layer, stepCounter, context)
        }
        context.restoreGState()

        guard let result = context.makeImage() else { throw CaptureError.unableToRender }
        return result
    }

    package func scaledForExport(_ image: CGImage, scale: ExportScale) throws -> CGImage {
        guard scale == .standard1x, sourceScale > 1.05 else { return image }
        let width = max(1, Int((CGFloat(image.width) / sourceScale).rounded()))
        let height = max(1, Int((CGFloat(image.height) / sourceScale).rounded()))
        return try Self.resize(image, width: width, height: height, colorSpace: Self.compatibleColorSpace(for: sourceImage))
    }

    /// Samples a single pixel from sourceImage at source-pixel coordinates (top-left origin).
    public func samplePixel(at pixelPoint: CGPoint) -> SampledColor? {
        let x = Int(pixelPoint.x.rounded(.down))
        let y = Int(pixelPoint.y.rounded(.down))
        guard x >= 0, y >= 0, x < sourceImage.width, y < sourceImage.height,
              let cropped = sourceImage.cropping(to: CGRect(x: x, y: y, width: 1, height: 1)) else {
            return nil
        }
        var rgba = [UInt8](repeating: 0, count: 4)
        guard let cs = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(data: &rgba, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                  space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            return nil
        }
        ctx.draw(cropped, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        return SampledColor(r: rgba[0], g: rgba[1], b: rgba[2], a: rgba[3])
    }

    // MARK: - Drawing Primitives

    @MainActor
    public static func draw(layer: AnnotationLayer, stepIndex: Int, in context: CGContext, sourceImage: CGImage) {
        draw(layer: layer, stepIndex: stepIndex, in: context, sourceImage: Optional(sourceImage))
    }

    @MainActor
    package static func draw(layer: AnnotationLayer, stepIndex: Int, in context: CGContext,
                             sourceImage: CGImage?, previewScale: CGFloat? = nil) {
        context.saveGState()
        defer { context.restoreGState() }
        context.setStrokeColor(layer.color.cgColor)
        context.setFillColor(layer.color.cgColor)
        context.setLineWidth(layer.strokeWidth)
        context.setLineCap(.round)
        context.setLineJoin(.round)

        switch layer.shape {
        case .arrow(let start, let tip):
            let angle = atan2(tip.y - start.y, tip.x - start.x)
            let headLength = min(max(layer.strokeWidth * 4.5, 16), hypot(tip.x - start.x, tip.y - start.y) * 0.48)
            let wing: (CGFloat) -> CGPoint = { offset in
                CGPoint(x: tip.x - headLength * cos(angle + offset), y: tip.y - headLength * sin(angle + offset))
            }
            context.addLines(between: [start, tip])
            context.addLines(between: [wing(-0.55), tip, wing(0.55)])
            context.strokePath()

        case .line(let start, let end):
            context.addLines(between: [start, end])
            context.strokePath()

        case .rectangle(let rect):
            context.stroke(rect)

        case .ellipse(let rect):
            context.strokeEllipse(in: rect)

        case .brush(let points):
            guard points.count >= 2 else { return }
            context.addLines(between: points)
            context.strokePath()

        case .highlighter(let points):
            guard points.count >= 2 else { return }
            let c = layer.color.rgba
            context.setStrokeColor(CGColor(srgbRed: c.r, green: c.g, blue: c.b, alpha: 0.36))
            context.setLineWidth(max(18, layer.strokeWidth * 4.5))
            context.setBlendMode(.normal)
            context.addLines(between: points)
            context.strokePath()

        case .spotlight(let rect):
            context.setStrokeColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.72))
            context.setLineWidth(max(2, layer.strokeWidth * 0.5))
            context.stroke(rect)

        case .loupe(let center, let radius, let magnification):
            guard let sourceImage else { return }
            let mag = max(1.2, magnification)
            let circleRect = CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)
            let sampleRadius = radius / mag
            let imgBounds = CGRect(x: 0, y: 0, width: sourceImage.width, height: sourceImage.height)
            let sampleW = min(imgBounds.width, sampleRadius * 2)
            let sampleH = min(imgBounds.height, sampleRadius * 2)
            let sampleOriginX = min(max(0, center.x - sampleW / 2), max(0, imgBounds.width - sampleW))
            let sampleOriginY = min(max(0, center.y - sampleH / 2), max(0, imgBounds.height - sampleH))
            let sampleRect = CGRect(x: sampleOriginX, y: sampleOriginY, width: sampleW, height: sampleH).integral

            // Subtle drop shadow under the magnifying lens.
            context.saveGState()
            context.setShadow(offset: CGSize(width: 0, height: 6), blur: 18,
                              color: CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.42))
            context.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 1))
            context.fillEllipse(in: circleRect)
            context.restoreGState()

            if sampleRect.width >= 1, sampleRect.height >= 1,
               let patch = sourceImage.cropping(to: sampleRect) {
                context.saveGState()
                context.addEllipse(in: circleRect)
                context.clip()
                context.interpolationQuality = .high
                context.translateBy(x: circleRect.minX, y: circleRect.maxY)
                context.scaleBy(x: 1, y: -1)
                context.draw(patch, in: CGRect(origin: .zero, size: circleRect.size))
                context.restoreGState()
            }

            // Crisp dual rim (colored outer ring + thin white inner bevel).
            let rimWidth = max(4, layer.strokeWidth)
            context.setStrokeColor(layer.color.cgColor)
            context.setLineWidth(rimWidth)
            context.strokeEllipse(in: circleRect)
            context.setStrokeColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.85))
            context.setLineWidth(max(1.5, rimWidth * 0.3))
            context.strokeEllipse(in: circleRect.insetBy(dx: rimWidth * 0.55, dy: rimWidth * 0.55))

        case .stepNumber(let center):
            let radius = max(18, layer.strokeWidth * 3.8)
            let circleRect = CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)
            context.setFillColor(layer.color.cgColor)
            context.fillEllipse(in: circleRect)
            context.setStrokeColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.92))
            context.setLineWidth(max(2, radius * 0.12))
            context.strokeEllipse(in: circleRect)

            let label = "\(max(1, stepIndex))" as NSString
            let font = NSFont.monospacedDigitSystemFont(ofSize: radius * 1.15, weight: .bold)
            let textColor: NSColor = (layer.color == .white || layer.color == .yellow) ? .black : .white
            let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: textColor]
            let size = label.size(withAttributes: attrs)
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
            label.draw(at: CGPoint(x: center.x - size.width / 2, y: center.y - size.height / 2), withAttributes: attrs)
            NSGraphicsContext.restoreGraphicsState()

        case .stamp(let kind, let center):
            let radius = max(22, layer.strokeWidth * 4.4)
            let circleRect = CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)
            context.saveGState()
            context.setShadow(offset: CGSize(width: 0, height: 3), blur: 10,
                              color: CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.28))
            context.setFillColor(layer.color.cgColor)
            context.fillEllipse(in: circleRect)
            context.restoreGState()
            context.setStrokeColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.92))
            context.setLineWidth(max(2.2, radius * 0.12))
            context.strokeEllipse(in: circleRect)

            let glyph = kind.glyph as NSString
            let font = NSFont.systemFont(ofSize: radius * 1.12, weight: .heavy)
            let textColor: NSColor = (layer.color == .white || layer.color == .yellow) ? NSColor(srgbRed: 0.08, green: 0.10, blue: 0.14, alpha: 1) : .white
            let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: textColor]
            let size = glyph.size(withAttributes: attrs)
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
            glyph.draw(at: CGPoint(x: center.x - size.width / 2, y: center.y - size.height / 2), withAttributes: attrs)
            NSGraphicsContext.restoreGraphicsState()

        case .solidRedact(let rect):
            context.setFillColor(layer.color.cgColor)
            context.fill(rect)

        case .backgroundErase(let rect):
            if let sourceImage {
                BackgroundFillRenderer.draw(rect: rect, in: context, sourceImage: sourceImage, isFlippedContext: true)
            } else {
                context.setFillColor(layer.color.cgColor)
                context.fill(rect)
            }

        case .blur, .mosaic:
            drawPixelEffect(layer, in: context, sourceImage: sourceImage, previewScale: previewScale)

        case .text(let content, let origin, let fontSize):
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
            let attrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: fontSize, weight: .semibold),
                .foregroundColor: layer.color.nsColor
            ]
            (content as NSString).draw(at: origin, withAttributes: attrs)
            NSGraphicsContext.restoreGraphicsState()

        case .callout(let content, let origin, let fontSize):
            let font = NSFont.systemFont(ofSize: fontSize, weight: .semibold)
            let textColor: NSColor = (layer.color == .white || layer.color == .yellow) ? NSColor(srgbRed: 0.08, green: 0.10, blue: 0.14, alpha: 1) : .white
            let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: textColor]
            let textSize = (content as NSString).size(withAttributes: attrs)
            let padX = max(12, fontSize * 0.65)
            let padY = max(6, fontSize * 0.34)
            let pillRect = CGRect(x: origin.x, y: origin.y, width: textSize.width + padX * 2, height: textSize.height + padY * 2)
            let radius = min(pillRect.height * 0.42, max(10, fontSize * 0.45))

            context.saveGState()
            context.setShadow(offset: CGSize(width: 0, height: 4), blur: 12,
                              color: CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.28))
            let path = CGPath(roundedRect: pillRect, cornerWidth: radius, cornerHeight: radius, transform: nil)
            context.addPath(path)
            context.setFillColor(layer.color.cgColor)
            context.fillPath()
            context.restoreGState()

            let borderPath = CGPath(roundedRect: pillRect.insetBy(dx: 0.75, dy: 0.75), cornerWidth: radius, cornerHeight: radius, transform: nil)
            context.addPath(borderPath)
            context.setStrokeColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.35))
            context.setLineWidth(1.5)
            context.strokePath()

            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
            (content as NSString).draw(at: CGPoint(x: pillRect.minX + padX, y: pillRect.minY + padY), withAttributes: attrs)
            NSGraphicsContext.restoreGraphicsState()
        }
    }

    private static func drawPixelEffect(_ layer: AnnotationLayer, in context: CGContext,
                                        sourceImage: CGImage?, previewScale: CGFloat?) {
        let rect: CGRect
        let pixels: CGImage?
        let quality: CGInterpolationQuality
        switch layer.shape {
        case .blur(let area, let radius):
            rect = area
            pixels = sourceImage.flatMap { blurredPixels(from: $0, rect: area, radius: radius, previewScale: previewScale) }
            quality = .high
        case .mosaic(let area, let blockSize):
            rect = area
            pixels = sourceImage.flatMap { makeMosaicPixels(from: $0, rect: area, blockSize: blockSize) }
            quality = .none
        default: return
        }

        context.saveGState()
        defer { context.restoreGState() }
        guard let pixels else {
            // A failed redaction must stay opaque, including in exports and analysis.
            context.setFillColor(CGColor(gray: 0, alpha: 1))
            context.fill(rect.integral)
            return
        }
        context.interpolationQuality = quality
        context.translateBy(x: rect.minX, y: rect.maxY)
        context.scaleBy(x: 1, y: -1)
        context.draw(pixels, in: CGRect(origin: .zero, size: rect.size))
    }

    private final class PixelEffectCache: @unchecked Sendable {
        static let shared = PixelEffectCache()
        private final class Entry {
            weak var source: CGImage?
            let result: CGImage

            init(source: CGImage, result: CGImage) {
                self.source = source
                self.result = result
            }
        }

        private let pressure = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical], queue: .global(qos: .utility))
        private init() {
            pressure.setEventHandler { [weak self] in
                self?.removeAll()
                ImageDocument.sharedCIContext.clearCaches()
            }
            pressure.activate()
        }

        private let cache: NSCache<NSString, Entry> = {
            let c = NSCache<NSString, Entry>()
            c.countLimit = 48
            c.totalCostLimit = 32 * 1024 * 1024
            return c
        }()

        // A released drag can redraw several times while the full-size bitmap is settling.
        // Keep just the last patch so transient positions cannot evict export-quality pixels.
        private let liveBlur: NSCache<NSString, Entry> = {
            let cache = NSCache<NSString, Entry>()
            cache.countLimit = 1
            return cache
        }()

        func preview(key: String, source: CGImage, render: () -> CGImage?) -> CGImage? {
            if let entry = liveBlur.object(forKey: key as NSString), entry.source === source {
                return entry.result
            }
            guard let result = render() else { return nil }
            liveBlur.setObject(Entry(source: source, result: result), forKey: key as NSString)
            return result
        }

        func image(forKey key: String, source: CGImage) -> CGImage? {
            // An allocator can reuse a previous document's image address.
            guard let entry = cache.object(forKey: key as NSString), entry.source === source else { return nil }
            return entry.result
        }

        func store(_ image: CGImage, forKey key: String, source: CGImage) {
            let cost = max(1, image.bytesPerRow * image.height)
            cache.setObject(Entry(source: source, result: image), forKey: key as NSString, cost: cost)
        }

        func removeAll() {
            liveBlur.removeAllObjects()
            cache.removeAllObjects()
        }
    }

    public static func clearEffectCache() {
        PixelEffectCache.shared.removeAll()
    }

    public static func makeBlurredPixels(from image: CGImage, rect: CGRect, radius: CGFloat) -> CGImage? {
        blurredPixels(from: image, rect: rect, radius: radius, previewScale: nil)
    }

    private static func blurredPixels(from image: CGImage, rect: CGRect, radius: CGFloat,
                                      previewScale: CGFloat?) -> CGImage? {
        let bounds = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        let clamped = rect.integral.intersection(bounds)
        guard clamped.width >= 2, clamped.height >= 2 else { return nil }
        let blurRadius = max(6, radius)
        if let previewScale {
            // A soft preview needs fewer samples than the final, full-resolution blur.
            let scale = min(1, max(0.1, previewScale), 640 / max(clamped.width, clamped.height),
                            max(0.125, 12 / blurRadius))
            if scale < 1 {
                let key = "\(clamped):\(blurRadius.bitPattern):\(scale.bitPattern)"
                return PixelEffectCache.shared.preview(key: key, source: image) {
                    guard let cropped = image.cropping(to: clamped) else { return nil }
                    let size = CGSize(width: max(2, (clamped.width * scale).rounded()),
                                      height: max(2, (clamped.height * scale).rounded()))
                    // Keep the resize and blur in a single Core Image render graph.
                    let input = CIImage(cgImage: cropped).clampedToExtent()
                        .transformed(by: CGAffineTransform(scaleX: size.width / clamped.width,
                                                           y: size.height / clamped.height))
                    let output = input.applyingGaussianBlur(sigma: blurRadius * scale)
                    return sharedCIContext.createCGImage(output, from: CGRect(origin: .zero, size: size))
                }
            }
        }
        let cacheKey = "b:\(ObjectIdentifier(image).hashValue):\(Int(clamped.minX)),\(Int(clamped.minY)),\(Int(clamped.width)),\(Int(clamped.height)):\(blurRadius.bitPattern)"
        if let cached = PixelEffectCache.shared.image(forKey: cacheKey, source: image) {
            return cached
        }
        guard let cropped = image.cropping(to: clamped), let rendered = gaussianBlur(cropped, radius: blurRadius) else { return nil }
        PixelEffectCache.shared.store(rendered, forKey: cacheKey, source: image)
        return rendered
    }

    private static func gaussianBlur(_ image: CGImage, radius: CGFloat) -> CGImage? {
        let ci = CIImage(cgImage: image)
        guard let filter = CIFilter(name: "CIGaussianBlur") else { return nil }
        filter.setValue(ci.clampedToExtent(), forKey: kCIInputImageKey)
        filter.setValue(radius, forKey: kCIInputRadiusKey)
        guard let output = filter.outputImage?.cropped(to: ci.extent) else { return nil }
        return sharedCIContext.createCGImage(output, from: ci.extent)
    }

    public static func makeMosaicPixels(from image: CGImage, rect: CGRect, blockSize: CGFloat) -> CGImage? {
        let bounds = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        let clamped = rect.integral.intersection(bounds)
        guard clamped.width >= 1, clamped.height >= 1 else { return nil }
        let step = max(6, blockSize)
        let cacheKey = "m:\(ObjectIdentifier(image).hashValue):\(Int(clamped.minX)),\(Int(clamped.minY)),\(Int(clamped.width)),\(Int(clamped.height)):\(step.bitPattern)"
        if let cached = PixelEffectCache.shared.image(forKey: cacheKey, source: image) {
            return cached
        }
        guard let cropped = image.cropping(to: clamped) else { return nil }
        let w = max(1, Int((clamped.width / step).rounded()))
        let h = max(1, Int((clamped.height / step).rounded()))
        let cs = compatibleColorSpace(for: image)
        guard let ctx = bitmap(width: w, height: h, colorSpace: cs) else { return nil }
        ctx.interpolationQuality = .medium
        ctx.draw(cropped, in: CGRect(x: 0, y: 0, width: w, height: h))
        guard let rendered = ctx.makeImage() else { return nil }
        PixelEffectCache.shared.store(rendered, forKey: cacheKey, source: image)
        return rendered
    }

    // MARK: - Effects & Transforms

    private static func rotate(_ image: CGImage, quarterTurns: Int, colorSpace: CGColorSpace) throws -> CGImage {
        let turns = ((quarterTurns % 4) + 4) % 4
        guard turns != 0 else { return image }
        let swap = turns % 2 == 1
        let w = swap ? image.height : image.width
        let h = swap ? image.width : image.height
        guard let ctx = bitmap(width: w, height: h, colorSpace: colorSpace) else { throw CaptureError.unableToRender }
        ctx.translateBy(x: CGFloat(w) / 2, y: CGFloat(h) / 2)
        // Clockwise in screen coords = negative angle in CG bottom-left coords.
        ctx.rotate(by: -CGFloat(turns) * .pi / 2)
        ctx.draw(image, in: CGRect(x: -CGFloat(image.width) / 2, y: -CGFloat(image.height) / 2,
                                   width: CGFloat(image.width), height: CGFloat(image.height)))
        guard let out = ctx.makeImage() else { throw CaptureError.unableToRender }
        return out
    }

    /// Public single-step transforms for sequential Super Action pipelines.
    @MainActor
    public static func renderRetroTransform(_ image: CGImage, style: RetroStyle) -> CGImage {
        guard style.enabled else { return image }
        return applyRetro(image, intensity: style.intensity) ?? image
    }

    @MainActor
    public static func renderBeautifyTransform(_ image: CGImage, style: BeautifyStyle, scale: CGFloat) throws -> CGImage {
        guard style.enabled else { return image }
        let cs = compatibleColorSpace(for: image)
        return try applyBeautify(image, style: style, scale: scale, colorSpace: cs)
    }

    @MainActor
    public static func renderWatermarkTransform(_ image: CGImage, style: WatermarkStyle) throws -> CGImage {
        guard style.enabled, !style.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return image }
        let cs = compatibleColorSpace(for: image)
        return try applyWatermark(image, style: style, colorSpace: cs)
    }

    private static func applyRetro(_ image: CGImage, intensity: CGFloat) -> CGImage? {
        let clamped = min(max(intensity, 0.1), 1.0)
        var ci = CIImage(cgImage: image)
        if let sepia = CIFilter(name: "CISepiaTone") {
            sepia.setValue(ci, forKey: kCIInputImageKey)
            sepia.setValue(clamped * 0.45, forKey: kCIInputIntensityKey)
            if let out = sepia.outputImage { ci = out }
        }
        if let vignette = CIFilter(name: "CIVignette") {
            vignette.setValue(ci, forKey: kCIInputImageKey)
            vignette.setValue(clamped * 1.1, forKey: kCIInputIntensityKey)
            vignette.setValue(1.8, forKey: kCIInputRadiusKey)
            if let out = vignette.outputImage { ci = out }
        }
        if let noise = CIFilter(name: "CIRandomGenerator")?.outputImage?.cropped(to: ci.extent),
           let mono = CIFilter(name: "CIColorMonochrome", parameters: [
               kCIInputImageKey: noise,
               kCIInputColorKey: CIColor(red: 0.5, green: 0.5, blue: 0.5),
               kCIInputIntensityKey: 1.0
           ])?.outputImage,
           let alpha = CIFilter(name: "CIColorMatrix", parameters: [
               kCIInputImageKey: mono,
               "inputAVector": CIVector(x: 0, y: 0, z: 0, w: clamped * 0.08)
           ])?.outputImage {
            ci = alpha.composited(over: ci)
        }
        return ciContext.createCGImage(ci, from: ci.extent)
    }

    private static func averageLuminance(of image: CGImage) -> Double {
        let sampleSize = 16
        var bytes = [UInt8](repeating: 0, count: sampleSize * sampleSize * 4)
        let cs = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: &bytes, width: sampleSize, height: sampleSize, bitsPerComponent: 8, bytesPerRow: sampleSize * 4,
            space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return 0.5 }
        ctx.interpolationQuality = .low
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: sampleSize, height: sampleSize))
        var total = 0.0
        for i in stride(from: 0, to: bytes.count, by: 4) {
            total += (0.2126 * Double(bytes[i]) + 0.7152 * Double(bytes[i + 1]) + 0.0722 * Double(bytes[i + 2])) / 255.0
        }
        return total / Double(sampleSize * sampleSize)
    }

    @MainActor
    private static func applyWatermark(_ image: CGImage, style: WatermarkStyle, colorSpace: CGColorSpace) throws -> CGImage {
        let w = image.width
        let h = image.height
        guard let ctx = bitmap(width: w, height: h, colorSpace: colorSpace) else { throw CaptureError.unableToRender }
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))

        let useDarkInk: Bool
        switch style.colorMode {
        case .auto:
            useDarkInk = averageLuminance(of: image) > 0.52
        case .dark:
            useDarkInk = true
        case .light:
            useDarkInk = false
        }

        let clampedScale = min(max(style.scale, 0.5), 2.5)
        let baseFont = max(24, min(72, CGFloat(min(w, h)) * 0.042))
        let fontSize = (baseFont * clampedScale).rounded()
        let alpha = min(max(style.opacity, 0.08), 0.95)
        let fgColor = useDarkInk
            ? NSColor(srgbRed: 0.09, green: 0.12, blue: 0.18, alpha: alpha)
            : NSColor.white.withAlphaComponent(alpha)
        let haloColor = useDarkInk
            ? NSColor.white.withAlphaComponent(min(0.65, alpha * 0.85))
            : NSColor.black.withAlphaComponent(min(0.75, alpha * 0.95))

        let shadow = NSShadow()
        shadow.shadowColor = haloColor
        shadow.shadowBlurRadius = max(3, fontSize * 0.14)
        shadow.shadowOffset = NSSize(width: 0, height: -1)

        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: fontSize, weight: .semibold),
            .foregroundColor: fgColor,
            .shadow: shadow
        ]
        let text = style.text as NSString
        let size = text.size(withAttributes: attrs)

        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
        if style.tiled {
            ctx.saveGState()
            let stepX = max(size.width + fontSize * 3.0, 240)
            let stepY = max(size.height + fontSize * 2.8, 170)
            var row = 0
            var y: CGFloat = -CGFloat(h) * 0.25
            while y < CGFloat(h) * 1.25 {
                let rowShift = (row % 2 == 0) ? 0 : stepX * 0.5
                var x: CGFloat = -CGFloat(w) * 0.25 + rowShift
                while x < CGFloat(w) * 1.25 {
                    ctx.saveGState()
                    ctx.translateBy(x: x, y: y)
                    ctx.rotate(by: .pi / 9)
                    text.draw(at: .zero, withAttributes: attrs)
                    ctx.restoreGState()
                    x += stepX
                }
                y += stepY
                row += 1
            }
            ctx.restoreGState()
        } else {
            let margin = max(24, fontSize * 0.9)
            text.draw(at: CGPoint(x: max(margin, CGFloat(w) - size.width - margin), y: margin), withAttributes: attrs)
        }
        NSGraphicsContext.restoreGraphicsState()

        guard let out = ctx.makeImage() else { throw CaptureError.unableToRender }
        return out
    }

    private static func applyBeautify(
        _ image: CGImage, style: BeautifyStyle, scale: CGFloat, colorSpace: CGColorSpace
    ) throws -> CGImage {
        let pad = (style.padding * scale).rounded()
        let radius = style.cornerRadius * scale
        let shadowBlur = style.shadowRadius * scale
        let outW = image.width + Int(pad * 2)
        let outH = image.height + Int(pad * 2)
        guard let ctx = bitmap(width: outW, height: outH, colorSpace: colorSpace) else {
            throw CaptureError.unableToRender
        }

        let fullRect = CGRect(x: 0, y: 0, width: outW, height: outH)
        let colors = style.background.gradientColors
        if colors.count == 1 {
            ctx.setFillColor(colors[0])
            ctx.fill(fullRect)
        } else if colors.count >= 2,
                  let gradient = CGGradient(colorsSpace: colorSpace, colors: colors as CFArray, locations: [0, 1]) {
            ctx.drawLinearGradient(gradient, start: CGPoint(x: 0, y: CGFloat(outH)),
                                   end: CGPoint(x: CGFloat(outW), y: 0), options: [])
        }

        let imageRect = CGRect(x: pad, y: pad, width: CGFloat(image.width), height: CGFloat(image.height))
        let roundedPath = CGPath(roundedRect: imageRect, cornerWidth: radius, cornerHeight: radius, transform: nil)

        if shadowBlur > 0 {
            ctx.saveGState()
            ctx.setShadow(offset: CGSize(width: 0, height: -shadowBlur * 0.25),
                          blur: shadowBlur,
                          color: CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.42))
            ctx.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 1))
            ctx.addPath(roundedPath)
            ctx.fillPath()
            ctx.restoreGState()
        }

        ctx.saveGState()
        ctx.addPath(roundedPath)
        ctx.clip()
        ctx.draw(image, in: imageRect)
        ctx.restoreGState()

        guard let out = ctx.makeImage() else { throw CaptureError.unableToRender }
        return out
    }

    private static func resize(_ image: CGImage, width: Int, height: Int, colorSpace: CGColorSpace) throws -> CGImage {
        guard let ctx = bitmap(width: width, height: height, colorSpace: colorSpace) else {
            throw CaptureError.unableToRender
        }
        ctx.interpolationQuality = .high
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        guard let out = ctx.makeImage() else { throw CaptureError.unableToRender }
        return out
    }

    public static func compatibleColorSpace(for image: CGImage) -> CGColorSpace {
        if let cs = image.colorSpace, cs.model == .rgb, cs.supportsOutput {
            return cs
        }
        return CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
    }

    public static func bitmap(width: Int, height: Int, colorSpace: CGColorSpace) -> CGContext? {
        if let ctx = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: colorSpace, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) {
            return ctx
        }
        guard let fallback = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        return CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: fallback, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )
    }
}
