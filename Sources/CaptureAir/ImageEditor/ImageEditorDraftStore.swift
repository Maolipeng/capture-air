import CaptureAirCore
import CoreGraphics
import Foundation

/// Stores metadata atomically and reuses the source PNG until the underlying image changes.
final class ImageEditorDraftStore: @unchecked Sendable {
    struct Entry: Codable, Identifiable, Sendable {
        let id: UUID
        let title: String
        let sourceAssetID: UUID?
        let modifiedAt: Date
    }

    private struct Record: Codable {
        let entry: Entry
        let imageFile: String
        let sourceScale: CGFloat
        let sourceAppName: String?
        let sourceAppVersion: String?
        let capturedAt: Date?
        let provenance: ImageDocument.Provenance
        let hasPixelMutation: Bool
        let state: ImageDocument.State
    }

    private let root: URL
    private let queue = DispatchQueue(label: "com.captureair.editor-drafts", qos: .utility)
    private var sources: [UUID: (CGImage, String)] = [:]

    init(root: URL = LibraryStore.defaultRootDirectory().appending(path: "drafts", directoryHint: .isDirectory)) {
        self.root = root
    }

    func entries() -> [Entry] {
        queue.sync {
            let directories = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
            return directories.compactMap { directory -> Entry? in
                guard let id = UUID(uuidString: directory.lastPathComponent),
                      let record = try? readRecord(id), record.entry.id == id else { return nil }
                return record.entry
            }.sorted { $0.modifiedAt > $1.modifiedAt }
        }
    }

    func load(_ id: UUID) throws -> (entry: Entry, document: ImageDocument) {
        try queue.sync {
            let record = try readRecord(id)
            let file = URL(fileURLWithPath: record.imageFile)
            guard record.entry.id == id, file.pathExtension == "png",
                  record.imageFile == file.lastPathComponent,
                  UUID(uuidString: file.deletingPathExtension().lastPathComponent) != nil else {
                throw CaptureError.invalidImage
            }
            let image = try ImageDocument.loadNormalizedImage(from: directory(id).appending(path: record.imageFile))
            sources[id] = (image, record.imageFile)
            let document = ImageDocument(
                id: id, sourceImage: image, sourceScale: record.sourceScale,
                sourceAppName: record.sourceAppName, sourceAppVersion: record.sourceAppVersion,
                capturedAt: record.capturedAt, provenance: record.provenance, hasPixelMutation: record.hasPixelMutation,
                state: record.state
            )
            return (record.entry, document)
        }
    }

    func save(_ document: ImageDocument, title: String, sourceAssetID: UUID?) throws {
        try queue.sync { try write(document, title: title, sourceAssetID: sourceAssetID) }
    }

    func enqueueSave(_ document: ImageDocument, title: String, sourceAssetID: UUID?,
                     onError: @escaping @MainActor @Sendable (any Error) -> Void) {
        queue.async { [self] in
            do { try write(document, title: title, sourceAssetID: sourceAssetID) }
            catch {
                let failure = error
                DispatchQueue.main.async { onError(failure) }
            }
        }
    }

    func discard(_ id: UUID) throws {
        try queue.sync {
            sources.removeValue(forKey: id)
            do { try FileManager.default.removeItem(at: directory(id)) }
            catch let error as CocoaError where error.code == .fileNoSuchFile {}
        }
    }

    func releaseSource(_ id: UUID) {
        queue.async { [self] in sources.removeValue(forKey: id) }
    }

    private func directory(_ id: UUID) -> URL {
        root.appending(path: id.uuidString, directoryHint: .isDirectory)
    }

    private func readRecord(_ id: UUID) throws -> Record {
        let bytes = try Data(contentsOf: directory(id).appending(path: "state.json"))
        return try JSONDecoder().decode(Record.self, from: bytes)
    }

    private func write(_ document: ImageDocument, title: String, sourceAssetID: UUID?) throws {
        let id = document.id
        let fm = FileManager.default
        let folder = directory(id)
        try fm.createDirectory(at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try fm.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])

        let imageFile: String
        let newImage: Bool
        if let (cached, file) = sources[id], cached === document.sourceImage,
           fm.fileExists(atPath: folder.appending(path: file).path) {
            imageFile = file
            newImage = false
        } else {
            imageFile = "\(UUID().uuidString).png"
            newImage = true
        }

        let imageURL = folder.appending(path: imageFile)
        let record = Record(entry: Entry(id: id, title: title, sourceAssetID: sourceAssetID, modifiedAt: .now),
                            imageFile: imageFile, sourceScale: document.sourceScale, sourceAppName: document.sourceAppName,
                            sourceAppVersion: document.sourceAppVersion, capturedAt: document.capturedAt,
                            provenance: document.provenance, hasPixelMutation: document.hasPixelMutation, state: document.state)
        do {
            if newImage {
                try ImageDocument.pngData(document.sourceImage).write(to: imageURL, options: .atomic)
            }
            try JSONEncoder().encode(record).write(to: folder.appending(path: "state.json"), options: .atomic)
        } catch {
            if newImage { try? fm.removeItem(at: imageURL) }
            throw error
        }
        sources[id] = (document.sourceImage, imageFile)
        if let files = try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) {
            for obsolete in files where obsolete.pathExtension == "png" && obsolete.lastPathComponent != imageFile {
                try? fm.removeItem(at: obsolete)
            }
        }
    }
}
