import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Frames keep the recording directory alive while a preview or export uses it.
public final class GIFFrameArchive: Sendable {
    public struct Frame: Sendable {
        public let timestamp: Double
        fileprivate let pixelWidth: Int
        fileprivate let pixelHeight: Int
        fileprivate let fileURL: URL
        fileprivate let archive: GIFFrameArchive

        public func loadImage(maxPixelSize: Int? = nil) -> CGImage? {
            guard let source = CGImageSourceCreateWithURL(
                fileURL as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary
            ) else { return nil }
            if let maxPixelSize, maxPixelSize > 0, max(pixelWidth, pixelHeight) > maxPixelSize {
                return CGImageSourceCreateThumbnailAtIndex(source, 0, [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
                    kCGImageSourceShouldCacheImmediately: true
                ] as CFDictionary)
            }
            return CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCache: false] as CFDictionary)
        }
    }

    private let directory: URL

    public init() throws {
        directory = FileManager.default.temporaryDirectory
            .appending(path: "capture-air-gif-\(UUID())", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(
            at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700]
        )
    }

    deinit {
        try? FileManager.default.removeItem(at: directory)
    }

    public func store(_ image: CGImage, timestamp: Double) throws -> Frame {
        let fileURL = directory.appending(path: "\(UUID()).png")
        guard let destination = CGImageDestinationCreateWithURL(
            fileURL as CFURL, UTType.png.identifier as CFString, 1, nil
        ) else { throw CocoaError(.fileWriteUnknown) }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else {
            try? FileManager.default.removeItem(at: fileURL)
            throw CocoaError(.fileWriteUnknown)
        }
        return Frame(timestamp: timestamp, pixelWidth: image.width, pixelHeight: image.height, fileURL: fileURL, archive: self)
    }
}
