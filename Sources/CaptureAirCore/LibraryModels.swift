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
