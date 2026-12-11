import Foundation

public enum EvidenceError: Error, Sendable {
    case invalidInput(String)
    case missingFile(String)
    case changedFile(String)
    case invalidManifest
    case invalidPackage
    case incompleteTimestamp
    case invalidService
    case serviceCredentialUnavailable
    case malformedTimestamp
    case timestampRejected
    case mismatchedTimestamp
    case invalidSignature
    case unsupportedAlgorithm(String)
    case untrustedCertificate
    case revokedCertificate
    case httpStatus(Int)
    case timestampExists
    case tooManyTimestamps
    case recordBusy
}

/// Honest capture provenance recorded at archive time.
public enum EvidenceSourceKind: String, Codable, Sendable {
    case uneditedCapture
    case stitchedImage
    case editedImage
    case rawRecording
    case partialRecoveredRecording
    case importedFile
}

public struct EvidenceInput: Sendable {
    public let url: URL
    public let displayName: String?
    public let source: EvidenceSourceKind
    public let sourceApp: String?
    public let capturedAt: Date?
    public let captureEndedAt: Date?

    public init(
        url: URL,
        displayName: String? = nil,
        source: EvidenceSourceKind = .importedFile,
        sourceApp: String? = nil,
        capturedAt: Date? = nil,
        captureEndedAt: Date? = nil
    ) {
        self.url = url
        self.displayName = displayName
        self.source = source
        self.sourceApp = sourceApp
        self.capturedAt = capturedAt
        self.captureEndedAt = captureEndedAt
    }
}

public struct EvidenceManifest: Codable, Identifiable, Sendable {
    public struct File: Codable, Sendable, Identifiable {
        public var id: String { path }
        public let path: String
        public let name: String
        public let size: UInt64
        public let sha256: String
        public let source: EvidenceSourceKind?
        public let sourceApp: String?
        public let capturedAt: Date?
        public let captureEndedAt: Date?

        public init(
            path: String,
            name: String,
            size: UInt64,
            sha256: String,
            source: EvidenceSourceKind? = nil,
            sourceApp: String? = nil,
            capturedAt: Date? = nil,
            captureEndedAt: Date? = nil
        ) {
            self.path = path
            self.name = name
            self.size = size
            self.sha256 = sha256
            self.source = source
            self.sourceApp = sourceApp
            self.capturedAt = capturedAt
            self.captureEndedAt = captureEndedAt
        }
    }

    public let version: Int
    public let id: UUID
    public let archivedAt: Date
    public let appVersion: String
    public let files: [File]

    static let maximumFileCount = 500
    static let maximumSize = 4 * 1024 * 1024

    static func path(for index: Int, originalName: String) -> String {
        let ext = (originalName as NSString).pathExtension.lowercased()
        let asciiAlphanumeric = ext.utf8.allSatisfy { (48...57).contains($0) || (97...122).contains($0) }
        let suffix = (1...12).contains(ext.utf8.count) && asciiAlphanumeric ? "." + ext : ""
        return "originals/\(index + 1)\(suffix)"
    }

    static func decode(_ data: Data) throws -> Self {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let manifest = try? decoder.decode(Self.self, from: data),
              manifest.version == 1, (1...maximumFileCount).contains(manifest.files.count) else {
            throw EvidenceError.invalidManifest
        }
        for (index, file) in manifest.files.enumerated() {
            guard !file.name.isEmpty, file.path == path(for: index, originalName: file.name),
                  file.sha256.utf8.count == 64,
                  file.sha256.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else {
                throw EvidenceError.invalidManifest
            }
        }
        return manifest
    }

    func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        let bytes = try encoder.encode(self)
        guard bytes.count <= Self.maximumSize else { throw EvidenceError.invalidManifest }
        return bytes
    }
}

extension Data {
    var evidenceHex: String { map { String(format: "%02x", $0) }.joined() }
}
