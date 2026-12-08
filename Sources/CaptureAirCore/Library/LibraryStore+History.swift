import CoreGraphics
import Foundation
import ImageIO
import SQLite3
import UniformTypeIdentifiers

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

    public func fetchAssets(search: String = "", kind: AssetKind? = nil, limit: Int = 200) throws -> [LibraryAsset] {
        try withDatabase { db in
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
            if !forceRemoveFromStash && isAssetProtectedLocked(id: id, db: db) {
                // Keep file intact if held in Stash or any Project Kit; caller can explicitly force-delete if desired.
                return
            }
            if forceRemoveFromStash {
                try executeLocked("DELETE FROM stash_items WHERE asset_id = '\(id.uuidString)';")
                try executeLocked("DELETE FROM project_kit_items WHERE asset_id = '\(id.uuidString)';")
            }
            if let fileName = assetFileNameLocked(id: id, db: db) {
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
        try withDatabase { db in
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
        withDatabase { db in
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

    private func isAssetProtectedLocked(id: UUID, db: OpaquePointer?) -> Bool {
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

    private func assetFileNameLocked(id: UUID, db: OpaquePointer?) -> String? {
        let sql = "SELECT file_name FROM assets WHERE id = ? LIMIT 1;"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return nil }
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, 1, id.uuidString)
        guard sqlite3_step(stmt) == SQLITE_ROW else { return nil }
        return columnText(stmt, 0)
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
