import Foundation
import ImageIO

/// Serialize image decoding and skip requests whose cards have scrolled off screen.
actor ThumbnailDecoder {
    func decode(_ urls: [URL], maxPixelSize: Int) -> CGImage? {
        for url in urls {
            if Task.isCancelled { return nil }
            if let image = downsampledThumbnail(from: url, maxPixelSize: maxPixelSize) { return image }
        }
        return nil
    }

    private func downsampledThumbnail(from url: URL, maxPixelSize: Int) -> CGImage? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary) else {
            return nil
        }
        let opts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize
        ]
        return CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary)
    }
}
