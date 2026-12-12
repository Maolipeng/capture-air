import CoreGraphics
import Foundation
import ImageIO
import SQLite3
import UniformTypeIdentifiers

package struct HistoryCleanupPlan: Equatable, Sendable {
    fileprivate struct Item: Equatable, Sendable {
        let id: String
        let fileName: String
        let bytes: Int64
    }

    fileprivate let items: [Item]
    package var count: Int { items.count }
    package var bytes: Int64 { items.reduce(0) { $0 + $1.bytes } }
}

extension LibraryStore {
    public func assetURL(for asset: LibraryAsset) -> URL {
        assetsDirectory.appending(path: asset.fileName)
    }

    public func thumbnailURL(for assetID: UUID) -> URL {
        thumbnailsDirectory.appending(path: "\(assetID.uuidString).jpg")
    }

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

        try insertStagedAsset(asset)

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

        try insertStagedAsset(asset)

        updateAuxiliarySize(for: id)
        pruneHistory(policy: policy)
        return asset
    }

    /// The last displayed asset anchors the next page even after a new capture or a deletion.
    public func fetchAssets(search: String = "", kind: AssetKind? = nil, limit: Int = 200,
                            offset: Int = 0, after cursor: LibraryAsset? = nil) throws -> [LibraryAsset] {
        try withDatabase { db in
            var clauses = [Self.visibleHistoryClause]
            if kind != nil { clauses.append("kind = ?") }
            let trimmed = search.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                clauses.append("(title LIKE ? OR IFNULL(source_app, '') LIKE ? OR IFNULL(ocr_text, '') LIKE ?)")
            }
            if cursor != nil { clauses.append("(created_at, id) < (?, ?)") }
            let whereSQL = "WHERE " + clauses.joined(separator: " AND ")
            let sql = """
                SELECT id, kind, title, file_name, width, height, duration_seconds, byte_size, source_app, ocr_text, created_at
                FROM assets \(whereSQL)
                ORDER BY created_at DESC, id DESC LIMIT ? OFFSET ?;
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
            if let cursor {
                sqlite3_bind_double(stmt, idx, cursor.createdAt.timeIntervalSince1970)
                bindText(stmt, idx + 1, cursor.id.uuidString)
                idx += 2
            }
            sqlite3_bind_int64(stmt, idx, Int64(limit))
            sqlite3_bind_int64(stmt, idx + 1, Int64(max(0, offset)))

            var results: [LibraryAsset] = []
            try readRows(stmt) {
                if let asset = readAssetRow(stmt) { results.append(asset) }
            }
            return results
        }
    }

    public func fetchAsset(id: UUID) throws -> LibraryAsset? {
        try withDatabase { db in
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
        try withDatabase { db in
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
        try withDatabase { db in
            let fileName: String? = try commitHistoryDeletionLocked {
                if !forceRemoveFromStash, try isAssetProtectedLocked(id: id, db: db) {
                    return nil
                }
                let fileName = try assetFileNameLocked(id: id, db: db)
                if forceRemoveFromStash {
                    try executeLocked("DELETE FROM stash_items WHERE asset_id = '\(id.uuidString)';")
                    try executeLocked("DELETE FROM project_kit_items WHERE asset_id = '\(id.uuidString)';")
                }
                if fileName != nil { try deleteAssetRowLocked(id: id.uuidString, db: db) }
                return fileName
            }
            if let fileName { removeHistoryFiles(id: id.uuidString, fileName: fileName) }
        }
    }

    package func scheduleHistoryDeletion(id: UUID, expires: Date) throws -> Bool {
        try withDatabase { db in
            let sql = """
                INSERT OR IGNORE INTO history_pending_deletions(asset_id, expires_at)
                SELECT id, ? FROM assets WHERE id = ? AND \(Self.unreferencedHistoryClause);
                """
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { throw lastError() }
            defer { sqlite3_finalize(stmt) }
            sqlite3_bind_double(stmt, 1, expires.timeIntervalSince1970)
            bindText(stmt, 2, id.uuidString)
            guard sqlite3_step(stmt) == SQLITE_DONE else { throw lastError() }
            return sqlite3_changes(db) == 1
        }
    }

    package func undoHistoryDeletion(id: UUID, now: Date = .now) throws -> Bool {
        try withDatabase { db in
            var stmt: OpaquePointer?
            let sql = "DELETE FROM history_pending_deletions WHERE asset_id = ? AND expires_at > ?;"
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { throw lastError() }
            defer { sqlite3_finalize(stmt) }
            bindText(stmt, 1, id.uuidString)
            sqlite3_bind_double(stmt, 2, now.timeIntervalSince1970)
            guard sqlite3_step(stmt) == SQLITE_DONE else { throw lastError() }
            return sqlite3_changes(db) == 1
        }
    }

    package func pendingHistoryDeletions() throws -> [(id: UUID, expires: Date)] {
        try withDatabase { db in
            let sql = "SELECT asset_id, expires_at FROM history_pending_deletions ORDER BY expires_at;"
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { throw lastError() }
            defer { sqlite3_finalize(stmt) }
            var deletions: [(UUID, Date)] = []
            var status = sqlite3_step(stmt)
            while status == SQLITE_ROW {
                if let value = columnText(stmt, 0), let id = UUID(uuidString: value) {
                    deletions.append((id, Date(timeIntervalSince1970: sqlite3_column_double(stmt, 1))))
                }
                status = sqlite3_step(stmt)
            }
            guard status == SQLITE_DONE else { throw lastError() }
            return deletions
        }
    }

    package func purgeExpiredHistoryDeletions(now: Date = .now) throws {
        let epoch = now.timeIntervalSince1970
        guard epoch.isFinite else { return }
        try withDatabase { db in
            let due = "expires_at <= \(epoch)"
            let expired = "AND id IN (SELECT asset_id FROM history_pending_deletions WHERE \(due))"
            let plan = try commitHistoryDeletionLocked {
                let plan = try historyCleanupPlanLocked(db, extraCondition: expired)
                for item in plan.items { try deleteAssetRowLocked(id: item.id, db: db) }
                // A queued item may have been added to a Stash or kit before its expiry.
                try executeLocked("DELETE FROM history_pending_deletions WHERE \(due);")
                return plan
            }
            for item in plan.items { removeHistoryFiles(id: item.id, fileName: item.fileName) }
        }
    }

    package func historyCleanupPlan() throws -> HistoryCleanupPlan {
        try withDatabase { try historyCleanupPlanLocked($0) }
    }

    /// Removes unreferenced history entries while preserving Stash and Project Kit items.
    public func clearUnreferencedHistory() throws {
        _ = try clearUnreferencedHistory(confirming: nil)
    }

    /// Returns false if the set of deletable files changed after it was shown to the user.
    package func clearUnreferencedHistory(confirming expected: HistoryCleanupPlan?) throws -> Bool {
        try withDatabase { db in
            let plan = try commitHistoryDeletionLocked {
                let plan = try historyCleanupPlanLocked(db)
                guard expected == nil || expected == plan else { return nil as HistoryCleanupPlan? }
                for item in plan.items { try deleteAssetRowLocked(id: item.id, db: db) }
                return plan
            }
            guard let plan else { return false }
            for item in plan.items { removeHistoryFiles(id: item.id, fileName: item.fileName) }
            return true
        }
    }

    private func historyCleanupPlanLocked(_ db: OpaquePointer?, extraCondition: String = "") throws -> HistoryCleanupPlan {
        let sql = """
            SELECT id, file_name, byte_size + MAX(0, auxiliary_byte_size) FROM assets
            WHERE \(Self.unreferencedHistoryClause) \(extraCondition) ORDER BY id;
            """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { throw lastError() }
        defer { sqlite3_finalize(stmt) }
        var items: [HistoryCleanupPlan.Item] = []
        var status = sqlite3_step(stmt)
        while status == SQLITE_ROW {
            if let id = columnText(stmt, 0), let file = columnText(stmt, 1) {
                items.append(.init(id: id, fileName: file, bytes: sqlite3_column_int64(stmt, 2)))
            }
            status = sqlite3_step(stmt)
        }
        guard status == SQLITE_DONE else { throw lastError() }
        return HistoryCleanupPlan(items: items)
    }

    public func pruneHistory(policy: RetentionPolicy = RetentionPolicy(), now: Date = .now) {
        try? purgeExpiredHistoryDeletions(now: now)
        withDatabase { db in
            let cutoff = now.addingTimeInterval(-Double(policy.historyMaxAgeDays) * 86_400).timeIntervalSince1970
            let committedVictims = try? commitHistoryDeletionLocked {
                let sql = """
                    SELECT id, file_name, byte_size + MAX(0, auxiliary_byte_size), created_at FROM assets
                    WHERE \(Self.unreferencedHistoryClause) AND \(Self.visibleHistoryClause)
                    ORDER BY created_at DESC;
                """
                var stmt: OpaquePointer?
                guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { throw lastError() }
                defer { sqlite3_finalize(stmt) }

                var totalBytes: Int64 = 0
                var victims: [(String, String)] = []
                var status = sqlite3_step(stmt)
                while status == SQLITE_ROW {
                    if let id = columnText(stmt, 0), let file = columnText(stmt, 1) {
                        let size = sqlite3_column_int64(stmt, 2)
                        let created = sqlite3_column_double(stmt, 3)
                        if created < cutoff || totalBytes + size > policy.historyMaxBytes {
                            victims.append((id, file))
                        } else {
                            totalBytes += size
                        }
                    }
                    status = sqlite3_step(stmt)
                }
                guard status == SQLITE_DONE else { throw lastError() }
                for (id, _) in victims { try deleteAssetRowLocked(id: id, db: db) }
                return victims
            }
            for (id, fileName) in committedVictims ?? [] { removeHistoryFiles(id: id, fileName: fileName) }
        }
    }

    private static let unreferencedHistoryClause = """
        id NOT IN (SELECT asset_id FROM stash_items WHERE asset_id IS NOT NULL)
        AND id NOT IN (SELECT asset_id FROM project_kit_items WHERE asset_id IS NOT NULL)
        """
    static let visibleHistoryClause = "id NOT IN (SELECT asset_id FROM history_pending_deletions)"

    private func commitHistoryDeletionLocked<T>(_ delete: () throws -> T) throws -> T {
        try executeLocked("BEGIN IMMEDIATE TRANSACTION;")
        do {
            let victims = try delete()
            try executeLocked("COMMIT;")
            return victims
        } catch {
            try? executeLocked("ROLLBACK;")
            throw error
        }
    }

    private func deleteAssetRowLocked(id: String, db: OpaquePointer?) throws {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, "DELETE FROM assets WHERE id = ?;", -1, &stmt, nil) == SQLITE_OK else { throw lastError() }
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, 1, id)
        guard sqlite3_step(stmt) == SQLITE_DONE else { throw lastError() }
        guard sqlite3_changes(db) == 1 else {
            throw LibraryStoreError.sqlFailed("The history row could not be deleted.")
        }
    }

    private func removeHistoryFiles(id: String, fileName: String) {
        try? FileManager.default.removeItem(at: assetsDirectory.appending(path: fileName))
        if let uuid = UUID(uuidString: id) {
            try? FileManager.default.removeItem(at: thumbnailURL(for: uuid))
            removeEditableFiles(for: uuid)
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

        try insertStagedAsset(asset)
        return asset
    }

    private func insertStagedAsset(_ asset: LibraryAsset) throws {
        do {
            try insertAssetRow(asset)
        } catch {
            try? FileManager.default.removeItem(at: assetURL(for: asset))
            try? FileManager.default.removeItem(at: thumbnailURL(for: asset.id))
            throw error
        }
    }

    private func insertAssetRow(_ asset: LibraryAsset) throws {
        try withDatabase { db in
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
                throw lastError()
            }
        }
    }

    private func isAssetProtectedLocked(id: UUID, db: OpaquePointer?) throws -> Bool {
        let sql = """
            SELECT 1 FROM stash_items WHERE asset_id = ?
            UNION ALL
            SELECT 1 FROM project_kit_items WHERE asset_id = ?
            LIMIT 1;
        """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { throw lastError() }
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, 1, id.uuidString)
        bindText(stmt, 2, id.uuidString)
        switch sqlite3_step(stmt) {
        case SQLITE_ROW: return true
        case SQLITE_DONE: return false
        default: throw lastError()
        }
    }

    func fetchAssetLocked(id: UUID, db: OpaquePointer?) -> LibraryAsset? {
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

    private func assetFileNameLocked(id: UUID, db: OpaquePointer?) throws -> String? {
        let sql = "SELECT file_name FROM assets WHERE id = ? LIMIT 1;"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { throw lastError() }
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, 1, id.uuidString)
        switch sqlite3_step(stmt) {
        case SQLITE_ROW: return columnText(stmt, 0)
        case SQLITE_DONE: return nil
        default: throw lastError()
        }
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
}
