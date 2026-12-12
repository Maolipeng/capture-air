import Foundation
import SQLite3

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
        try? purgeExpiredHistoryDeletions()
        if reconcileOnInit {
            reconcileStorage()
        }
    }

    deinit {
        if let db { sqlite3_close(db) }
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
                CREATE INDEX IF NOT EXISTS idx_assets_page ON assets(created_at DESC, id DESC);
                CREATE INDEX IF NOT EXISTS idx_assets_kind_page ON assets(kind, created_at DESC, id DESC);
                DROP INDEX IF EXISTS idx_assets_created;
                DROP INDEX IF EXISTS idx_assets_kind_created;
                CREATE TABLE IF NOT EXISTS history_pending_deletions (
                    asset_id TEXT PRIMARY KEY REFERENCES assets(id) ON DELETE CASCADE,
                    expires_at REAL NOT NULL
                );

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
    // Called under the connection lock. Only the current read may be interrupted.
    func readRows(_ statement: OpaquePointer?, consume: () -> Void) throws {
        try Task.checkCancellation()
        sqlite3_progress_handler(db, 2000, { _ in Task.isCancelled ? 1 : 0 }, nil)
        defer { sqlite3_progress_handler(db, 0, nil, nil) }
        while true {
            switch sqlite3_step(statement) {
            case SQLITE_ROW: consume()
            case SQLITE_DONE: return
            case SQLITE_INTERRUPT: throw CancellationError()
            default: throw lastError()
            }
        }
    }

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
