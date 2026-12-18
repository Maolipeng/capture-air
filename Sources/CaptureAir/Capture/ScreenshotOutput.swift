import CaptureAirCore
import CoreGraphics
import Foundation

final class ScreenshotOutput: Sendable {
    private let queue = DispatchQueue(label: "com.captureair.screenshot-archive", qos: .utility)

    struct Archive: Sendable {
        let asset: LibraryAsset
        let kitItem: ProjectKitItem?
        let warning: String?
    }

    struct Delivery: Sendable {
        let archive: Archive?
        let dragFile: QuickOverlayDragFile?
        let savedURL: URL?
        let saveError: String?
        let archiveError: String?
    }

    func deliver(
        _ image: CGImage, png: Data, document: ImageDocument?, title: String,
        store: LibraryStore?, kitID: UUID?, shouldArchive: Bool,
        savedURL: URL?, saveDirectory: URL?, saveFormat: ExportFormat, needsDragFile: Bool,
        completion: @escaping @MainActor @Sendable (Delivery) -> Void
    ) {
        queue.async {
            var archive: Archive?
            var saveError: String?
            var archiveError: String?
            var outputURL = savedURL
            if let saveDirectory {
                do {
                    let data = saveFormat == .png ? png : try ImageDocument.encode(image, format: saveFormat)
                    outputURL = try Self.save(data, in: saveDirectory, baseName: title, extension: saveFormat.fileExtension)
                } catch {
                    saveError = MediaExportFile.failureMessage(error)
                }
            }
            if shouldArchive, let store {
                do {
                    archive = try Self.archive(
                        image, kind: .screenshot, title: title, appName: document?.sourceAppName,
                        document: document, png: png, store: store, kitID: kitID
                    )
                } catch {
                    archiveError = error.localizedDescription
                }
            } else if shouldArchive {
                archiveError = L10n.t("本地资料库不可用。", "Local library is unavailable.")
            }
            let dragFile: QuickOverlayDragFile? = {
                guard needsDragFile else { return nil }
                if let outputURL { return QuickOverlayDragFile(url: outputURL) }
                if let asset = archive?.asset, let store {
                    let url = store.assetURL(for: asset)
                    if FileManager.default.fileExists(atPath: url.path) { return QuickOverlayDragFile(url: url) }
                }
                let url = FileManager.default.temporaryDirectory.appending(path: "capture-air-drag-\(UUID()).png")
                guard (try? png.write(to: url, options: .atomic)) != nil else { return nil }
                return QuickOverlayDragFile(url: url, ownsFile: true)
            }()
            let result = Delivery(archive: archive, dragFile: dragFile, savedURL: outputURL,
                                  saveError: saveError, archiveError: archiveError)
            DispatchQueue.main.async { completion(result) }
        }
    }

    func flush() {
        queue.sync {}
    }

    static func archive(
        _ image: CGImage, kind: AssetKind, title: String, appName: String?,
        document: ImageDocument?, png: Data? = nil, store: LibraryStore,
        kitID: UUID?, replacingKitAssetID: UUID? = nil
    ) throws -> Archive {
        let asset = try store.recordImageAsset(
            image: image, kind: kind, title: title, sourceApp: appName,
            encodedPNG: png, pruneAfterWrite: false
        )
        defer { store.pruneHistory() }
        var warning: String?
        if let document, document.hasNonDestructiveEdits {
            do {
                try store.saveEditableDocument(document, forAssetID: asset.id)
            } catch {
                warning = L10n.t("成品已入库，可编辑底图保存失败。", "Saved to History, but the editable original could not be saved.")
            }
        }
        var kitItem: ProjectKitItem?
        if let kitID {
            do {
                kitItem = try store.addAssetToProjectKit(
                    kitID: kitID, assetID: asset.id, replacingAssetID: replacingKitAssetID
                )
            } catch {
                warning = L10n.t("截图已入库，加入物料集失败。", "Saved to History, but could not add it to the project kit.")
            }
        }
        return Archive(asset: asset, kitItem: kitItem, warning: warning)
    }

    static func save(_ data: Data, in directory: URL, baseName: String, extension fileExtension: String) throws -> URL {
        let fm = FileManager.default
        try MediaExportFile.checkVolume(for: directory)
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        let staged = directory.appending(path: ".capture-air-\(UUID()).\(fileExtension)")
        defer { try? fm.removeItem(at: staged) }
        try Task.checkCancellation()
        try data.write(to: staged)
        var url = directory.appending(path: "\(baseName).\(fileExtension)")
        var suffix = 2
        while true {
            try Task.checkCancellation()
            do {
                try MediaExportFile.publish(staged, to: url, overwrite: false)
                return url
            } catch let error as CocoaError where error.code == .fileWriteFileExists {
                url = directory.appending(path: "\(baseName)-\(suffix).\(fileExtension)")
                suffix += 1
            }
        }
    }

    static func saveFile(from sourceURL: URL, in directory: URL, baseName: String, extension fileExtension: String) throws -> URL {
        let fm = FileManager.default
        try MediaExportFile.checkVolume(for: directory)
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        let staged = directory.appending(path: ".capture-air-\(UUID()).\(fileExtension)")
        defer { try? fm.removeItem(at: staged) }
        try Task.checkCancellation()
        try fm.copyItem(at: sourceURL, to: staged)
        var url = directory.appending(path: "\(baseName).\(fileExtension)")
        var suffix = 2
        while true {
            try Task.checkCancellation()
            do {
                try MediaExportFile.publish(staged, to: url, overwrite: false)
                return url
            } catch let error as CocoaError where error.code == .fileWriteFileExists {
                url = directory.appending(path: "\(baseName)-\(suffix).\(fileExtension)")
                suffix += 1
            }
        }
    }
}
