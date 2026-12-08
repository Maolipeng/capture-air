import CoreGraphics
import Foundation

extension LibraryStore {
    public func editableImageURL(for assetID: UUID) -> URL {
        editableDirectory.appending(path: "\(assetID.uuidString).orig.png")
    }

    public func editableStateURL(for assetID: UUID) -> URL {
        editableDirectory.appending(path: "\(assetID.uuidString).state.json")
    }

    private struct EditableDocumentEnvelope: Codable, Sendable {
        let sourceScale: CGFloat
        let sourceAppName: String?
        let sourceAppVersion: String?
        let state: ImageDocument.State
    }

    /// Saves a non-destructive editable sidecar (clean source pixels + live vector annotation & beautify state)
    /// so a historical screenshot can be reopened later with all annotations editable.
    public func saveEditableDocument(_ document: ImageDocument, forAssetID assetID: UUID) throws {
        let compact = document.compactedForPersistence()
        let origPNG = try ImageDocument.pngData(compact.sourceImage)
        let envelope = EditableDocumentEnvelope(
            sourceScale: compact.sourceScale,
            sourceAppName: compact.sourceAppName,
            sourceAppVersion: compact.sourceAppVersion,
            state: compact.state
        )
        let encoder = JSONEncoder()
        let stateData = try encoder.encode(envelope)

        let fm = FileManager.default
        let stagedPNG = stagingDirectory.appending(path: "\(assetID.uuidString).orig.png")
        let stagedJSON = stagingDirectory.appending(path: "\(assetID.uuidString).state.json")
        let finalPNG = editableImageURL(for: assetID)
        let finalJSON = editableStateURL(for: assetID)

        do {
            try origPNG.write(to: stagedPNG, options: .atomic)
            try stateData.write(to: stagedJSON, options: .atomic)
            if fm.fileExists(atPath: finalPNG.path) { try? fm.removeItem(at: finalPNG) }
            if fm.fileExists(atPath: finalJSON.path) { try? fm.removeItem(at: finalJSON) }
            try fm.moveItem(at: stagedPNG, to: finalPNG)
            try fm.moveItem(at: stagedJSON, to: finalJSON)
            updateAuxiliarySize(for: assetID)
        } catch {
            try? fm.removeItem(at: stagedPNG)
            try? fm.removeItem(at: stagedJSON)
            throw LibraryStoreError.fileWriteFailed(error.localizedDescription)
        }
    }

    public func hasEditableDocument(forAssetID assetID: UUID) -> Bool {
        let fm = FileManager.default
        return fm.fileExists(atPath: editableImageURL(for: assetID).path)
            && fm.fileExists(atPath: editableStateURL(for: assetID).path)
    }

    /// Loads the non-destructive editable `ImageDocument` for an asset if one was persisted.
    public func loadEditableDocument(forAssetID assetID: UUID) -> ImageDocument? {
        let imgURL = editableImageURL(for: assetID)
        let stateURL = editableStateURL(for: assetID)
        guard let stateData = try? Data(contentsOf: stateURL),
              let envelope = try? JSONDecoder().decode(EditableDocumentEnvelope.self, from: stateData),
              let sourceImage = try? ImageDocument.loadNormalizedImage(from: imgURL) else {
            return nil
        }
        return ImageDocument(
            id: assetID,
            sourceImage: sourceImage,
            sourceScale: envelope.sourceScale,
            sourceAppName: envelope.sourceAppName,
            sourceAppVersion: envelope.sourceAppVersion,
            state: envelope.state
        )
    }

    func removeEditableFiles(for assetID: UUID) {
        try? FileManager.default.removeItem(at: editableImageURL(for: assetID))
        try? FileManager.default.removeItem(at: editableStateURL(for: assetID))
    }
}
