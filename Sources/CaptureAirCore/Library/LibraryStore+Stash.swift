import Foundation
import SQLite3

extension LibraryStore {
    // MARK: - Stash (晾衣架)

    @discardableResult
    public func stashAsset(_ asset: LibraryAsset, title: String? = nil) throws -> StashEntry {
        try withDatabase { db in
            let entry = StashEntry(
                kind: .assetRef,
                title: title ?? asset.title,
                assetID: asset.id,
                sortOrder: nextStashOrderLocked(db: db)
            )
            try insertStashLocked(entry, db: db)
            return entry
        }
    }

    @discardableResult
    public func stashNote(title: String, text: String) throws -> StashEntry {
        try withDatabase { db in
            let entry = StashEntry(
                kind: .note,
                title: title.isEmpty ? L10n.t("便签", "Note") : title,
                noteText: text,
                sortOrder: nextStashOrderLocked(db: db)
            )
            try insertStashLocked(entry, db: db)
            return entry
        }
    }

    @discardableResult
    public func stashFileBookmark(url: URL, title: String? = nil) throws -> StashEntry {
        let bookmark = try url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil)
        return try withDatabase { db in
            let entry = StashEntry(
                kind: .fileBookmark,
                title: title ?? url.lastPathComponent,
                bookmarkData: bookmark,
                filePathHint: url.path,
                sortOrder: nextStashOrderLocked(db: db)
            )
            try insertStashLocked(entry, db: db)
            return entry
        }
    }

    public func relocateStashFile(id: UUID, newURL: URL) throws {
        let bookmark = try newURL.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil)
        try withDatabase { db in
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
        try withDatabase { db in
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
        try withDatabase { db in
            let sql = "DELETE FROM stash_items WHERE id = ?;"
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { throw lastError() }
            defer { sqlite3_finalize(stmt) }
            bindText(stmt, 1, id.uuidString)
            guard sqlite3_step(stmt) == SQLITE_DONE else { throw lastError() }
        }
    }

    private func nextStashOrderLocked(db: OpaquePointer?) -> Int {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, "SELECT IFNULL(MAX(sort_order), 0) + 1 FROM stash_items;", -1, &stmt, nil) == SQLITE_OK else {
            return 1
        }
        defer { sqlite3_finalize(stmt) }
        return sqlite3_step(stmt) == SQLITE_ROW ? Int(sqlite3_column_int(stmt, 0)) : 1
    }

    private func insertStashLocked(_ entry: StashEntry, db: OpaquePointer?) throws {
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
}
