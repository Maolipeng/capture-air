import CoreGraphics
import Foundation
import ImageIO
import SQLite3
import UniformTypeIdentifiers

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

    /// Supplies the shared connection for synchronous database work while holding the store lock.
    func withDatabase<T>(_ body: (OpaquePointer?) throws -> T) rethrows -> T {
        try withLock { try body(db) }
    }

    private func withLock<T>(_ body: () throws -> T) rethrows -> T {
        lock.lock()
        defer { lock.unlock() }
        return try body()
    }

    func executeLocked(_ sql: String) throws {
        var errMsg: UnsafeMutablePointer<CChar>?
        if sqlite3_exec(db, sql, nil, nil, &errMsg) != SQLITE_OK {
            let message = errMsg.map { String(cString: $0) } ?? "SQL error"
            sqlite3_free(errMsg)
            throw LibraryStoreError.sqlFailed(message)
        }
    }

    func lastError() -> LibraryStoreError {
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

    func fetchAssetLocked(id: UUID) -> LibraryAsset? {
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

    private func assetFileNameLocked(id: UUID) -> String? {
        let sql = "SELECT file_name FROM assets WHERE id = ? LIMIT 1;"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return nil }
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, 1, id.uuidString)
        guard sqlite3_step(stmt) == SQLITE_ROW else { return nil }
        return columnText(stmt, 0)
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

    func bindText(_ stmt: OpaquePointer?, _ index: Int32, _ value: String) {
        sqlite3_bind_text(stmt, index, value, -1, SQLITE_TRANSIENT)
    }

    func bindOptionalText(_ stmt: OpaquePointer?, _ index: Int32, _ value: String?) {
        if let value { bindText(stmt, index, value) } else { sqlite3_bind_null(stmt, index) }
    }

    func bindBlob(_ stmt: OpaquePointer?, _ index: Int32, _ data: Data) {
        _ = data.withUnsafeBytes { raw in
            sqlite3_bind_blob(stmt, index, raw.baseAddress, Int32(data.count), SQLITE_TRANSIENT)
        }
    }

    func bindOptionalBlob(_ stmt: OpaquePointer?, _ index: Int32, _ data: Data?) {
        if let data { bindBlob(stmt, index, data) } else { sqlite3_bind_null(stmt, index) }
    }

    func columnText(_ stmt: OpaquePointer?, _ index: Int32) -> String? {
        guard let ptr = sqlite3_column_text(stmt, index) else { return nil }
        return String(cString: ptr)
    }

    func columnBlob(_ stmt: OpaquePointer?, _ index: Int32) -> Data? {
        guard let bytes = sqlite3_column_blob(stmt, index) else { return nil }
        let len = Int(sqlite3_column_bytes(stmt, index))
        return Data(bytes: bytes, count: len)
    }
}
