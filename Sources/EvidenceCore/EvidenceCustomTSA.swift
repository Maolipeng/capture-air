import Foundation
import Security

/// User-configured RFC 3161 HTTPS TSA server.
/// Credentials are stored exclusively in macOS Keychain via `EvidenceKeychain`, never serialized to disk.
public struct EvidenceCustomTSA: Codable, Equatable, Identifiable, Sendable {
    public enum Region: String, Codable, CaseIterable, Identifiable, Sendable {
        case mainlandChina
        case international
        case unspecified

        public var id: Self { self }
    }

    public enum AuthMode: String, Codable, CaseIterable, Identifiable, Sendable {
        case none
        case bearer
        case basic

        public var id: String { rawValue }
    }

    public let id: UUID
    public var name: String
    public var endpointURL: URL
    public var policyOID: String?
    public var rootAnchorDER: Data
    public var rootAnchorSubject: String
    public var rootAnchorSHA256: String
    public var authMode: AuthMode
    public var username: String?
    public var timeoutSeconds: Int
    // Older configurations omit this field and remain available in the menu.
    private var configuredRegion: Region?
    public var region: Region { configuredRegion ?? .unspecified }

    public var host: String {
        endpointURL.host ?? endpointURL.absoluteString
    }

    public var keychainAccount: String {
        "custom-tsa-\(id.uuidString)"
    }

    public init(
        id: UUID = UUID(),
        name: String,
        endpointURL: URL,
        policyOID: String? = nil,
        anchor: EvidenceTrustAnchor,
        authMode: AuthMode = .none,
        username: String? = nil,
        timeoutSeconds: Int = 20,
        region: Region = .unspecified
    ) throws {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty,
              endpointURL.scheme?.lowercased() == "https",
              let host = endpointURL.host, !host.isEmpty else {
            throw EvidenceError.invalidService
        }
        let cleanedPolicy = policyOID?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let cleanedPolicy, !cleanedPolicy.isEmpty {
            _ = try EvidenceDER.encodeOID(cleanedPolicy)
        }
        let cleanedUser = username?.trimmingCharacters(in: .whitespacesAndNewlines)
        if authMode == .basic, cleanedUser?.isEmpty != false {
            throw EvidenceError.invalidService
        }

        self.id = id
        self.name = trimmedName
        self.endpointURL = endpointURL
        self.policyOID = cleanedPolicy?.isEmpty == false ? cleanedPolicy : nil
        self.rootAnchorDER = anchor.der
        self.rootAnchorSubject = anchor.subject
        self.rootAnchorSHA256 = anchor.sha256
        self.authMode = authMode
        self.username = authMode == .basic ? cleanedUser : nil
        self.timeoutSeconds = min(60, max(5, timeoutSeconds))
        self.configuredRegion = region == .unspecified ? nil : region
    }

    func authorizationHeader(secret: String?) -> String? {
        guard let secret, !secret.isEmpty else { return nil }
        switch authMode {
        case .none:
            return nil
        case .bearer:
            return "Bearer \(secret)"
        case .basic:
            guard let username, !username.isEmpty else { return nil }
            let raw = Data("\(username):\(secret)".utf8).base64EncodedString()
            return "Basic \(raw)"
        }
    }
}

public enum EvidenceKeychain {
    private static let service = "com.captureair.evidence.tsa"

    @discardableResult
    public static func saveSecret(_ secret: String, account: String) -> Bool {
        let data = Data(secret.utf8)
        let query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: service,
            kSecAttrAccount: account,
        ]
        let attributes: [CFString: Any] = [
            kSecValueData: data,
            kSecAttrAccessible: kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
        ]
        let updateStatus = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if updateStatus == errSecSuccess { return true }
        guard updateStatus == errSecItemNotFound else { return false }

        var addQuery = query
        addQuery[kSecValueData] = data
        addQuery[kSecAttrAccessible] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        let addStatus = SecItemAdd(addQuery as CFDictionary, nil)
        if addStatus == errSecDuplicateItem {
            return SecItemUpdate(query as CFDictionary, attributes as CFDictionary) == errSecSuccess
        }
        return addStatus == errSecSuccess
    }

    public static func readSecret(account: String) -> String? {
        let query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: service,
            kSecAttrAccount: account,
            kSecReturnData: true,
            kSecMatchLimit: kSecMatchLimitOne,
        ]
        var result: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    public static func deleteSecret(account: String) {
        let query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: service,
            kSecAttrAccount: account,
        ]
        SecItemDelete(query as CFDictionary)
    }
}

/// Persists non-secret custom TSA configurations next to the evidence store.
public struct EvidenceCustomTSAConfigStore: Sendable {
    private let fileURL: URL

    public init(fileURL: URL) {
        self.fileURL = fileURL
    }

    public func load() -> [EvidenceCustomTSA] {
        (try? loadThrowing()) ?? []
    }

    public func loadThrowing() throws -> [EvidenceCustomTSA] {
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return [] }
        let data = try Data(contentsOf: fileURL)
        return try JSONDecoder().decode([EvidenceCustomTSA].self, from: data)
    }

    public func save(_ providers: [EvidenceCustomTSA]) throws {
        let parent = fileURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let bytes = try encoder.encode(providers)
        try bytes.write(to: fileURL, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fileURL.path)
    }
}
