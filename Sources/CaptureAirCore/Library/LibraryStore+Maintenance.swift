import Foundation
import SQLite3

extension LibraryStore {
    public func storageStats() -> StorageStats {
        withDatabase { db in
            let (hCount, hBytes) = queryCountAndBytesLocked(
                db,
                "SELECT COUNT(*), IFNULL(SUM(byte_size + MAX(0, auxiliary_byte_size)), 0) FROM assets WHERE \(Self.visibleHistoryClause);"
            )
            let (cCount, cBytes) = queryCountAndBytesLocked(db, "SELECT COUNT(*), IFNULL(SUM(byte_size), 0) FROM clipboard_items;")
            let (sCount, _) = queryCountAndBytesLocked(db, "SELECT COUNT(*), 0 FROM stash_items;")
            return StorageStats(historyCount: hCount, historyBytes: hBytes, clipboardCount: cCount, clipboardBytes: cBytes, stashCount: sCount)
        }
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
        let unmeasured = withDatabase { db in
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

    func updateAuxiliarySize(for id: UUID, onlyIfUnmeasured: Bool = false) {
        let urls = [thumbnailURL(for: id), editableImageURL(for: id), editableStateURL(for: id)]
        let bytes = urls.reduce(Int64(0)) { total, url in
            total + Int64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        }
        withDatabase { db in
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

    private func queryCountAndBytesLocked(_ db: OpaquePointer?, _ sql: String) -> (Int, Int64) {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return (0, 0) }
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_step(stmt) == SQLITE_ROW else { return (0, 0) }
        return (Int(sqlite3_column_int(stmt, 0)), sqlite3_column_int64(stmt, 1))
    }
}
