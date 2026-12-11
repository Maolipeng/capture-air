import Foundation

/// Mutable human-authored context stored outside `manifest.json` so updating
/// case names, evidence numbering, or notes never alters the timestamped manifest bytes.
public struct EvidenceAnnotations: Codable, Equatable, Sendable {
    public var version: Int
    public var caseName: String
    public var evidenceCode: String
    public var category: String
    public var purpose: String
    public var sourceDetail: String
    public var notes: String
    public var updatedAt: Date

    public init(
        version: Int = 1,
        caseName: String = "",
        evidenceCode: String = "",
        category: String = "",
        purpose: String = "",
        sourceDetail: String = "",
        notes: String = "",
        updatedAt: Date = .now
    ) {
        self.version = version
        self.caseName = caseName
        self.evidenceCode = evidenceCode
        self.category = category
        self.purpose = purpose
        self.sourceDetail = sourceDetail
        self.notes = notes
        self.updatedAt = updatedAt
    }

    public var isEmpty: Bool {
        caseName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && evidenceCode.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && category.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && purpose.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && sourceDetail.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && notes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    static let maximumSize = 512 * 1024

    static func decode(_ data: Data) throws -> Self {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let decoded = try? decoder.decode(Self.self, from: data), decoded.version == 1 else {
            throw EvidenceError.invalidPackage
        }
        return decoded
    }

    func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        let bytes = try encoder.encode(self)
        guard bytes.count <= Self.maximumSize else { throw EvidenceError.invalidPackage }
        return bytes
    }
}
