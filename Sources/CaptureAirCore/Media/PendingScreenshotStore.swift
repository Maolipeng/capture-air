import CoreGraphics
import CryptoKit
import Foundation
import ImageIO

/// Keeps a lossless copy of each failed save independently of library retention.
package actor PendingScreenshotStore {
    package struct Entry: Codable, Sendable {
        package let id: UUID
        let createdAt: Date
        package let filename: String
        package let format: ExportFormat
        package let width: Int
        package let height: Int
        package let copied: Bool
        package let archived: Bool
        package let archiveError: String?
        package let warning: String?
        package let saveError: String
        let preferredDestination: URL?
        fileprivate var attempt: Attempt?

        package init(id: UUID = UUID(), filename: String, format: ExportFormat, width: Int, height: Int,
                     copied: Bool, archived: Bool, archiveError: String?, warning: String?, saveError: String,
                     preferredDestination: URL? = nil) {
            self.id = id
            self.createdAt = Date()
            self.filename = filename
            self.format = format
            self.width = width
            self.height = height
            self.copied = copied
            self.archived = archived
            self.archiveError = archiveError
            self.warning = warning
            self.saveError = saveError
            self.preferredDestination = preferredDestination
        }
    }

    fileprivate struct Attempt: Codable, Sendable {
        let destination: URL
        let digest: Data
    }

    private let root: URL
    private let fm = FileManager.default

    package init(root: URL) {
        self.root = root
    }

    package func retain(_ entry: Entry, image: CGImage, png: Data?) throws {
        try fm.createDirectory(at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let staging = root.appending(path: ".stage-\(UUID())", directoryHint: .isDirectory)
        try fm.createDirectory(at: staging, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: staging) }
        try (png ?? ImageDocument.pngData(image)).write(to: source(in: staging))
        try write(entry, in: staging)
        try MediaExportFile.publish(staging, to: directory(for: entry.id), overwrite: false)
    }

    package func restore() -> [(entry: Entry, preview: CGImage?)] {
        guard let directories = try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil) else { return [] }
        return directories.compactMap { folder -> (entry: Entry, preview: CGImage?)? in
            if folder.lastPathComponent.hasPrefix(".stage-") || folder.lastPathComponent.hasPrefix(".discard-") {
                try? fm.removeItem(at: folder)
                return nil
            }
            guard let id = UUID(uuidString: folder.lastPathComponent), let entry = try? read(in: folder),
                  entry.id == id, fm.fileExists(atPath: source(in: folder).path) else { return nil }
            if committedURL(for: entry) != nil {
                try? discard(id)
                return nil
            }
            let thumbnail = CGImageSourceCreateWithURL(source(in: folder) as CFURL, nil).flatMap {
                CGImageSourceCreateThumbnailAtIndex($0, 0, [
                    kCGImageSourceThumbnailMaxPixelSize: 160,
                    kCGImageSourceCreateThumbnailFromImageAlways: true
                ] as CFDictionary)
            }
            return (entry, thumbnail)
        }.sorted { $0.entry.createdAt > $1.entry.createdAt }
    }

    package func save(_ id: UUID, in defaultDirectory: URL, alternate: URL? = nil) throws -> URL {
        let folder = directory(for: id)
        var entry = try read(in: folder)
        if let committed = committedURL(for: entry) {
            try? discard(id)
            return committed
        }
        let bytes = try entry.format == .png
            ? Data(contentsOf: source(in: folder))
            : ImageDocument.encode(ImageDocument.loadNormalizedImage(from: source(in: folder)), format: entry.format)
        let digest = Data(SHA256.hash(data: bytes))
        if let alternate = alternate ?? entry.preferredDestination {
            entry.attempt = Attempt(destination: alternate, digest: digest)
            try write(entry, in: folder)
            try MediaExportFile.write(bytes, to: alternate)
            try? discard(id)
            return alternate
        }

        try MediaExportFile.checkVolume(for: defaultDirectory)
        try fm.createDirectory(at: defaultDirectory, withIntermediateDirectories: true)
        let safeName = (entry.filename as NSString).lastPathComponent
        let base = safeName.isEmpty ? "Screenshot" : safeName
        var suffix = 1
        while true {
            let name = suffix == 1 ? base : "\(base)-\(suffix)"
            let target = defaultDirectory.appending(path: "\(name).\(entry.format.fileExtension)")
            if !fm.fileExists(atPath: target.path) {
                entry.attempt = Attempt(destination: target, digest: digest)
                try write(entry, in: folder)
                do {
                    try MediaExportFile.write(bytes, to: target, overwrite: false)
                    try? discard(id)
                    return target
                } catch let error as CocoaError where error.code == .fileWriteFileExists {
                    // Another writer claimed this name.
                }
            }
            suffix += 1
        }
    }

    package func discard(_ id: UUID) throws {
        let folder = directory(for: id)
        guard fm.fileExists(atPath: folder.path) else { return }
        let discarded = root.appending(path: ".discard-\(UUID())", directoryHint: .isDirectory)
        try MediaExportFile.publish(folder, to: discarded, overwrite: false)
        try? fm.removeItem(at: discarded)
    }

    private func directory(for id: UUID) -> URL {
        root.appending(path: id.uuidString, directoryHint: .isDirectory)
    }

    private func source(in folder: URL) -> URL {
        folder.appending(path: "original.png")
    }

    private func read(in folder: URL) throws -> Entry {
        try JSONDecoder().decode(Entry.self, from: Data(contentsOf: folder.appending(path: "entry.json")))
    }

    private func write(_ entry: Entry, in folder: URL) throws {
        try JSONEncoder().encode(entry).write(to: folder.appending(path: "entry.json"), options: .atomic)
    }

    private func committedURL(for entry: Entry) -> URL? {
        guard let attempt = entry.attempt,
              (try? MediaExportFile.checkVolume(for: attempt.destination)) != nil,
              let file = try? FileHandle(forReadingFrom: attempt.destination) else { return nil }
        defer { try? file.close() }
        var digest = SHA256()
        do {
            while let block = try file.read(upToCount: 256 * 1024), !block.isEmpty {
                digest.update(data: block)
            }
            return Data(digest.finalize()) == attempt.digest ? attempt.destination : nil
        } catch {
            return nil
        }
    }
}
