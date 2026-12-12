import CoreGraphics
import CoreImage
import Foundation
import ImageIO
import UniformTypeIdentifiers

public enum ExportFormat: String, CaseIterable, Codable, Sendable, Identifiable {
    case png, jpeg, pdf

    package init?(fileExtension: String) {
        let suffix = fileExtension.lowercased()
        self.init(rawValue: suffix == "jpg" ? "jpeg" : suffix)
    }

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .png: "PNG"
        case .jpeg: "JPEG"
        case .pdf: "PDF"
        }
    }

    public var fileExtension: String { rawValue }

    public var contentType: UTType {
        switch self {
        case .png: .png
        case .jpeg: .jpeg
        case .pdf: .pdf
        }
    }
}

public enum ExportScale: String, CaseIterable, Codable, Sendable, Identifiable {
    case original2x
    case standard1x

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .original2x: L10n.t("原始 (2x)", "Original (2x)")
        case .standard1x: L10n.t("标准 (1x)", "Standard (1x)")
        }
    }
}

extension ImageDocument {
    // MARK: - Encoding & File I/O

    public static func loadNormalizedImage(from url: URL) throws -> CGImage {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let cgImage = CGImageSourceCreateImageAtIndex(source, 0, [
                kCGImageSourceShouldCacheImmediately: true
              ] as CFDictionary) else {
            throw CaptureError.invalidImage
        }
        let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        let orientationRaw = (props?[kCGImagePropertyOrientation] as? UInt32) ?? 1
        guard orientationRaw != 1 else { return cgImage }
        let ci = CIImage(cgImage: cgImage).oriented(forExifOrientation: Int32(orientationRaw))
        guard let normalized = sharedCIContext.createCGImage(ci, from: ci.extent) else { return cgImage }
        return normalized
    }

    public static func encode(
        _ image: CGImage,
        format: ExportFormat,
        jpegQuality: CGFloat = 0.88,
        jpegBackground: CGColor = CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1)
    ) throws -> Data {
        switch format {
        case .png:
            return try pngData(image)
        case .jpeg:
            let flattened = try flattenForJPEG(image, background: jpegBackground)
            let data = NSMutableData()
            guard let dest = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else {
                throw CaptureError.unableToRender
            }
            CGImageDestinationAddImage(dest, flattened, [kCGImageDestinationLossyCompressionQuality: jpegQuality] as CFDictionary)
            guard CGImageDestinationFinalize(dest) else { throw CaptureError.unableToRender }
            return data as Data
        case .pdf:
            return try pdfData(image)
        }
    }

    public static func pngData(_ image: CGImage) throws -> Data {
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else {
            throw CaptureError.unableToRender
        }
        CGImageDestinationAddImage(dest, image, nil)
        guard CGImageDestinationFinalize(dest) else { throw CaptureError.unableToRender }
        return data as Data
    }

    private static func flattenForJPEG(_ image: CGImage, background: CGColor) throws -> CGImage {
        let cs = compatibleColorSpace(for: image)
        guard let ctx = CGContext(
            data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0,
            space: cs, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ) else { throw CaptureError.unableToRender }
        let rect = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        ctx.setFillColor(background)
        ctx.fill(rect)
        ctx.draw(image, in: rect)
        guard let out = ctx.makeImage() else { throw CaptureError.unableToRender }
        return out
    }

    /// Exports image as PDF; automatically slices tall scrolling screenshots across pages.
    private static func pdfData(_ image: CGImage) throws -> Data {
        let data = NSMutableData()
        guard let consumer = CGDataConsumer(data: data as CFMutableData) else {
            throw CaptureError.unableToRender
        }
        let imgW = CGFloat(image.width)
        let imgH = CGFloat(image.height)
        let maxPageHeight = imgW * 1.414 // A4 aspect ratio tiling for tall captures
        let shouldPaginate = imgH > maxPageHeight * 1.4
        let pageHeight = shouldPaginate ? maxPageHeight : imgH
        var mediaBox = CGRect(x: 0, y: 0, width: imgW, height: pageHeight)
        guard let ctx = CGContext(consumer: consumer, mediaBox: &mediaBox, nil) else {
            throw CaptureError.unableToRender
        }

        if shouldPaginate {
            var yOffset: CGFloat = 0
            while yOffset < imgH {
                let sliceH = min(pageHeight, imgH - yOffset)
                let box = CGRect(x: 0, y: 0, width: imgW, height: sliceH)
                if let slice = image.cropping(to: CGRect(x: 0, y: yOffset, width: imgW, height: sliceH)) {
                    ctx.beginPDFPage([kCGPDFContextMediaBox: NSValue(rect: box)] as CFDictionary)
                    ctx.draw(slice, in: box)
                    ctx.endPDFPage()
                }
                yOffset += sliceH
            }
        } else {
            ctx.beginPDFPage(nil)
            ctx.draw(image, in: mediaBox)
            ctx.endPDFPage()
        }
        ctx.closePDF()
        return data as Data
    }

    public static func formatFilename(template: String, date: Date = .now, appName: String? = nil) -> String {
        let dateFmt = DateFormatter()
        dateFmt.locale = Locale(identifier: "en_US_POSIX")
        dateFmt.dateFormat = "yyyy-MM-dd"
        let timeFmt = DateFormatter()
        timeFmt.locale = Locale(identifier: "en_US_POSIX")
        timeFmt.dateFormat = "HHmmss"

        let cleanApp = (appName ?? "")
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)

        var name = template
            .replacingOccurrences(of: "{date}", with: dateFmt.string(from: date))
            .replacingOccurrences(of: "{time}", with: timeFmt.string(from: date))
            .replacingOccurrences(of: "{app}", with: cleanApp.isEmpty ? L10n.t("屏幕", "Screen") : cleanApp)
            .trimmingCharacters(in: .whitespacesAndNewlines)

        if name.isEmpty {
            name = "\(L10n.appName) \(dateFmt.string(from: date)) \(timeFmt.string(from: date))"
        }
        return name
    }
}
