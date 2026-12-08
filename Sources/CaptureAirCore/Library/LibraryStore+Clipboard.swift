import CryptoKit
import Foundation
import SQLite3

extension LibraryStore {
    public func clipboardFileURL(for entry: ClipboardEntry) -> URL? {
        entry.fileName.map { clipboardDirectory.appending(path: $0) }
    }

    // MARK: - Clipboard History

    @discardableResult
    public func recordClipboardText(_ text: String, policy: RetentionPolicy = RetentionPolicy()) throws -> ClipboardEntry {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw LibraryStoreError.sqlFailed("Empty text") }
        let hash = sha256Hex(Data(text.utf8))
        let now = Date()

        let entry = try withDatabase { db -> ClipboardEntry in
            // Deduplicate by content hash: bump timestamp if already present.
            if let existing = fetchClipboardByHashLocked(hash, db: db) {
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
            try insertClipboardLocked(entry, db: db)
            return entry
        }
        pruneClipboard(policy: policy)
        return entry
    }

    @discardableResult
    public func recordClipboardImage(pngData: Data, policy: RetentionPolicy = RetentionPolicy()) throws -> ClipboardEntry {
        let hash = sha256Hex(pngData)
        let now = Date()

        let entry = try withDatabase { db -> ClipboardEntry in
            if let existing = fetchClipboardByHashLocked(hash, db: db) {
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
            try insertClipboardLocked(entry, db: db)
            return entry
        }
        pruneClipboard(policy: policy)
        return entry
    }

    public func fetchClipboardEntries(search: String = "", limit: Int = 200) throws -> [ClipboardEntry] {
        try withDatabase { db in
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
        try withDatabase { db in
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
        try withDatabase { db in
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
        try withDatabase { db in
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
        try withDatabase { db in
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
        withDatabase { db in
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
    }

    private func fetchClipboardByHashLocked(_ hash: String, db: OpaquePointer?) -> ClipboardEntry? {
        let sql = "SELECT id, kind, content_hash, text_content, file_name, byte_size, created_at, is_pinned FROM clipboard_items WHERE content_hash = ? LIMIT 1;"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return nil }
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, 1, hash)
        guard sqlite3_step(stmt) == SQLITE_ROW else { return nil }
        return readClipboardRow(stmt)
    }

    private func insertClipboardLocked(_ entry: ClipboardEntry, db: OpaquePointer?) throws {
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

    private func sha256Hex(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}
