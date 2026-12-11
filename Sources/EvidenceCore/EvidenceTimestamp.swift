import CryptoKit
import Foundation
import Security

public struct EvidenceTimestamp: Sendable {
    public let signedAt: Date
    public let signedTimeDER: String
    public let signer: String
    public let signerOrganization: String?
    public let serialNumber: String
    public let policy: String
    public let certificateSHA256: String
    public let trustAnchorSHA256: String
    public let nonceCheck: NonceCheck

    public enum NonceCheck: String, Codable, Sendable {
        case matched, requestUnavailable, nonceNotRequested
    }
}

enum EvidenceTimestampProtocol {
    private static let sha256Algorithm = Data([0x30, 0x0d, 0x06, 0x09, 0x60, 0x86, 0x48, 0x01, 0x65, 0x03, 0x04, 0x02, 0x01, 0x05, 0x00])
    static let maximumReplySize = 1024 * 1024

    static func makeRequest(for manifestBytes: Data, policyOID: String? = nil) throws -> Data {
        var nonce = Data(count: 16)
        let status = nonce.withUnsafeMutableBytes { bytes in
            SecRandomCopyBytes(kSecRandomDefault, bytes.count, bytes.baseAddress!)
        }
        guard status == errSecSuccess else { throw EvidenceError.invalidService }
        nonce[0] |= 1
        let imprint = EvidenceDER.wrap(0x30, sha256Algorithm + EvidenceDER.wrap(0x04, Data(SHA256.hash(data: manifestBytes))))
        var body = Data([0x02, 0x01, 0x01]) + imprint
        if let policyOID, !policyOID.isEmpty {
            body += try EvidenceDER.encodeOID(policyOID)
        }
        body += EvidenceDER.integer(nonce) + Data([0x01, 0x01, 0xff])
        return EvidenceDER.wrap(0x30, body)
    }

    static func verify(
        _ response: Data,
        request: Data?,
        manifestBytes: Data,
        anchors: [Data]
    ) throws -> EvidenceTimestamp {
        let token = try EvidenceCMS(tokenNode(response))
        let fields = try EvidenceDER.parse(token.content).children(0x30)
        guard fields.count >= 5, try fields[0].unsignedInteger() == Data([1]) else { throw EvidenceError.malformedTimestamp }
        let policy = try fields[1].oid()
        let imprint = try decodeImprint(fields[2])
        guard imprint.digest == imprint.algorithm.hash(manifestBytes) else { throw EvidenceError.mismatchedTimestamp }
        let serial = try fields[3].unsignedInteger().evidenceHex
        let issued = try parseDate(fields[4])

        var optionalFields = ArraySlice(fields.dropFirst(5))
        for tag: UInt8 in [0x30, 0x01] where optionalFields.first?.tag == tag { optionalFields.removeFirst() }
        let nonce = try takeNonce(from: &optionalFields)
        let nonceCheck = try checkRequest(request, imprint: imprint, nonce: nonce, policy: policy)

        if let name = optionalFields.first, name.tag == 0xa0 {
            let values = try name.children(0xa0)
            guard values.count == 1, try token.signer.matchesSubjectName(values[0]) else {
                throw EvidenceError.malformedTimestamp
            }
            optionalFields.removeFirst()
        }
        if let extensions = optionalFields.first, extensions.tag == 0xa1 {
            // RFC 3161 §2.4.2: ignore non-critical TSTInfo extensions; reject unknown critical ones.
            // In DER, critical defaults to FALSE and is omitted, so any 3-field extension is critical (or non-DER).
            for ext in try extensions.children(0xa1) {
                let extFields = try ext.children(0x30)
                guard extFields.count == 2,
                      extFields[0].tag == 0x06,
                      extFields[1].tag == 0x04 else {
                    throw EvidenceError.malformedTimestamp
                }
                _ = try extFields[0].oid()
            }
            optionalFields.removeFirst()
        }
        guard optionalFields.isEmpty else { throw EvidenceError.malformedTimestamp }
        try token.signer.checkTimestampUsage()
        let configuredAnchors = anchors.compactMap { SecCertificateCreateWithData(nil, $0 as CFData) }
        guard !configuredAnchors.isEmpty, !anchors.contains(token.signer.bytes),
              let revocation = SecPolicyCreateRevocation(
                CFOptionFlags(kSecRevocationUseAnyAvailableMethod | kSecRevocationNetworkAccessDisabled)
              ) else { throw EvidenceError.untrustedCertificate }

        let policies = [SecPolicyCreateBasicX509(), revocation]
        var trust: SecTrust?
        guard SecTrustCreateWithCertificates(token.chain as CFArray, policies as CFArray, &trust) == errSecSuccess,
              let evaluation = trust,
              SecTrustSetAnchorCertificates(evaluation, configuredAnchors as CFArray) == errSecSuccess,
              SecTrustSetAnchorCertificatesOnly(evaluation, true) == errSecSuccess,
              SecTrustSetVerifyDate(evaluation, issued as CFDate) == errSecSuccess,
              SecTrustSetNetworkFetchAllowed(evaluation, false) == errSecSuccess else {
            throw EvidenceError.untrustedCertificate
        }
        var error: CFError?
        guard SecTrustEvaluateWithError(evaluation, &error) else {
            if let error, CFErrorGetCode(error) == Int(errSecCertificateRevoked) { throw EvidenceError.revokedCertificate }
            throw EvidenceError.untrustedCertificate
        }

        guard let verifiedChain = SecTrustCopyCertificateChain(evaluation) as? [SecCertificate],
              let anchor = verifiedChain.last else { throw EvidenceError.untrustedCertificate }

        return EvidenceTimestamp(
            signedAt: issued,
            signedTimeDER: String(decoding: fields[4].value, as: UTF8.self),
            signer: SecCertificateCopySubjectSummary(token.signer.certificate) as String? ?? "",
            signerOrganization: signerOrganization(token.signer.certificate),
            serialNumber: serial,
            policy: policy,
            certificateSHA256: Data(SHA256.hash(data: token.signer.bytes)).evidenceHex,
            trustAnchorSHA256: Data(SHA256.hash(data: SecCertificateCopyData(anchor) as Data)).evidenceHex,
            nonceCheck: nonceCheck
        )
    }

    private static func signerOrganization(_ certificate: SecCertificate) -> String? {
        let values = SecCertificateCopyValues(certificate, [kSecOIDX509V1SubjectName] as CFArray, nil) as? [String: Any]
        let subject = values?[kSecOIDX509V1SubjectName as String] as? [String: Any]
        let attributes = subject?[kSecPropertyKeyValue as String] as? [[String: Any]]
        return attributes?.first { $0[kSecPropertyKeyLabel as String] as? String == "2.5.4.10" }?[
            kSecPropertyKeyValue as String
        ] as? String
    }

    static func tokenNode(_ bytes: Data) throws -> EvidenceDER.Node {
        let node = try EvidenceDER.parse(bytes)
        let fields = try node.children(0x30)
        guard let first = fields.first else { throw EvidenceError.malformedTimestamp }
        if first.tag == 0x06 { return node }
        let status = try first.children(0x30)
        guard let code = try status.first?.unsignedInteger(),
              [Data([0]), Data([1])].contains(code) else { throw EvidenceError.timestampRejected }
        guard fields.count == 2 else { throw EvidenceError.malformedTimestamp }
        return fields[1]
    }

    static func isBareToken(_ bytes: Data) throws -> Bool {
        try EvidenceDER.parse(bytes).children(0x30).first?.tag == 0x06
    }

    private struct Imprint: Equatable {
        let algorithm: EvidenceCMS.Digest
        let digest: Data
    }

    private static func decodeImprint(_ node: EvidenceDER.Node) throws -> Imprint {
        let fields = try node.children(0x30)
        guard fields.count == 2, fields[1].tag == 0x04 else { throw EvidenceError.malformedTimestamp }
        return try Imprint(algorithm: EvidenceCMS.Digest(algorithm: fields[0]), digest: fields[1].value)
    }

    private static func takeNonce(from fields: inout ArraySlice<EvidenceDER.Node>) throws -> Data? {
        guard let first = fields.first, first.tag == 0x02 else { return nil }
        fields.removeFirst()
        let nonce = try first.unsignedInteger()
        guard nonce.count <= 32 else { throw EvidenceError.malformedTimestamp }
        return nonce
    }

    private static func checkRequest(
        _ bytes: Data?, imprint: Imprint, nonce: Data?, policy: String
    ) throws -> EvidenceTimestamp.NonceCheck {
        guard let bytes else { return .requestUnavailable }
        let fields = try EvidenceDER.parse(bytes).children(0x30)
        guard fields.count >= 2, try fields[0].unsignedInteger() == Data([1]) else {
            throw EvidenceError.malformedTimestamp
        }
        guard try decodeImprint(fields[1]) == imprint else { throw EvidenceError.mismatchedTimestamp }
        var optional = ArraySlice(fields.dropFirst(2))
        if let requestedPolicy = optional.first, requestedPolicy.tag == 0x06 {
            guard try requestedPolicy.oid() == policy else { throw EvidenceError.mismatchedTimestamp }
            optional.removeFirst()
        }
        let requestedNonce = try takeNonce(from: &optional)
        if let certificateRequest = optional.first, certificateRequest.tag == 0x01 {
            guard certificateRequest.encoded == Data([0x01, 0x01, 0xff]) else { throw EvidenceError.malformedTimestamp }
            optional.removeFirst()
        }
        guard optional.isEmpty else { throw EvidenceError.malformedTimestamp }
        if let requestedNonce {
            guard nonce == requestedNonce else { throw EvidenceError.mismatchedTimestamp }
            return .matched
        }
        return .nonceNotRequested
    }

    private static let utcGregorian: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return calendar
    }()

    private static func parseDate(_ field: EvidenceDER.Node) throws -> Date {
        guard field.tag == 0x18, let text = String(data: field.value, encoding: .ascii), text.last == "Z" else {
            throw EvidenceError.malformedTimestamp
        }
        let parts = text.dropLast().split(separator: ".", omittingEmptySubsequences: false)
        guard let seconds = parts.first, seconds.count == 14, (1...2).contains(parts.count),
              parts.allSatisfy({ !$0.isEmpty && $0.utf8.allSatisfy { (48...57).contains($0) } }) else {
            throw EvidenceError.malformedTimestamp
        }
        let digits = Array(seconds.utf8).map { Int($0 - 48) }
        let year = digits[0] * 1000 + digits[1] * 100 + digits[2] * 10 + digits[3]
        let month = digits[4] * 10 + digits[5]
        let day = digits[6] * 10 + digits[7]
        let hour = digits[8] * 10 + digits[9]
        let minute = digits[10] * 10 + digits[11]
        let second = digits[12] * 10 + digits[13]
        let components = DateComponents(
            calendar: utcGregorian, timeZone: utcGregorian.timeZone,
            year: year, month: month, day: day, hour: hour, minute: minute, second: second
        )
        guard components.isValidDate(in: utcGregorian),
              let date = utcGregorian.date(from: components) else {
            throw EvidenceError.malformedTimestamp
        }
        let fraction = parts.count == 2 ? (Double("0." + parts[1]) ?? 0) : 0
        return date.addingTimeInterval(fraction)
    }
}
