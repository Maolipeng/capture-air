import CaptureAirCore
import CoreGraphics
import Foundation

enum ScreenshotOutput {
    struct Archive: Sendable {
        let asset: LibraryAsset
        let kitItem: ProjectKitItem?
        let warning: String?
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
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        let staged = directory.appending(path: ".capture-air-\(UUID()).\(fileExtension)")
        defer { try? fm.removeItem(at: staged) }
        // Stage privately so interrupted writes never expose a partial final image.
        guard fm.createFile(atPath: staged.path, contents: nil, attributes: [.posixPermissions: 0o600]) else {
            throw CocoaError(.fileWriteUnknown)
        }
        try data.write(to: staged)
        var url = directory.appending(path: "\(baseName).\(fileExtension)")
        var suffix = 2
        while true {
            do {
                try fm.moveItem(at: staged, to: url)
                return url
            } catch let error as CocoaError where error.code == .fileWriteFileExists {
                url = directory.appending(path: "\(baseName)-\(suffix).\(fileExtension)")
                suffix += 1
            }
        }
    }
}
