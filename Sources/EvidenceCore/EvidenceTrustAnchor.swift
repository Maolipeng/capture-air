import CryptoKit
import Foundation
import Security

/// A certificate supplied independently by the verifier.
public struct EvidenceTrustAnchor: Sendable {
    public let subject: String
    public let sha256: String
    public let der: Data

    init(_ bytes: Data) throws {
        let certificate: Data
        if let rawText = String(data: bytes, encoding: .utf8) {
            let cleaned = rawText.hasPrefix("\u{FEFF}") ? String(rawText.dropFirst()) : rawText
            if cleaned.contains("-----BEGIN CERTIFICATE-----") {
                let fields = cleaned.components(separatedBy: "-----")
                // Require exactly one PEM certificate block (optional human-readable comment lines around it are fine).
                guard fields.count == 5,
                      fields[1] == "BEGIN CERTIFICATE", fields[3] == "END CERTIFICATE",
                      let decoded = Data(base64Encoded: fields[2].filter { !$0.isWhitespace }) else {
                    throw EvidenceError.untrustedCertificate
                }
                certificate = decoded
            } else {
                certificate = bytes
            }
        } else {
            certificate = bytes
        }
        guard let parsed = SecCertificateCreateWithData(nil, certificate as CFData) else {
            throw EvidenceError.untrustedCertificate
        }
        der = SecCertificateCopyData(parsed) as Data
        let decoded = try EvidenceCMS.Certificate(EvidenceDER.parse(der))
        guard let constraints = decoded.extensions["2.5.29.19"],
              try EvidenceDER.parse(constraints.value).children(0x30).first?.encoded == Data([0x01, 0x01, 0xff]) else {
            throw EvidenceError.untrustedCertificate
        }
        subject = SecCertificateCopySubjectSummary(parsed) as String? ?? ""
        sha256 = Data(SHA256.hash(data: der)).evidenceHex
    }
}
