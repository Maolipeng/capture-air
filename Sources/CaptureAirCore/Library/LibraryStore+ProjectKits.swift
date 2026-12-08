import Foundation
import SQLite3

extension LibraryStore {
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
        try withDatabase { db in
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
        try withDatabase { db in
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
        try withDatabase { db in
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
        try withDatabase { db in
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
        try withDatabase { db in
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
        try withDatabase { db in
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
        try withDatabase { db in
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
        try withDatabase { db in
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
                        touchProjectKitLocked(id: kitID, at: now, db: db)

                        guard let asset = fetchAssetLocked(id: assetID, db: db) else {
                            throw LibraryStoreError.sqlFailed("Asset not found")
                        }
                        return ProjectKitItem(
                            id: existingID, kitID: kitID, assetID: assetID, sortOrder: existingOrder,
                            label: finalLabel, note: finalNote, createdAt: existingCreated, asset: asset
                        )
                    }
                }
            }

            let nextOrder = nextProjectKitOrderLocked(kitID: kitID, db: db)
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
            touchProjectKitLocked(id: kitID, at: now, db: db)

            guard let asset = fetchAssetLocked(id: assetID, db: db) else {
                throw LibraryStoreError.sqlFailed("Asset not found")
            }
            return ProjectKitItem(
                id: itemID, kitID: kitID, assetID: assetID, sortOrder: nextOrder,
                label: label, note: note, createdAt: now, asset: asset
            )
        }
    }

    public func fetchProjectKitItems(kitID: UUID) throws -> [ProjectKitItem] {
        try withDatabase { db in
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
        try withDatabase { db in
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
        try withDatabase { db in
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
                touchProjectKitLocked(id: kitID, at: Date(), db: db)
                try executeLocked("COMMIT;")
            } catch {
                try? executeLocked("ROLLBACK;")
                throw error
            }
        }
    }

    public func removeProjectKitItem(id: UUID) throws {
        try withDatabase { db in
            let sql = "DELETE FROM project_kit_items WHERE id = ?;"
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { throw lastError() }
            defer { sqlite3_finalize(stmt) }
            bindText(stmt, 1, id.uuidString)
            guard sqlite3_step(stmt) == SQLITE_DONE else { throw lastError() }
        }
    }

    private func nextProjectKitOrderLocked(kitID: UUID, db: OpaquePointer?) -> Int {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, "SELECT IFNULL(MAX(sort_order), 0) + 1 FROM project_kit_items WHERE kit_id = ?;", -1, &stmt, nil) == SQLITE_OK else {
            return 1
        }
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, 1, kitID.uuidString)
        return sqlite3_step(stmt) == SQLITE_ROW ? Int(sqlite3_column_int(stmt, 0)) : 1
    }

    private func touchProjectKitLocked(id: UUID, at date: Date, db: OpaquePointer?) {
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
}
