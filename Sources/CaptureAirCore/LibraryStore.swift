import CoreGraphics
import CryptoKit
import Foundation
import ImageIO
import SQLite3
import UniformTypeIdentifiers

public enum AssetKind: String, Codable, CaseIterable, Sendable, Identifiable {
    case screenshot
    case scrolling
    case recording
    case collage
    case imported

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .screenshot: L10n.t("截图", "Screenshot")
        case .scrolling: L10n.t("长截图", "Scroll")
        case .recording: L10n.t("录屏", "Recording")
        case .collage: L10n.t("拼图", "Collage")
        case .imported: L10n.t("导入", "Imported")
        }
    }
}

public struct LibraryAsset: Identifiable, Equatable, Sendable {
    public let id: UUID
    public let kind: AssetKind
    public var title: String
    public let fileName: String
    public let width: Int
    public let height: Int
    public let durationSeconds: Double
    public let byteSize: Int64
    public let sourceApp: String?
    public var ocrText: String?
    public let createdAt: Date

    public init(
        id: UUID = UUID(),
        kind: AssetKind,
        title: String,
        fileName: String,
        width: Int,
        height: Int,
        durationSeconds: Double = 0,
        byteSize: Int64,
        sourceApp: String?,
        ocrText: String? = nil,
        createdAt: Date = .now
    ) {
        self.id = id
        self.kind = kind
        self.title = title
        self.fileName = fileName
        self.width = width
        self.height = height
        self.durationSeconds = durationSeconds
        self.byteSize = byteSize
        self.sourceApp = sourceApp
        self.ocrText = ocrText
        self.createdAt = createdAt
    }
}

public enum ClipboardItemKind: String, Codable, Sendable {
    case text
    case image
}

public struct ClipboardEntry: Identifiable, Equatable, Sendable {
    public let id: UUID
    public let kind: ClipboardItemKind
    public let contentHash: String
    public let textContent: String?
    public let fileName: String?
    public let byteSize: Int64
    public let createdAt: Date
    public let isPinned: Bool

    public init(
        id: UUID = UUID(),
        kind: ClipboardItemKind,
        contentHash: String,
        textContent: String?,
        fileName: String?,
        byteSize: Int64,
        createdAt: Date = .now,
        isPinned: Bool = false
    ) {
        self.id = id
        self.kind = kind
        self.contentHash = contentHash
        self.textContent = textContent
        self.fileName = fileName
        self.byteSize = byteSize
        self.createdAt = createdAt
        self.isPinned = isPinned
    }
}

/// Smart pure-text helpers for clipboard quick actions (single-line join, JSON pretty-print, URL detection).
public enum ClipboardTextTransform {
    /// Merges multi-line text (e.g. broken lines copied from PDFs or web pages) into a clean single line.
    public static func collapseLineBreaks(_ text: String) -> String {
        let parts = text
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        return parts.joined(separator: " ")
    }

    /// Pretty-prints valid JSON objects or arrays; returns nil if the input is not JSON.
    public static func prettyPrintedJSON(_ text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (trimmed.hasPrefix("{") && trimmed.hasSuffix("}"))
                || (trimmed.hasPrefix("[") && trimmed.hasSuffix("]")),
              let data = trimmed.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data, options: []),
              let pretty = try? JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted, .sortedKeys]) else {
            return nil
        }
        return String(data: pretty, encoding: .utf8)
    }

    /// Detects if the text is a single valid http/https URL.
    public static func detectedWebURL(_ text: String) -> URL? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.contains(where: \.isWhitespace),
              let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased(),
              (scheme == "http" || scheme == "https"),
              url.host != nil else {
            return nil
        }
        return url
    }
}

public enum StashItemKind: String, Codable, Sendable {
    case assetRef
    case note
    case fileBookmark

    public var title: String {
        switch self {
        case .assetRef: L10n.t("图片素材", "Image Asset")
        case .note: L10n.t("便签", "Note")
        case .fileBookmark: L10n.t("文件引用", "File Bookmark")
        }
    }
}

public struct StashEntry: Identifiable, Equatable, Sendable {
    public let id: UUID
    public let kind: StashItemKind
    public var title: String
    public let assetID: UUID?
    public var noteText: String?
    public var bookmarkData: Data?
    public var filePathHint: String?
    public var sortOrder: Int
    public let createdAt: Date

    public init(
        id: UUID = UUID(),
        kind: StashItemKind,
        title: String,
        assetID: UUID? = nil,
        noteText: String? = nil,
        bookmarkData: Data? = nil,
        filePathHint: String? = nil,
        sortOrder: Int = 0,
        createdAt: Date = .now
    ) {
        self.id = id
        self.kind = kind
        self.title = title
        self.assetID = assetID
        self.noteText = noteText
        self.bookmarkData = bookmarkData
        self.filePathHint = filePathHint
        self.sortOrder = sortOrder
        self.createdAt = createdAt
    }
}

public struct StorageStats: Sendable, Equatable {
    public let historyCount: Int
    public let historyBytes: Int64
    public let clipboardCount: Int
    public let clipboardBytes: Int64
    public let stashCount: Int

    public init(historyCount: Int, historyBytes: Int64, clipboardCount: Int, clipboardBytes: Int64, stashCount: Int) {
        self.historyCount = historyCount
        self.historyBytes = historyBytes
        self.clipboardCount = clipboardCount
        self.clipboardBytes = clipboardBytes
        self.stashCount = stashCount
    }
}

public struct RetentionPolicy: Sendable {
    public var historyMaxAgeDays: Int
    public var historyMaxBytes: Int64
    public var clipboardMaxAgeDays: Int
    public var clipboardMaxCount: Int
    public var clipboardMaxBytes: Int64

    public init(
        historyMaxAgeDays: Int = 30,
        historyMaxBytes: Int64 = 1_073_741_824, // 1 GB
        clipboardMaxAgeDays: Int = 7,
        clipboardMaxCount: Int = 200,
        clipboardMaxBytes: Int64 = 134_217_728 // 128 MB
    ) {
        self.historyMaxAgeDays = historyMaxAgeDays
        self.historyMaxBytes = historyMaxBytes
        self.clipboardMaxAgeDays = clipboardMaxAgeDays
        self.clipboardMaxCount = clipboardMaxCount
        self.clipboardMaxBytes = clipboardMaxBytes
    }
}

public enum LibraryStoreError: LocalizedError, Sendable {
    case openFailed(String)
    case sqlFailed(String)
    case fileWriteFailed(String)

    public var errorDescription: String? {
        switch self {
        case .openFailed(let msg): L10n.t("无法打开本地资料库：\(msg)", "Unable to open local library: \(msg)")
        case .sqlFailed(let msg): L10n.t("资料库操作失败：\(msg)", "Library operation failed: \(msg)")
        case .fileWriteFailed(let msg): L10n.t("无法写入素材文件：\(msg)", "Unable to write asset file: \(msg)")
        }
    }
}

private let SQLITE_TRANSIENT = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

/// Local SQLite metadata & managed asset store with atomic staging and reference-counted retention.
public final class LibraryStore: @unchecked Sendable {
    public let rootDirectory: URL
    public let assetsDirectory: URL
    public let clipboardDirectory: URL
    public let thumbnailsDirectory: URL
    public let editableDirectory: URL
    public let stagingDirectory: URL

    private let dbURL: URL
    private let lock = NSLock()
    private var db: OpaquePointer?

    public static func defaultRootDirectory() -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base.appending(path: "CaptureAir", directoryHint: .isDirectory)
    }

    public init(rootDirectory: URL = LibraryStore.defaultRootDirectory(), reconcileOnInit: Bool = true) throws {
        self.rootDirectory = rootDirectory
        self.assetsDirectory = rootDirectory.appending(path: "assets", directoryHint: .isDirectory)
        self.clipboardDirectory = rootDirectory.appending(path: "clipboard", directoryHint: .isDirectory)
        self.thumbnailsDirectory = rootDirectory.appending(path: "thumbnails", directoryHint: .isDirectory)
        self.editableDirectory = rootDirectory.appending(path: "editable", directoryHint: .isDirectory)
        self.stagingDirectory = rootDirectory.appending(path: "staging", directoryHint: .isDirectory)
        self.dbURL = rootDirectory.appending(path: "library.sqlite")

        let fm = FileManager.default
        for dir in [rootDirectory, assetsDirectory, clipboardDirectory, thumbnailsDirectory, editableDirectory, stagingDirectory] {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        try openAndMigrate()
        if reconcileOnInit {
            reconcileStorage()
        }
    }

    deinit {
        if let db { sqlite3_close(db) }
    }

    // MARK: - Paths

    public func assetURL(for asset: LibraryAsset) -> URL {
        assetsDirectory.appending(path: asset.fileName)
    }

    public func thumbnailURL(for assetID: UUID) -> URL {
        thumbnailsDirectory.appending(path: "\(assetID.uuidString).jpg")
    }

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

    private func removeEditableFiles(for assetID: UUID) {
        try? FileManager.default.removeItem(at: editableImageURL(for: assetID))
        try? FileManager.default.removeItem(at: editableStateURL(for: assetID))
    }

    public func clipboardFileURL(for entry: ClipboardEntry) -> URL? {
        entry.fileName.map { clipboardDirectory.appending(path: $0) }
    }

    // MARK: - History Assets

    @discardableResult
    public func recordImageAsset(
        image: CGImage,
        kind: AssetKind,
        title: String,
        sourceApp: String?,
        ocrText: String? = nil,
        policy: RetentionPolicy = RetentionPolicy(),
        encodedPNG: Data? = nil,
        pruneAfterWrite: Bool = true
    ) throws -> LibraryAsset {
        let png = try encodedPNG ?? ImageDocument.pngData(image)
        let id = UUID()
        let fileName = "\(id.uuidString).png"
        let staged = stagingDirectory.appending(path: fileName)
        let finalURL = assetsDirectory.appending(path: fileName)

        do {
            try png.write(to: staged, options: .atomic)
            try FileManager.default.moveItem(at: staged, to: finalURL)
        } catch {
            try? FileManager.default.removeItem(at: staged)
            throw LibraryStoreError.fileWriteFailed(error.localizedDescription)
        }

        // Generate the compact thumbnail on the caller's archive queue.
        writeThumbnail(from: image, assetID: id)

        let asset = LibraryAsset(
            id: id,
            kind: kind,
            title: title,
            fileName: fileName,
            width: image.width,
            height: image.height,
            durationSeconds: 0,
            byteSize: Int64(png.count),
            sourceApp: sourceApp,
            ocrText: ocrText,
            createdAt: .now
        )

        try withLock {
            let sql = """
                INSERT INTO assets (id, kind, title, file_name, width, height, duration_seconds, byte_size, source_app, ocr_text, created_at)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?);
            """
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
                throw lastError()
            }
            defer { sqlite3_finalize(stmt) }
            bindText(stmt, 1, asset.id.uuidString)
            bindText(stmt, 2, asset.kind.rawValue)
            bindText(stmt, 3, asset.title)
            bindText(stmt, 4, asset.fileName)
            sqlite3_bind_int(stmt, 5, Int32(asset.width))
            sqlite3_bind_int(stmt, 6, Int32(asset.height))
            sqlite3_bind_double(stmt, 7, asset.durationSeconds)
            sqlite3_bind_int64(stmt, 8, asset.byteSize)
            bindOptionalText(stmt, 9, asset.sourceApp)
            bindOptionalText(stmt, 10, asset.ocrText)
            sqlite3_bind_double(stmt, 11, asset.createdAt.timeIntervalSince1970)
            guard sqlite3_step(stmt) == SQLITE_DONE else {
                try? FileManager.default.removeItem(at: finalURL)
                throw lastError()
            }
        }

        updateAuxiliarySize(for: id)
        if pruneAfterWrite { pruneHistory(policy: policy) }
        return asset
    }

    @discardableResult
    public func recordVideoAsset(
        sourceURL: URL,
        title: String,
        width: Int,
        height: Int,
        durationSeconds: Double,
        sourceApp: String?,
        thumbnailImage: CGImage? = nil,
        policy: RetentionPolicy = RetentionPolicy()
    ) throws -> LibraryAsset {
        let id = UUID()
        let ext = sourceURL.pathExtension.isEmpty ? "mp4" : sourceURL.pathExtension
        let fileName = "\(id.uuidString).\(ext)"
        let staged = stagingDirectory.appending(path: fileName)
        let finalURL = assetsDirectory.appending(path: fileName)

        do {
            try FileManager.default.copyItem(at: sourceURL, to: staged)
            try FileManager.default.moveItem(at: staged, to: finalURL)
        } catch {
            try? FileManager.default.removeItem(at: staged)
            throw LibraryStoreError.fileWriteFailed(error.localizedDescription)
        }

        if let thumbnailImage {
            writeThumbnail(from: thumbnailImage, assetID: id)
        }

        let attrs = try? FileManager.default.attributesOfItem(atPath: finalURL.path)
        let byteSize = (attrs?[.size] as? NSNumber)?.int64Value ?? 0
        let asset = LibraryAsset(
            id: id,
            kind: .recording,
            title: title,
            fileName: fileName,
            width: width,
            height: height,
            durationSeconds: durationSeconds,
            byteSize: byteSize,
            sourceApp: sourceApp,
            ocrText: nil,
            createdAt: .now
        )

        try withLock {
            let sql = """
                INSERT INTO assets (id, kind, title, file_name, width, height, duration_seconds, byte_size, source_app, ocr_text, created_at)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?);
            """
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { throw lastError() }
            defer { sqlite3_finalize(stmt) }
            bindText(stmt, 1, asset.id.uuidString)
            bindText(stmt, 2, asset.kind.rawValue)
            bindText(stmt, 3, asset.title)
            bindText(stmt, 4, asset.fileName)
            sqlite3_bind_int(stmt, 5, Int32(asset.width))
            sqlite3_bind_int(stmt, 6, Int32(asset.height))
            sqlite3_bind_double(stmt, 7, asset.durationSeconds)
            sqlite3_bind_int64(stmt, 8, asset.byteSize)
            bindOptionalText(stmt, 9, asset.sourceApp)
            bindOptionalText(stmt, 10, asset.ocrText)
            sqlite3_bind_double(stmt, 11, asset.createdAt.timeIntervalSince1970)
            guard sqlite3_step(stmt) == SQLITE_DONE else {
                try? FileManager.default.removeItem(at: finalURL)
                throw lastError()
            }
        }

        updateAuxiliarySize(for: id)
        pruneHistory(policy: policy)
        return asset
    }

    public func fetchAssets(search: String = "", kind: AssetKind? = nil, limit: Int = 200) throws -> [LibraryAsset] {
        try withLock {
            var clauses: [String] = []
            if kind != nil { clauses.append("kind = ?") }
            let trimmed = search.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                clauses.append("(title LIKE ? OR IFNULL(source_app, '') LIKE ? OR IFNULL(ocr_text, '') LIKE ?)")
            }
            let whereSQL = clauses.isEmpty ? "" : "WHERE " + clauses.joined(separator: " AND ")
            let sql = """
                SELECT id, kind, title, file_name, width, height, duration_seconds, byte_size, source_app, ocr_text, created_at
                FROM assets \(whereSQL)
                ORDER BY created_at DESC LIMIT ?;
            """
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { throw lastError() }
            defer { sqlite3_finalize(stmt) }

            var idx: Int32 = 1
            if let kind {
                bindText(stmt, idx, kind.rawValue)
                idx += 1
            }
            if !trimmed.isEmpty {
                let pattern = "%\(trimmed)%"
                bindText(stmt, idx, pattern); idx += 1
                bindText(stmt, idx, pattern); idx += 1
                bindText(stmt, idx, pattern); idx += 1
            }
            sqlite3_bind_int(stmt, idx, Int32(limit))

            var results: [LibraryAsset] = []
            while sqlite3_step(stmt) == SQLITE_ROW {
                if let asset = readAssetRow(stmt) { results.append(asset) }
            }
            return results
        }
    }

    public func fetchAsset(id: UUID) throws -> LibraryAsset? {
        try withLock {
            let sql = """
                SELECT id, kind, title, file_name, width, height, duration_seconds, byte_size, source_app, ocr_text, created_at
                FROM assets WHERE id = ? LIMIT 1;
            """
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { throw lastError() }
            defer { sqlite3_finalize(stmt) }
            bindText(stmt, 1, id.uuidString)
            guard sqlite3_step(stmt) == SQLITE_ROW else { return nil }
            return readAssetRow(stmt)
        }
    }

    public func updateAssetOCR(id: UUID, text: String) throws {
        try withLock {
            let sql = "UPDATE assets SET ocr_text = ? WHERE id = ?;"
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { throw lastError() }
            defer { sqlite3_finalize(stmt) }
            bindText(stmt, 1, text)
            bindText(stmt, 2, id.uuidString)
            guard sqlite3_step(stmt) == SQLITE_DONE else { throw lastError() }
        }
    }

    public func deleteAsset(id: UUID, forceRemoveFromStash: Bool = false) throws {
        try withLock {
            if !forceRemoveFromStash && isAssetProtectedLocked(id: id) {
                // Keep file intact if held in Stash or any Project Kit; caller can explicitly force-delete if desired.
                return
            }
            if forceRemoveFromStash {
                try executeLocked("DELETE FROM stash_items WHERE asset_id = '\(id.uuidString)';")
                try executeLocked("DELETE FROM project_kit_items WHERE asset_id = '\(id.uuidString)';")
            }
            if let fileName = assetFileNameLocked(id: id) {
                try? FileManager.default.removeItem(at: assetsDirectory.appending(path: fileName))
                try? FileManager.default.removeItem(at: thumbnailURL(for: id))
                removeEditableFiles(for: id)
            }
            let sql = "DELETE FROM assets WHERE id = ?;"
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { throw lastError() }
            defer { sqlite3_finalize(stmt) }
            bindText(stmt, 1, id.uuidString)
            guard sqlite3_step(stmt) == SQLITE_DONE else { throw lastError() }
        }
    }

    /// Removes unreferenced history entries while preserving assets actively held in the Stash (晾衣架) or Project Kits (项目物料集).
    public func clearUnreferencedHistory() throws {
        try withLock {
            let protectedClause = """
                id NOT IN (SELECT asset_id FROM stash_items WHERE asset_id IS NOT NULL)
                AND id NOT IN (SELECT asset_id FROM project_kit_items WHERE asset_id IS NOT NULL)
            """
            let sql = "SELECT id, file_name FROM assets WHERE \(protectedClause);"
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { throw lastError() }
            var toDelete: [(String, String)] = []
            while sqlite3_step(stmt) == SQLITE_ROW {
                if let id = columnText(stmt, 0), let file = columnText(stmt, 1) {
                    toDelete.append((id, file))
                }
            }
            sqlite3_finalize(stmt)

            try executeLocked("BEGIN IMMEDIATE TRANSACTION;")
            do {
                try executeLocked("DELETE FROM assets WHERE \(protectedClause);")
                try executeLocked("COMMIT;")
            } catch {
                try? executeLocked("ROLLBACK;")
                throw error
            }
            for (idStr, file) in toDelete {
                try? FileManager.default.removeItem(at: assetsDirectory.appending(path: file))
                if let uuid = UUID(uuidString: idStr) {
                    try? FileManager.default.removeItem(at: thumbnailURL(for: uuid))
                    removeEditableFiles(for: uuid)
                }
            }
        }
    }

    public func pruneHistory(policy: RetentionPolicy = RetentionPolicy(), now: Date = .now) {
        lock.lock()
        defer { lock.unlock() }
        let cutoff = now.addingTimeInterval(-Double(policy.historyMaxAgeDays) * 86_400).timeIntervalSince1970
        let sql = """
            SELECT id, file_name, byte_size + MAX(0, auxiliary_byte_size), created_at FROM assets
            WHERE id NOT IN (SELECT asset_id FROM stash_items WHERE asset_id IS NOT NULL)
              AND id NOT IN (SELECT asset_id FROM project_kit_items WHERE asset_id IS NOT NULL)
            ORDER BY created_at DESC;
        """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return }
        var totalBytes: Int64 = 0
        var victims: [(String, String)] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            guard let id = columnText(stmt, 0), let file = columnText(stmt, 1) else { continue }
            let size = sqlite3_column_int64(stmt, 2)
            let created = sqlite3_column_double(stmt, 3)
            if created < cutoff || totalBytes + size > policy.historyMaxBytes {
                victims.append((id, file))
            } else {
                totalBytes += size
            }
        }
        sqlite3_finalize(stmt)

        for (idStr, file) in victims {
            _ = try? executeLocked("DELETE FROM assets WHERE id = '\(idStr)';")
            try? FileManager.default.removeItem(at: assetsDirectory.appending(path: file))
            if let uuid = UUID(uuidString: idStr) {
                try? FileManager.default.removeItem(at: thumbnailURL(for: uuid))
                removeEditableFiles(for: uuid)
            }
        }
    }

    // MARK: - Clipboard History

    @discardableResult
    public func recordClipboardText(_ text: String, policy: RetentionPolicy = RetentionPolicy()) throws -> ClipboardEntry {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw LibraryStoreError.sqlFailed("Empty text") }
        let hash = sha256Hex(Data(text.utf8))
        let now = Date()

        let entry = try withLock { () -> ClipboardEntry in
            // Deduplicate by content hash: bump timestamp if already present.
            if let existing = fetchClipboardByHashLocked(hash) {
                let sql = "UPDATE clipboard_items SET created_at = ? WHERE id = ?;"
                var stmt: OpaquePointer?
                if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK {
                    sqlite3_bind_double(stmt, 1, now.timeIntervalSince1970)
                    bindText(stmt, 2, existing.id.uuidString)
                    sqlite3_step(stmt)
                    sqlite3_finalize(stmt)
                }
                return ClipboardEntry(
                    id: existing.id, kind: .text, contentHash: hash,
                    textContent: text, fileName: nil, byteSize: Int64(text.utf8.count),
                    createdAt: now, isPinned: existing.isPinned
                )
            }

            let entry = ClipboardEntry(
                kind: .text, contentHash: hash, textContent: text,
                fileName: nil, byteSize: Int64(text.utf8.count), createdAt: now
            )
            try insertClipboardLocked(entry)
            return entry
        }
        pruneClipboard(policy: policy)
        return entry
    }

    @discardableResult
    public func recordClipboardImage(pngData: Data, policy: RetentionPolicy = RetentionPolicy()) throws -> ClipboardEntry {
        let hash = sha256Hex(pngData)
        let now = Date()

        let entry = try withLock { () -> ClipboardEntry in
            if let existing = fetchClipboardByHashLocked(hash) {
                let sql = "UPDATE clipboard_items SET created_at = ? WHERE id = ?;"
                var stmt: OpaquePointer?
                if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK {
                    sqlite3_bind_double(stmt, 1, now.timeIntervalSince1970)
                    bindText(stmt, 2, existing.id.uuidString)
                    sqlite3_step(stmt)
                    sqlite3_finalize(stmt)
                }
                return ClipboardEntry(
                    id: existing.id, kind: .image, contentHash: hash,
                    textContent: nil, fileName: existing.fileName, byteSize: Int64(pngData.count),
                    createdAt: now, isPinned: existing.isPinned
                )
            }

            let id = UUID()
            let fileName = "\(id.uuidString).png"
            let staged = stagingDirectory.appending(path: fileName)
            let finalURL = clipboardDirectory.appending(path: fileName)
            do {
                try pngData.write(to: staged, options: .atomic)
                try FileManager.default.moveItem(at: staged, to: finalURL)
            } catch {
                try? FileManager.default.removeItem(at: staged)
                throw LibraryStoreError.fileWriteFailed(error.localizedDescription)
            }

            let entry = ClipboardEntry(
                id: id, kind: .image, contentHash: hash, textContent: nil,
                fileName: fileName, byteSize: Int64(pngData.count), createdAt: now
            )
            try insertClipboardLocked(entry)
            return entry
        }
        pruneClipboard(policy: policy)
        return entry
    }

    public func fetchClipboardEntries(search: String = "", limit: Int = 200) throws -> [ClipboardEntry] {
        try withLock {
            let trimmed = search.trimmingCharacters(in: .whitespacesAndNewlines)
            let sql = trimmed.isEmpty
                ? "SELECT id, kind, content_hash, text_content, file_name, byte_size, created_at, is_pinned FROM clipboard_items ORDER BY is_pinned DESC, created_at DESC LIMIT ?;"
                : "SELECT id, kind, content_hash, text_content, file_name, byte_size, created_at, is_pinned FROM clipboard_items WHERE IFNULL(text_content, '') LIKE ? ORDER BY is_pinned DESC, created_at DESC LIMIT ?;"
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { throw lastError() }
            defer { sqlite3_finalize(stmt) }
            if trimmed.isEmpty {
                sqlite3_bind_int(stmt, 1, Int32(limit))
            } else {
                bindText(stmt, 1, "%\(trimmed)%")
                sqlite3_bind_int(stmt, 2, Int32(limit))
            }
            var items: [ClipboardEntry] = []
            while sqlite3_step(stmt) == SQLITE_ROW {
                if let entry = readClipboardRow(stmt) { items.append(entry) }
            }
            return items
        }
    }

    public func setClipboardPinned(id: UUID, pinned: Bool) throws {
        try withLock {
            let sql = "UPDATE clipboard_items SET is_pinned = ? WHERE id = ?;"
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { throw lastError() }
            defer { sqlite3_finalize(stmt) }
            sqlite3_bind_int(stmt, 1, pinned ? 1 : 0)
            bindText(stmt, 2, id.uuidString)
            guard sqlite3_step(stmt) == SQLITE_DONE else { throw lastError() }
        }
    }

    public func updateClipboardText(id: UUID, text: String) throws {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw LibraryStoreError.sqlFailed("Empty text") }
        let hash = sha256Hex(Data(text.utf8))
        let byteSize = Int64(text.utf8.count)
        let now = Date().timeIntervalSince1970
        try withLock {
            let sql = "UPDATE clipboard_items SET text_content = ?, content_hash = ?, byte_size = ?, created_at = ? WHERE id = ? AND kind = 'text';"
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { throw lastError() }
            defer { sqlite3_finalize(stmt) }
            bindText(stmt, 1, text)
            bindText(stmt, 2, hash)
            sqlite3_bind_int64(stmt, 3, byteSize)
            sqlite3_bind_double(stmt, 4, now)
            bindText(stmt, 5, id.uuidString)
            guard sqlite3_step(stmt) == SQLITE_DONE else { throw lastError() }
        }
    }

    public func deleteClipboardEntry(id: UUID) throws {
        try withLock {
            let q = "SELECT file_name FROM clipboard_items WHERE id = ?;"
            var s: OpaquePointer?
            if sqlite3_prepare_v2(db, q, -1, &s, nil) == SQLITE_OK {
                bindText(s, 1, id.uuidString)
                if sqlite3_step(s) == SQLITE_ROW, let file = columnText(s, 0) {
                    try? FileManager.default.removeItem(at: clipboardDirectory.appending(path: file))
                }
                sqlite3_finalize(s)
            }
            let del = "DELETE FROM clipboard_items WHERE id = ?;"
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, del, -1, &stmt, nil) == SQLITE_OK else { throw lastError() }
            defer { sqlite3_finalize(stmt) }
            bindText(stmt, 1, id.uuidString)
            guard sqlite3_step(stmt) == SQLITE_DONE else { throw lastError() }
        }
    }

    /// Clears unpinned clipboard history while preserving user-pinned snippets.
    public func clearClipboard(includePinned: Bool = false) throws {
        try withLock {
            if includePinned {
                try executeLocked("DELETE FROM clipboard_items;")
                if let files = try? FileManager.default.contentsOfDirectory(at: clipboardDirectory, includingPropertiesForKeys: nil) {
                    for url in files { try? FileManager.default.removeItem(at: url) }
                }
            } else {
                let q = "SELECT file_name FROM clipboard_items WHERE is_pinned = 0 AND file_name IS NOT NULL;"
                var s: OpaquePointer?
                var filesToRemove: [String] = []
                if sqlite3_prepare_v2(db, q, -1, &s, nil) == SQLITE_OK {
                    while sqlite3_step(s) == SQLITE_ROW {
                        if let file = columnText(s, 0) { filesToRemove.append(file) }
                    }
                    sqlite3_finalize(s)
                }
                try executeLocked("DELETE FROM clipboard_items WHERE is_pinned = 0;")
                for file in filesToRemove {
                    try? FileManager.default.removeItem(at: clipboardDirectory.appending(path: file))
                }
            }
        }
    }

    public func pruneClipboard(policy: RetentionPolicy = RetentionPolicy(), now: Date = .now) {
        lock.lock()
        defer { lock.unlock() }
        let cutoff = now.addingTimeInterval(-Double(policy.clipboardMaxAgeDays) * 86_400).timeIntervalSince1970
        let sql = "SELECT id, file_name, byte_size, created_at FROM clipboard_items WHERE is_pinned = 0 ORDER BY created_at DESC;"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return }
        var kept = 0
        var bytes: Int64 = 0
        var victims: [(String, String?)] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            guard let id = columnText(stmt, 0) else { continue }
            let file = columnText(stmt, 1)
            let size = sqlite3_column_int64(stmt, 2)
            let created = sqlite3_column_double(stmt, 3)
            if created < cutoff || kept >= policy.clipboardMaxCount || bytes + size > policy.clipboardMaxBytes {
                victims.append((id, file))
            } else {
                kept += 1
                bytes += size
            }
        }
        sqlite3_finalize(stmt)

        for (idStr, file) in victims {
            _ = try? executeLocked("DELETE FROM clipboard_items WHERE id = '\(idStr)';")
            if let file {
                try? FileManager.default.removeItem(at: clipboardDirectory.appending(path: file))
            }
        }
    }

    // MARK: - Stash (晾衣架)

    @discardableResult
    public func stashAsset(_ asset: LibraryAsset, title: String? = nil) throws -> StashEntry {
        try withLock {
            let entry = StashEntry(
                kind: .assetRef,
                title: title ?? asset.title,
                assetID: asset.id,
                sortOrder: nextStashOrderLocked()
            )
            try insertStashLocked(entry)
            return entry
        }
    }

    @discardableResult
    public func stashNote(title: String, text: String) throws -> StashEntry {
        try withLock {
            let entry = StashEntry(
                kind: .note,
                title: title.isEmpty ? L10n.t("便签", "Note") : title,
                noteText: text,
                sortOrder: nextStashOrderLocked()
            )
            try insertStashLocked(entry)
            return entry
        }
    }

    @discardableResult
    public func stashFileBookmark(url: URL, title: String? = nil) throws -> StashEntry {
        let bookmark = try url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil)
        return try withLock {
            let entry = StashEntry(
                kind: .fileBookmark,
                title: title ?? url.lastPathComponent,
                bookmarkData: bookmark,
                filePathHint: url.path,
                sortOrder: nextStashOrderLocked()
            )
            try insertStashLocked(entry)
            return entry
        }
    }

    public func relocateStashFile(id: UUID, newURL: URL) throws {
        let bookmark = try newURL.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil)
        try withLock {
            let sql = "UPDATE stash_items SET bookmark_data = ?, file_path_hint = ?, title = ? WHERE id = ?;"
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { throw lastError() }
            defer { sqlite3_finalize(stmt) }
            bindBlob(stmt, 1, bookmark)
            bindText(stmt, 2, newURL.path)
            bindText(stmt, 3, newURL.lastPathComponent)
            bindText(stmt, 4, id.uuidString)
            guard sqlite3_step(stmt) == SQLITE_DONE else { throw lastError() }
        }
    }

    public func resolveStashFileURL(_ entry: StashEntry) -> URL? {
        guard let data = entry.bookmarkData else {
            return entry.filePathHint.map { URL(fileURLWithPath: $0) }
        }
        var stale = false
        if let resolved = try? URL(resolvingBookmarkData: data, options: [.withoutUI], relativeTo: nil, bookmarkDataIsStale: &stale),
           FileManager.default.fileExists(atPath: resolved.path) {
            return resolved
        }
        if let hint = entry.filePathHint, FileManager.default.fileExists(atPath: hint) {
            return URL(fileURLWithPath: hint)
        }
        return nil
    }

    public func fetchStashEntries() throws -> [StashEntry] {
        try withLock {
            let sql = """
                SELECT id, kind, title, asset_id, note_text, bookmark_data, file_path_hint, sort_order, created_at
                FROM stash_items ORDER BY sort_order DESC, created_at DESC;
            """
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { throw lastError() }
            defer { sqlite3_finalize(stmt) }
            var items: [StashEntry] = []
            while sqlite3_step(stmt) == SQLITE_ROW {
                if let entry = readStashRow(stmt) { items.append(entry) }
            }
            return items
        }
    }

    public func removeStashEntry(id: UUID) throws {
        try withLock {
            let sql = "DELETE FROM stash_items WHERE id = ?;"
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { throw lastError() }
            defer { sqlite3_finalize(stmt) }
            bindText(stmt, 1, id.uuidString)
            guard sqlite3_step(stmt) == SQLITE_DONE else { throw lastError() }
        }
    }

    // MARK: - Project Material Kits (项目物料集)

    /// Copies an arbitrary external file (image, video, GIF, PDF, doc) into managed library storage.
    @discardableResult
    public func recordImportedFileAsset(sourceURL: URL, title: String? = nil) throws -> LibraryAsset {
        let id = UUID()
        let ext = sourceURL.pathExtension.lowercased()
        let fileName = ext.isEmpty ? id.uuidString : "\(id.uuidString).\(ext)"
        let staged = stagingDirectory.appending(path: fileName)
        let finalURL = assetsDirectory.appending(path: fileName)

        do {
            try FileManager.default.copyItem(at: sourceURL, to: staged)
            try FileManager.default.moveItem(at: staged, to: finalURL)
        } catch {
            try? FileManager.default.removeItem(at: staged)
            throw LibraryStoreError.fileWriteFailed(error.localizedDescription)
        }

        var width = 0
        var height = 0
        if let cg = try? ImageDocument.loadNormalizedImage(from: finalURL) {
            width = cg.width
            height = cg.height
            writeThumbnail(from: cg, assetID: id)
        }

        let isVideo = ["mp4", "mov", "m4v", "gif"].contains(ext)
        let attrs = try? FileManager.default.attributesOfItem(atPath: finalURL.path)
        let byteSize = (attrs?[.size] as? NSNumber)?.int64Value ?? 0
        let resolvedTitle = title ?? sourceURL.deletingPathExtension().lastPathComponent
        let asset = LibraryAsset(
            id: id,
            kind: isVideo ? .recording : .imported,
            title: resolvedTitle.isEmpty ? L10n.t("外部素材", "External File") : resolvedTitle,
            fileName: fileName,
            width: width,
            height: height,
            durationSeconds: 0,
            byteSize: byteSize,
            sourceApp: "Finder",
            ocrText: nil,
            createdAt: .now
        )

        try withLock {
            let sql = """
                INSERT INTO assets (id, kind, title, file_name, width, height, duration_seconds, byte_size, source_app, ocr_text, created_at)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?);
            """
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { throw lastError() }
            defer { sqlite3_finalize(stmt) }
            bindText(stmt, 1, asset.id.uuidString)
            bindText(stmt, 2, asset.kind.rawValue)
            bindText(stmt, 3, asset.title)
            bindText(stmt, 4, asset.fileName)
            sqlite3_bind_int(stmt, 5, Int32(asset.width))
            sqlite3_bind_int(stmt, 6, Int32(asset.height))
            sqlite3_bind_double(stmt, 7, asset.durationSeconds)
            sqlite3_bind_int64(stmt, 8, asset.byteSize)
            bindOptionalText(stmt, 9, asset.sourceApp)
            bindOptionalText(stmt, 10, asset.ocrText)
            sqlite3_bind_double(stmt, 11, asset.createdAt.timeIntervalSince1970)
            guard sqlite3_step(stmt) == SQLITE_DONE else {
                try? FileManager.default.removeItem(at: finalURL)
                throw lastError()
            }
        }
        return asset
    }

    @discardableResult
    public func createProjectKit(
        name: String,
        namingPreset: ProjectKitNamingPreset = .orderedProject,
        customTemplate: String = "{index}_{project}_{label}"
    ) throws -> ProjectKit {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let now = Date()
        let kit = ProjectKit(
            name: trimmed.isEmpty ? L10n.t("未命名物料集", "Untitled Kit") : trimmed,
            namingPreset: namingPreset,
            customTemplate: customTemplate,
            isArchived: false,
            createdAt: now,
            updatedAt: now
        )
        try withLock {
            let sql = """
                INSERT INTO project_kits (id, name, naming_preset, custom_template, is_archived, created_at, updated_at)
                VALUES (?, ?, ?, ?, 0, ?, ?);
            """
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { throw lastError() }
            defer { sqlite3_finalize(stmt) }
            bindText(stmt, 1, kit.id.uuidString)
            bindText(stmt, 2, kit.name)
            bindText(stmt, 3, kit.namingPreset.rawValue)
            bindText(stmt, 4, kit.customTemplate)
            sqlite3_bind_double(stmt, 5, kit.createdAt.timeIntervalSince1970)
            sqlite3_bind_double(stmt, 6, kit.updatedAt.timeIntervalSince1970)
            guard sqlite3_step(stmt) == SQLITE_DONE else { throw lastError() }
        }
        return kit
    }

    public func fetchProjectKits(includeArchived: Bool = true) throws -> [ProjectKit] {
        try withLock {
            let whereSQL = includeArchived ? "" : "WHERE k.is_archived = 0"
            let sql = """
                SELECT k.id, k.name, k.naming_preset, k.custom_template, k.is_archived, k.created_at, k.updated_at,
                       COUNT(i.id) AS item_count,
                       IFNULL(SUM(a.byte_size), 0) AS total_bytes
                FROM project_kits k
                LEFT JOIN project_kit_items i ON i.kit_id = k.id
                LEFT JOIN assets a ON a.id = i.asset_id
                \(whereSQL)
                GROUP BY k.id
                ORDER BY k.is_archived ASC, k.updated_at DESC;
            """
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { throw lastError() }
            defer { sqlite3_finalize(stmt) }
            var kits: [ProjectKit] = []
            while sqlite3_step(stmt) == SQLITE_ROW {
                if let kit = readProjectKitRow(stmt) { kits.append(kit) }
            }
            return kits
        }
    }

    public func fetchProjectKit(id: UUID) throws -> ProjectKit? {
        try withLock {
            let sql = """
                SELECT k.id, k.name, k.naming_preset, k.custom_template, k.is_archived, k.created_at, k.updated_at,
                       COUNT(i.id) AS item_count,
                       IFNULL(SUM(a.byte_size), 0) AS total_bytes
                FROM project_kits k
                LEFT JOIN project_kit_items i ON i.kit_id = k.id
                LEFT JOIN assets a ON a.id = i.asset_id
                WHERE k.id = ?
                GROUP BY k.id
                LIMIT 1;
            """
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { throw lastError() }
            defer { sqlite3_finalize(stmt) }
            bindText(stmt, 1, id.uuidString)
            guard sqlite3_step(stmt) == SQLITE_ROW else { return nil }
            return readProjectKitRow(stmt)
        }
    }

    public func renameProjectKit(id: UUID, name: String) throws {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        try withLock {
            let sql = "UPDATE project_kits SET name = ?, updated_at = ? WHERE id = ?;"
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { throw lastError() }
            defer { sqlite3_finalize(stmt) }
            bindText(stmt, 1, trimmed)
            sqlite3_bind_double(stmt, 2, Date().timeIntervalSince1970)
            bindText(stmt, 3, id.uuidString)
            guard sqlite3_step(stmt) == SQLITE_DONE else { throw lastError() }
        }
    }

    public func updateProjectKitNaming(id: UUID, preset: ProjectKitNamingPreset, customTemplate: String) throws {
        try withLock {
            let sql = "UPDATE project_kits SET naming_preset = ?, custom_template = ?, updated_at = ? WHERE id = ?;"
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { throw lastError() }
            defer { sqlite3_finalize(stmt) }
            bindText(stmt, 1, preset.rawValue)
            bindText(stmt, 2, customTemplate)
            sqlite3_bind_double(stmt, 3, Date().timeIntervalSince1970)
            bindText(stmt, 4, id.uuidString)
            guard sqlite3_step(stmt) == SQLITE_DONE else { throw lastError() }
        }
    }

    public func setProjectKitArchived(id: UUID, archived: Bool) throws {
        try withLock {
            let sql = "UPDATE project_kits SET is_archived = ?, updated_at = ? WHERE id = ?;"
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { throw lastError() }
            defer { sqlite3_finalize(stmt) }
            sqlite3_bind_int(stmt, 1, archived ? 1 : 0)
            sqlite3_bind_double(stmt, 2, Date().timeIntervalSince1970)
            bindText(stmt, 3, id.uuidString)
            guard sqlite3_step(stmt) == SQLITE_DONE else { throw lastError() }
        }
    }

    public func deleteProjectKit(id: UUID) throws {
        try withLock {
            try executeLocked("BEGIN IMMEDIATE TRANSACTION;")
            do {
                var delItems: OpaquePointer?
                guard sqlite3_prepare_v2(db, "DELETE FROM project_kit_items WHERE kit_id = ?;", -1, &delItems, nil) == SQLITE_OK else {
                    throw lastError()
                }
                defer { sqlite3_finalize(delItems) }
                bindText(delItems, 1, id.uuidString)
                guard sqlite3_step(delItems) == SQLITE_DONE else { throw lastError() }

                var delKit: OpaquePointer?
                guard sqlite3_prepare_v2(db, "DELETE FROM project_kits WHERE id = ?;", -1, &delKit, nil) == SQLITE_OK else {
                    throw lastError()
                }
                defer { sqlite3_finalize(delKit) }
                bindText(delKit, 1, id.uuidString)
                guard sqlite3_step(delKit) == SQLITE_DONE else { throw lastError() }
                try executeLocked("COMMIT;")
            } catch {
                try? executeLocked("ROLLBACK;")
                throw error
            }
        }
    }

    /// Adds an asset to a Project Kit. When `replacingAssetID` is provided and already belongs to `kitID`,
    /// replaces that slot in-place (preserving sortOrder & label) so Studio edits supersede unannotated drafts cleanly.
    @discardableResult
    public func addAssetToProjectKit(
        kitID: UUID,
        assetID: UUID,
        label: String = "",
        note: String = "",
        replacingAssetID: UUID? = nil
    ) throws -> ProjectKitItem {
        try withLock {
            let now = Date()

            if let sourceID = replacingAssetID {
                let findSQL = "SELECT id, sort_order, label, note, created_at FROM project_kit_items WHERE kit_id = ? AND asset_id = ? LIMIT 1;"
                var findStmt: OpaquePointer?
                if sqlite3_prepare_v2(db, findSQL, -1, &findStmt, nil) == SQLITE_OK {
                    defer { sqlite3_finalize(findStmt) }
                    bindText(findStmt, 1, kitID.uuidString)
                    bindText(findStmt, 2, sourceID.uuidString)
                    if sqlite3_step(findStmt) == SQLITE_ROW,
                       let existingIDStr = columnText(findStmt, 0),
                       let existingID = UUID(uuidString: existingIDStr) {
                        let existingOrder = Int(sqlite3_column_int(findStmt, 1))
                        let existingLabel = columnText(findStmt, 2) ?? ""
                        let existingNote = columnText(findStmt, 3) ?? ""
                        let existingCreated = Date(timeIntervalSince1970: sqlite3_column_double(findStmt, 4))
                        let finalLabel = label.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? existingLabel : label
                        let finalNote = note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? existingNote : note

                        let updSQL = "UPDATE project_kit_items SET asset_id = ?, label = ?, note = ? WHERE id = ?;"
                        var updStmt: OpaquePointer?
                        guard sqlite3_prepare_v2(db, updSQL, -1, &updStmt, nil) == SQLITE_OK else { throw lastError() }
                        defer { sqlite3_finalize(updStmt) }
                        bindText(updStmt, 1, assetID.uuidString)
                        bindText(updStmt, 2, finalLabel)
                        bindText(updStmt, 3, finalNote)
                        bindText(updStmt, 4, existingID.uuidString)
                        guard sqlite3_step(updStmt) == SQLITE_DONE else { throw lastError() }
                        touchProjectKitLocked(id: kitID, at: now)

                        guard let asset = fetchAssetLocked(id: assetID) else {
                            throw LibraryStoreError.sqlFailed("Asset not found")
                        }
                        return ProjectKitItem(
                            id: existingID, kitID: kitID, assetID: assetID, sortOrder: existingOrder,
                            label: finalLabel, note: finalNote, createdAt: existingCreated, asset: asset
                        )
                    }
                }
            }

            let nextOrder = nextProjectKitOrderLocked(kitID: kitID)
            let itemID = UUID()
            let sql = """
                INSERT INTO project_kit_items (id, kit_id, asset_id, sort_order, label, note, created_at)
                VALUES (?, ?, ?, ?, ?, ?, ?);
            """
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { throw lastError() }
            defer { sqlite3_finalize(stmt) }
            bindText(stmt, 1, itemID.uuidString)
            bindText(stmt, 2, kitID.uuidString)
            bindText(stmt, 3, assetID.uuidString)
            sqlite3_bind_int(stmt, 4, Int32(nextOrder))
            bindText(stmt, 5, label)
            bindText(stmt, 6, note)
            sqlite3_bind_double(stmt, 7, now.timeIntervalSince1970)
            guard sqlite3_step(stmt) == SQLITE_DONE else { throw lastError() }
            touchProjectKitLocked(id: kitID, at: now)

            guard let asset = fetchAssetLocked(id: assetID) else {
                throw LibraryStoreError.sqlFailed("Asset not found")
            }
            return ProjectKitItem(
                id: itemID, kitID: kitID, assetID: assetID, sortOrder: nextOrder,
                label: label, note: note, createdAt: now, asset: asset
            )
        }
    }

    public func fetchProjectKitItems(kitID: UUID) throws -> [ProjectKitItem] {
        try withLock {
            let sql = """
                SELECT i.id, i.kit_id, i.asset_id, i.sort_order, i.label, i.note, i.created_at,
                       a.id, a.kind, a.title, a.file_name, a.width, a.height, a.duration_seconds,
                       a.byte_size, a.source_app, a.ocr_text, a.created_at
                FROM project_kit_items i
                INNER JOIN assets a ON a.id = i.asset_id
                WHERE i.kit_id = ?
                ORDER BY i.sort_order ASC, i.created_at ASC;
            """
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { throw lastError() }
            defer { sqlite3_finalize(stmt) }
            bindText(stmt, 1, kitID.uuidString)
            var results: [ProjectKitItem] = []
            while sqlite3_step(stmt) == SQLITE_ROW {
                if let item = readProjectKitItemRow(stmt) { results.append(item) }
            }
            return results
        }
    }

    public func updateProjectKitItem(id: UUID, label: String, note: String) throws {
        try withLock {
            let sql = "UPDATE project_kit_items SET label = ?, note = ? WHERE id = ?;"
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { throw lastError() }
            defer { sqlite3_finalize(stmt) }
            bindText(stmt, 1, label)
            bindText(stmt, 2, note)
            bindText(stmt, 3, id.uuidString)
            guard sqlite3_step(stmt) == SQLITE_DONE else { throw lastError() }
        }
    }

    public func reorderProjectKitItems(kitID: UUID, orderedItemIDs: [UUID]) throws {
        try withLock {
            try executeLocked("BEGIN IMMEDIATE TRANSACTION;")
            do {
                let sql = "UPDATE project_kit_items SET sort_order = ? WHERE id = ? AND kit_id = ?;"
                var stmt: OpaquePointer?
                guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { throw lastError() }
                defer { sqlite3_finalize(stmt) }
                for (idx, itemID) in orderedItemIDs.enumerated() {
                    sqlite3_reset(stmt)
                    sqlite3_clear_bindings(stmt)
                    sqlite3_bind_int(stmt, 1, Int32(idx + 1))
                    bindText(stmt, 2, itemID.uuidString)
                    bindText(stmt, 3, kitID.uuidString)
                    guard sqlite3_step(stmt) == SQLITE_DONE else { throw lastError() }
                }
                touchProjectKitLocked(id: kitID, at: Date())
                try executeLocked("COMMIT;")
            } catch {
                try? executeLocked("ROLLBACK;")
                throw error
            }
        }
    }

    public func removeProjectKitItem(id: UUID) throws {
        try withLock {
            let sql = "DELETE FROM project_kit_items WHERE id = ?;"
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { throw lastError() }
            defer { sqlite3_finalize(stmt) }
            bindText(stmt, 1, id.uuidString)
            guard sqlite3_step(stmt) == SQLITE_DONE else { throw lastError() }
        }
    }

    // MARK: - Stats & Reconciliation

    public func storageStats() -> StorageStats {
        lock.lock()
        defer { lock.unlock() }
        let (hCount, hBytes) = queryCountAndBytesLocked(
            "SELECT COUNT(*), IFNULL(SUM(byte_size + MAX(0, auxiliary_byte_size)), 0) FROM assets;"
        )
        let (cCount, cBytes) = queryCountAndBytesLocked("SELECT COUNT(*), IFNULL(SUM(byte_size), 0) FROM clipboard_items;")
        let (sCount, _) = queryCountAndBytesLocked("SELECT COUNT(*), 0 FROM stash_items;")
        return StorageStats(historyCount: hCount, historyBytes: hBytes, clipboardCount: cCount, clipboardBytes: cBytes, stashCount: sCount)
    }

    /// Cleans up leftover staging files on startup.
    public func reconcileStorage() {
        let fm = FileManager.default
        let cutoff = Date().addingTimeInterval(-24 * 60 * 60)
        if let leftovers = try? fm.contentsOfDirectory(at: stagingDirectory, includingPropertiesForKeys: [.contentModificationDateKey]) {
            for url in leftovers {
                if let modified = try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
                   modified < cutoff {
                    try? fm.removeItem(at: url)
                }
            }
        }
        let unmeasured = withLock {
            let sql = "SELECT id FROM assets WHERE auxiliary_byte_size < 0;"
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return [UUID]() }
            defer { sqlite3_finalize(stmt) }
            var ids: [UUID] = []
            while sqlite3_step(stmt) == SQLITE_ROW {
                if let text = columnText(stmt, 0), let id = UUID(uuidString: text) { ids.append(id) }
            }
            return ids
        }
        for id in unmeasured { updateAuxiliarySize(for: id, onlyIfUnmeasured: true) }
    }

    private func updateAuxiliarySize(for id: UUID, onlyIfUnmeasured: Bool = false) {
        let urls = [thumbnailURL(for: id), editableImageURL(for: id), editableStateURL(for: id)]
        let bytes = urls.reduce(Int64(0)) { total, url in
            total + Int64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        }
        withLock {
            let sql = "UPDATE assets SET auxiliary_byte_size = ? WHERE id = ?"
                + (onlyIfUnmeasured ? " AND auxiliary_byte_size < 0;" : ";")
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return }
            defer { sqlite3_finalize(stmt) }
            sqlite3_bind_int64(stmt, 1, bytes)
            bindText(stmt, 2, id.uuidString)
            _ = sqlite3_step(stmt)
        }
    }

    // MARK: - Private SQLite Helpers

    private func openAndMigrate() throws {
        if sqlite3_open_v2(dbURL.path, &db, SQLITE_OPEN_CREATE | SQLITE_OPEN_READWRITE | SQLITE_OPEN_FULLMUTEX, nil) != SQLITE_OK {
            let msg = db.flatMap { String(cString: sqlite3_errmsg($0)) } ?? "Unknown"
            throw LibraryStoreError.openFailed(msg)
        }
        try executeLocked("PRAGMA journal_mode = WAL;")
        try executeLocked("PRAGMA synchronous = NORMAL;")
        try executeLocked("PRAGMA temp_store = MEMORY;")
        try executeLocked("PRAGMA cache_size = -4000;")
        try executeLocked("PRAGMA foreign_keys = ON;")

        try executeLocked("BEGIN IMMEDIATE TRANSACTION;")
        do {
            try executeLocked("""
                CREATE TABLE IF NOT EXISTS assets (
                    id TEXT PRIMARY KEY,
                    kind TEXT NOT NULL,
                    title TEXT NOT NULL,
                    file_name TEXT NOT NULL,
                    width INTEGER NOT NULL,
                    height INTEGER NOT NULL,
                    duration_seconds REAL NOT NULL DEFAULT 0,
                    byte_size INTEGER NOT NULL,
                    auxiliary_byte_size INTEGER NOT NULL DEFAULT -1,
                    source_app TEXT,
                    ocr_text TEXT,
                    created_at REAL NOT NULL
                );
                CREATE INDEX IF NOT EXISTS idx_assets_created ON assets(created_at DESC);

                CREATE TABLE IF NOT EXISTS clipboard_items (
                    id TEXT PRIMARY KEY,
                    kind TEXT NOT NULL,
                    content_hash TEXT NOT NULL UNIQUE,
                    text_content TEXT,
                    file_name TEXT,
                    byte_size INTEGER NOT NULL,
                    created_at REAL NOT NULL
                );
                CREATE INDEX IF NOT EXISTS idx_clipboard_created ON clipboard_items(created_at DESC);

                CREATE TABLE IF NOT EXISTS stash_items (
                    id TEXT PRIMARY KEY,
                    kind TEXT NOT NULL,
                    title TEXT NOT NULL,
                    asset_id TEXT,
                    note_text TEXT,
                    bookmark_data BLOB,
                    file_path_hint TEXT,
                    sort_order INTEGER NOT NULL DEFAULT 0,
                    created_at REAL NOT NULL
                );
                CREATE INDEX IF NOT EXISTS idx_stash_order ON stash_items(sort_order DESC);
            """)
            // Safe incremental migration for pre-existing databases without is_pinned column.
            _ = try? executeLocked("ALTER TABLE assets ADD COLUMN auxiliary_byte_size INTEGER NOT NULL DEFAULT -1;")
            _ = try? executeLocked("ALTER TABLE clipboard_items ADD COLUMN is_pinned INTEGER NOT NULL DEFAULT 0;")
            _ = try? executeLocked("CREATE INDEX IF NOT EXISTS idx_clipboard_pinned_created ON clipboard_items(is_pinned DESC, created_at DESC);")
            _ = try? executeLocked("CREATE INDEX IF NOT EXISTS idx_assets_kind_created ON assets(kind, created_at DESC);")

            try executeLocked("""
                CREATE TABLE IF NOT EXISTS project_kits (
                    id TEXT PRIMARY KEY,
                    name TEXT NOT NULL,
                    naming_preset TEXT NOT NULL DEFAULT 'orderedProject',
                    custom_template TEXT NOT NULL DEFAULT '{index}_{project}_{label}',
                    is_archived INTEGER NOT NULL DEFAULT 0,
                    created_at REAL NOT NULL,
                    updated_at REAL NOT NULL
                );
                CREATE INDEX IF NOT EXISTS idx_project_kits_updated ON project_kits(is_archived ASC, updated_at DESC);

                CREATE TABLE IF NOT EXISTS project_kit_items (
                    id TEXT PRIMARY KEY,
                    kit_id TEXT NOT NULL,
                    asset_id TEXT NOT NULL,
                    sort_order INTEGER NOT NULL DEFAULT 1,
                    label TEXT NOT NULL DEFAULT '',
                    note TEXT NOT NULL DEFAULT '',
                    created_at REAL NOT NULL
                );
                CREATE INDEX IF NOT EXISTS idx_project_kit_items_order ON project_kit_items(kit_id, sort_order ASC);
                CREATE INDEX IF NOT EXISTS idx_project_kit_items_asset ON project_kit_items(asset_id);
            """)
            try executeLocked("COMMIT;")
        } catch {
            try? executeLocked("ROLLBACK;")
            throw error
        }
    }

    private func withLock<T>(_ body: () throws -> T) rethrows -> T {
        lock.lock()
        defer { lock.unlock() }
        return try body()
    }

    private func executeLocked(_ sql: String) throws {
        var errMsg: UnsafeMutablePointer<CChar>?
        if sqlite3_exec(db, sql, nil, nil, &errMsg) != SQLITE_OK {
            let message = errMsg.map { String(cString: $0) } ?? "SQL error"
            sqlite3_free(errMsg)
            throw LibraryStoreError.sqlFailed(message)
        }
    }

    private func lastError() -> LibraryStoreError {
        let msg = db.flatMap { String(cString: sqlite3_errmsg($0)) } ?? "SQLite error"
        return .sqlFailed(msg)
    }

    private func isAssetProtectedLocked(id: UUID) -> Bool {
        let sql = """
            SELECT 1 FROM stash_items WHERE asset_id = ?
            UNION ALL
            SELECT 1 FROM project_kit_items WHERE asset_id = ?
            LIMIT 1;
        """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return false }
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, 1, id.uuidString)
        bindText(stmt, 2, id.uuidString)
        return sqlite3_step(stmt) == SQLITE_ROW
    }

    private func fetchAssetLocked(id: UUID) -> LibraryAsset? {
        let sql = """
            SELECT id, kind, title, file_name, width, height, duration_seconds, byte_size, source_app, ocr_text, created_at
            FROM assets WHERE id = ? LIMIT 1;
        """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return nil }
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, 1, id.uuidString)
        guard sqlite3_step(stmt) == SQLITE_ROW else { return nil }
        return readAssetRow(stmt)
    }

    private func nextProjectKitOrderLocked(kitID: UUID) -> Int {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, "SELECT IFNULL(MAX(sort_order), 0) + 1 FROM project_kit_items WHERE kit_id = ?;", -1, &stmt, nil) == SQLITE_OK else {
            return 1
        }
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, 1, kitID.uuidString)
        return sqlite3_step(stmt) == SQLITE_ROW ? Int(sqlite3_column_int(stmt, 0)) : 1
    }

    private func touchProjectKitLocked(id: UUID, at date: Date) {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, "UPDATE project_kits SET updated_at = ? WHERE id = ?;", -1, &stmt, nil) == SQLITE_OK else { return }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_double(stmt, 1, date.timeIntervalSince1970)
        bindText(stmt, 2, id.uuidString)
        _ = sqlite3_step(stmt)
    }

    private func readProjectKitRow(_ stmt: OpaquePointer?) -> ProjectKit? {
        guard let idStr = columnText(stmt, 0), let id = UUID(uuidString: idStr),
              let name = columnText(stmt, 1) else { return nil }
        let preset = columnText(stmt, 2).flatMap(ProjectKitNamingPreset.init(rawValue:)) ?? .orderedProject
        let custom = columnText(stmt, 3) ?? "{index}_{project}_{label}"
        return ProjectKit(
            id: id,
            name: name,
            namingPreset: preset,
            customTemplate: custom,
            isArchived: sqlite3_column_int(stmt, 4) != 0,
            createdAt: Date(timeIntervalSince1970: sqlite3_column_double(stmt, 5)),
            updatedAt: Date(timeIntervalSince1970: sqlite3_column_double(stmt, 6)),
            itemCount: Int(sqlite3_column_int(stmt, 7)),
            totalBytes: sqlite3_column_int64(stmt, 8)
        )
    }

    private func readProjectKitItemRow(_ stmt: OpaquePointer?) -> ProjectKitItem? {
        guard let idStr = columnText(stmt, 0), let id = UUID(uuidString: idStr),
              let kitStr = columnText(stmt, 1), let kitID = UUID(uuidString: kitStr),
              let assetStr = columnText(stmt, 2), let assetID = UUID(uuidString: assetStr),
              let aIDStr = columnText(stmt, 7), let aID = UUID(uuidString: aIDStr),
              let kindStr = columnText(stmt, 8), let kind = AssetKind(rawValue: kindStr),
              let title = columnText(stmt, 9), let fileName = columnText(stmt, 10) else { return nil }
        let asset = LibraryAsset(
            id: aID,
            kind: kind,
            title: title,
            fileName: fileName,
            width: Int(sqlite3_column_int(stmt, 11)),
            height: Int(sqlite3_column_int(stmt, 12)),
            durationSeconds: sqlite3_column_double(stmt, 13),
            byteSize: sqlite3_column_int64(stmt, 14),
            sourceApp: columnText(stmt, 15),
            ocrText: columnText(stmt, 16),
            createdAt: Date(timeIntervalSince1970: sqlite3_column_double(stmt, 17))
        )
        return ProjectKitItem(
            id: id,
            kitID: kitID,
            assetID: assetID,
            sortOrder: Int(sqlite3_column_int(stmt, 3)),
            label: columnText(stmt, 4) ?? "",
            note: columnText(stmt, 5) ?? "",
            createdAt: Date(timeIntervalSince1970: sqlite3_column_double(stmt, 6)),
            asset: asset
        )
    }

    private func assetFileNameLocked(id: UUID) -> String? {
        let sql = "SELECT file_name FROM assets WHERE id = ? LIMIT 1;"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return nil }
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, 1, id.uuidString)
        guard sqlite3_step(stmt) == SQLITE_ROW else { return nil }
        return columnText(stmt, 0)
    }

    private func fetchClipboardByHashLocked(_ hash: String) -> ClipboardEntry? {
        let sql = "SELECT id, kind, content_hash, text_content, file_name, byte_size, created_at, is_pinned FROM clipboard_items WHERE content_hash = ? LIMIT 1;"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return nil }
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, 1, hash)
        guard sqlite3_step(stmt) == SQLITE_ROW else { return nil }
        return readClipboardRow(stmt)
    }

    private func insertClipboardLocked(_ entry: ClipboardEntry) throws {
        let sql = """
            INSERT INTO clipboard_items (id, kind, content_hash, text_content, file_name, byte_size, created_at, is_pinned)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?);
        """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { throw lastError() }
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, 1, entry.id.uuidString)
        bindText(stmt, 2, entry.kind.rawValue)
        bindText(stmt, 3, entry.contentHash)
        bindOptionalText(stmt, 4, entry.textContent)
        bindOptionalText(stmt, 5, entry.fileName)
        sqlite3_bind_int64(stmt, 6, entry.byteSize)
        sqlite3_bind_double(stmt, 7, entry.createdAt.timeIntervalSince1970)
        sqlite3_bind_int(stmt, 8, entry.isPinned ? 1 : 0)
        guard sqlite3_step(stmt) == SQLITE_DONE else { throw lastError() }
    }

    private func nextStashOrderLocked() -> Int {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, "SELECT IFNULL(MAX(sort_order), 0) + 1 FROM stash_items;", -1, &stmt, nil) == SQLITE_OK else {
            return 1
        }
        defer { sqlite3_finalize(stmt) }
        return sqlite3_step(stmt) == SQLITE_ROW ? Int(sqlite3_column_int(stmt, 0)) : 1
    }

    private func insertStashLocked(_ entry: StashEntry) throws {
        let sql = """
            INSERT INTO stash_items (id, kind, title, asset_id, note_text, bookmark_data, file_path_hint, sort_order, created_at)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?);
        """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { throw lastError() }
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, 1, entry.id.uuidString)
        bindText(stmt, 2, entry.kind.rawValue)
        bindText(stmt, 3, entry.title)
        bindOptionalText(stmt, 4, entry.assetID?.uuidString)
        bindOptionalText(stmt, 5, entry.noteText)
        bindOptionalBlob(stmt, 6, entry.bookmarkData)
        bindOptionalText(stmt, 7, entry.filePathHint)
        sqlite3_bind_int(stmt, 8, Int32(entry.sortOrder))
        sqlite3_bind_double(stmt, 9, entry.createdAt.timeIntervalSince1970)
        guard sqlite3_step(stmt) == SQLITE_DONE else { throw lastError() }
    }

    private func queryCountAndBytesLocked(_ sql: String) -> (Int, Int64) {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return (0, 0) }
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_step(stmt) == SQLITE_ROW else { return (0, 0) }
        return (Int(sqlite3_column_int(stmt, 0)), sqlite3_column_int64(stmt, 1))
    }

    private func readAssetRow(_ stmt: OpaquePointer?) -> LibraryAsset? {
        guard let idStr = columnText(stmt, 0), let id = UUID(uuidString: idStr),
              let kindStr = columnText(stmt, 1), let kind = AssetKind(rawValue: kindStr),
              let title = columnText(stmt, 2), let fileName = columnText(stmt, 3) else { return nil }
        return LibraryAsset(
            id: id,
            kind: kind,
            title: title,
            fileName: fileName,
            width: Int(sqlite3_column_int(stmt, 4)),
            height: Int(sqlite3_column_int(stmt, 5)),
            durationSeconds: sqlite3_column_double(stmt, 6),
            byteSize: sqlite3_column_int64(stmt, 7),
            sourceApp: columnText(stmt, 8),
            ocrText: columnText(stmt, 9),
            createdAt: Date(timeIntervalSince1970: sqlite3_column_double(stmt, 10))
        )
    }

    private func readClipboardRow(_ stmt: OpaquePointer?) -> ClipboardEntry? {
        guard let idStr = columnText(stmt, 0), let id = UUID(uuidString: idStr),
              let kindStr = columnText(stmt, 1), let kind = ClipboardItemKind(rawValue: kindStr),
              let hash = columnText(stmt, 2) else { return nil }
        return ClipboardEntry(
            id: id,
            kind: kind,
            contentHash: hash,
            textContent: columnText(stmt, 3),
            fileName: columnText(stmt, 4),
            byteSize: sqlite3_column_int64(stmt, 5),
            createdAt: Date(timeIntervalSince1970: sqlite3_column_double(stmt, 6)),
            isPinned: sqlite3_column_int(stmt, 7) != 0
        )
    }

    private func readStashRow(_ stmt: OpaquePointer?) -> StashEntry? {
        guard let idStr = columnText(stmt, 0), let id = UUID(uuidString: idStr),
              let kindStr = columnText(stmt, 1), let kind = StashItemKind(rawValue: kindStr),
              let title = columnText(stmt, 2) else { return nil }
        let assetID = columnText(stmt, 3).flatMap(UUID.init(uuidString:))
        return StashEntry(
            id: id,
            kind: kind,
            title: title,
            assetID: assetID,
            noteText: columnText(stmt, 4),
            bookmarkData: columnBlob(stmt, 5),
            filePathHint: columnText(stmt, 6),
            sortOrder: Int(sqlite3_column_int(stmt, 7)),
            createdAt: Date(timeIntervalSince1970: sqlite3_column_double(stmt, 8))
        )
    }

    private func writeThumbnail(from image: CGImage, assetID: UUID) {
        let maxSide: CGFloat = 360
        let w = CGFloat(image.width)
        let h = CGFloat(image.height)
        let scale = min(1, maxSide / max(1, max(w, h)))
        let tw = max(1, Int((w * scale).rounded()))
        let th = max(1, Int((h * scale).rounded()))
        let cs = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil, width: tw, height: th, bitsPerComponent: 8, bytesPerRow: 0,
            space: cs, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ) else { return }
        ctx.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: tw, height: th))
        ctx.interpolationQuality = .medium
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: tw, height: th))
        guard let thumb = ctx.makeImage(),
              let dest = CGImageDestinationCreateWithURL(thumbnailURL(for: assetID) as CFURL, UTType.jpeg.identifier as CFString, 1, nil) else {
            return
        }
        CGImageDestinationAddImage(dest, thumb, [kCGImageDestinationLossyCompressionQuality: 0.78] as CFDictionary)
        CGImageDestinationFinalize(dest)
    }

    private func sha256Hex(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private func bindText(_ stmt: OpaquePointer?, _ index: Int32, _ value: String) {
        sqlite3_bind_text(stmt, index, value, -1, SQLITE_TRANSIENT)
    }

    private func bindOptionalText(_ stmt: OpaquePointer?, _ index: Int32, _ value: String?) {
        if let value { bindText(stmt, index, value) } else { sqlite3_bind_null(stmt, index) }
    }

    private func bindBlob(_ stmt: OpaquePointer?, _ index: Int32, _ data: Data) {
        _ = data.withUnsafeBytes { raw in
            sqlite3_bind_blob(stmt, index, raw.baseAddress, Int32(data.count), SQLITE_TRANSIENT)
        }
    }

    private func bindOptionalBlob(_ stmt: OpaquePointer?, _ index: Int32, _ data: Data?) {
        if let data { bindBlob(stmt, index, data) } else { sqlite3_bind_null(stmt, index) }
    }

    private func columnText(_ stmt: OpaquePointer?, _ index: Int32) -> String? {
        guard let ptr = sqlite3_column_text(stmt, index) else { return nil }
        return String(cString: ptr)
    }

    private func columnBlob(_ stmt: OpaquePointer?, _ index: Int32) -> Data? {
        guard let bytes = sqlite3_column_blob(stmt, index) else { return nil }
        let len = Int(sqlite3_column_bytes(stmt, index))
        return Data(bytes: bytes, count: len)
    }
}
