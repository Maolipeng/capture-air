import CryptoKit
import Foundation
import Security

/// The RFC 3161 subset of CMS: one signer, embedded TSTInfo, and signed attributes.
struct EvidenceCMS {
    private static let tstInfoOID = "1.2.840.113549.1.9.16.1.4"

    let content: Data
    let signer: Certificate
    let chain: [SecCertificate]

    init(_ token: EvidenceDER.Node) throws {
        let contentInfo = try token.children(0x30)
        guard contentInfo.count == 2, try contentInfo[0].oid() == "1.2.840.113549.1.7.2" else {
            throw EvidenceError.malformedTimestamp
        }
        let container = try contentInfo[1].children(0xa0)
        guard container.count == 1 else { throw EvidenceError.malformedTimestamp }
        let signedData = try container[0].children(0x30)
        guard signedData.count == 5 || signedData.count == 6,
              try signedData[0].unsignedInteger() == Data([3]),
              let signerSet = signedData.last else {
            throw EvidenceError.malformedTimestamp
        }

        let payload = try signedData[2].children(0x30)
        guard payload.count == 2, try payload[0].oid() == Self.tstInfoOID else { throw EvidenceError.malformedTimestamp }
        let embedded = try payload[1].children(0xa0)
        guard embedded.count == 1, embedded[0].tag == 0x04 else { throw EvidenceError.malformedTimestamp }
        let content = embedded[0].value

        let certificateNodes = try signedData[3].children(0xa0)
        guard (1...16).contains(certificateNodes.count),
              signedData.count == 5 || signedData[4].tag == 0xa1 else { throw EvidenceError.malformedTimestamp }
        let certificates = try certificateNodes.map(Certificate.init)
        let signers = try signerSet.children(0x31)
        guard signers.count == 1 else { throw EvidenceError.invalidSignature }
        let fields = try signers[0].children(0x30)
        guard fields.count == 6 || (fields.count == 7 && fields[6].tag == 0xa1), fields[5].tag == 0x04 else {
            throw EvidenceError.invalidSignature
        }

        let signer = try Self.selectSigner(fields[1], version: fields[0].unsignedInteger(), from: certificates)
        let digest = try Digest(algorithm: fields[2])
        let declaredDigests = try signedData[1].children(0x31)
        guard !declaredDigests.isEmpty,
              declaredDigests.contains(where: { (try? Digest(algorithm: $0)) == digest }) else {
            throw EvidenceError.invalidSignature
        }
        let attributes = try Self.signedAttributes(fields[3])
        guard let type = attributes["1.2.840.113549.1.9.3"], try type.oid() == Self.tstInfoOID,
              let messageDigest = attributes["1.2.840.113549.1.9.4"], messageDigest.tag == 0x04,
              messageDigest.value == digest.hash(content) else {
            throw EvidenceError.invalidSignature
        }
        try Self.checkCertificateBinding(attributes, signer: signer)

        let algorithm = try digest.signatureAlgorithm(fields[4])
        let signedBytes = EvidenceDER.wrap(0x31, fields[3].value)
        guard let key = SecCertificateCopyKey(signer.certificate),
              SecKeyIsAlgorithmSupported(key, .verify, algorithm),
              SecKeyVerifySignature(key, algorithm, signedBytes as CFData, fields[5].value as CFData, nil) else {
            throw EvidenceError.invalidSignature
        }

        self.signer = signer
        self.content = content
        self.chain = [signer.certificate] + certificates.filter { $0.bytes != signer.bytes }.map(\.certificate)
    }

    private static func selectSigner(_ identifier: EvidenceDER.Node, version: Data, from certificates: [Certificate]) throws -> Certificate {
        let matches: [Certificate]
        switch identifier.tag {
        case 0x30 where version == Data([1]):
            let fields = try identifier.children(0x30)
            guard fields.count == 2 else { throw EvidenceError.invalidSignature }
            let serial = try fields[1].unsignedInteger()
            matches = certificates.filter { $0.issuer == fields[0].encoded && $0.serial == serial }
        case 0x80 where version == Data([3]):
            guard !identifier.value.isEmpty else { throw EvidenceError.invalidSignature }
            matches = certificates.filter { $0.subjectKeyIdentifier == identifier.value }
        default:
            throw EvidenceError.invalidSignature
        }
        guard matches.count == 1 else { throw EvidenceError.invalidSignature }
        return matches[0]
    }

    private static func signedAttributes(_ node: EvidenceDER.Node) throws -> [String: EvidenceDER.Node] {
        let fields = try node.children(0xa0)
        var values: [String: EvidenceDER.Node] = [:]
        var previous: Data?
        for attribute in fields {
            if let previous, attribute.encoded.lexicographicallyPrecedes(previous) {
                throw EvidenceError.malformedTimestamp
            }
            previous = attribute.encoded
            let pair = try attribute.children(0x30)
            guard pair.count == 2 else { throw EvidenceError.malformedTimestamp }
            let key = try pair[0].oid()
            let items = try pair[1].children(0x31)
            guard !items.isEmpty else { throw EvidenceError.malformedTimestamp }
            // Unrelated attributes may legitimately have several values.
            if ["1.2.840.113549.1.9.3", "1.2.840.113549.1.9.4",
                "1.2.840.113549.1.9.16.2.12", "1.2.840.113549.1.9.16.2.47"].contains(key) {
                guard items.count == 1, values.updateValue(items[0], forKey: key) == nil else {
                    throw EvidenceError.invalidSignature
                }
            }
        }
        return values
    }

    private static func checkCertificateBinding(_ attributes: [String: EvidenceDER.Node], signer: Certificate) throws {
        let v1 = attributes["1.2.840.113549.1.9.16.2.12"]
        let v2 = attributes["1.2.840.113549.1.9.16.2.47"]
        guard v1 != nil || v2 != nil else { throw EvidenceError.invalidSignature }
        for (attribute, legacy) in [(v1, true), (v2, false)] {
            guard let attribute else { continue }
            guard let sequence = try attribute.children(0x30).first,
                  let first = try sequence.children(0x30).first else { throw EvidenceError.invalidSignature }
            var fields = ArraySlice(try first.children(0x30))
            var expected = legacy ? Data(Insecure.SHA1.hash(data: signer.bytes)) : Digest.sha256.hash(signer.bytes)
            if !legacy, let algorithm = fields.first, algorithm.tag == 0x30 {
                expected = try Digest(algorithm: algorithm).hash(signer.bytes)
                fields.removeFirst()
            }
            guard let digest = fields.popFirst(), digest.tag == 0x04, digest.value == expected else {
                throw EvidenceError.invalidSignature
            }
            if let issuerSerial = fields.popFirst() {
                let identity = try issuerSerial.children(0x30)
                guard identity.count == 2, try identity[1].unsignedInteger() == signer.serial,
                      try identity[0].children(0x30).contains(where: { $0.tag == 0xa4 && $0.value == signer.issuer }) else {
                    throw EvidenceError.invalidSignature
                }
            }
            guard fields.isEmpty else { throw EvidenceError.invalidSignature }
        }
    }

    struct Certificate {
        let certificate: SecCertificate
        let bytes: Data
        let serial: Data
        let issuer: Data
        let subject: Data
        let extensions: [String: (critical: Bool, value: Data)]

        init(_ node: EvidenceDER.Node) throws {
            guard let certificate = SecCertificateCreateWithData(nil, node.encoded as CFData),
                  let tbs = try node.children(0x30).first else { throw EvidenceError.malformedTimestamp }
            var fields = ArraySlice(try tbs.children(0x30))
            if fields.first?.tag == 0xa0 { fields.removeFirst() }
            guard fields.count >= 6 else { throw EvidenceError.malformedTimestamp }
            let start = fields.startIndex
            self.certificate = certificate
            bytes = node.encoded
            serial = try fields[start].unsignedInteger()
            issuer = fields[start + 2].encoded
            subject = fields[start + 4].encoded
            extensions = try Self.readExtensions(fields.dropFirst(6).first { $0.tag == 0xa3 })
        }

        var subjectKeyIdentifier: Data? {
            guard let ext = extensions["2.5.29.14"],
                  let node = try? EvidenceDER.parse(ext.value), node.tag == 0x04 else { return nil }
            return node.value
        }

        func matchesSubjectName(_ name: EvidenceDER.Node) throws -> Bool {
            if name.tag == 0xa4, name.value == subject { return true }
            guard let names = extensions["2.5.29.17"] else { return false }
            return try EvidenceDER.parse(names.value).children(0x30).contains { $0.encoded == name.encoded }
        }

        func checkTimestampUsage() throws {
            guard let ext = extensions["2.5.29.37"], ext.critical else { throw EvidenceError.untrustedCertificate }
            let usages = try EvidenceDER.parse(ext.value).children(0x30)
            guard usages.count == 1, try usages[0].oid() == "1.3.6.1.5.5.7.3.8" else {
                throw EvidenceError.untrustedCertificate
            }
            if let keyUsage = extensions["2.5.29.15"] {
                let bits = try EvidenceDER.parse(keyUsage.value)
                guard bits.tag == 0x03, bits.value.count >= 2, bits.value[1] & 0xc0 != 0 else {
                    throw EvidenceError.untrustedCertificate
                }
            }
        }

        private static func readExtensions(_ node: EvidenceDER.Node?) throws -> [String: (Bool, Data)] {
            guard let node else { return [:] }
            let explicit = try node.children(0xa3)
            guard explicit.count == 1 else { throw EvidenceError.malformedTimestamp }
            var extensions: [String: (Bool, Data)] = [:]
            for ext in try explicit[0].children(0x30) {
                let fields = try ext.children(0x30)
                guard (2...3).contains(fields.count), let value = fields.last, value.tag == 0x04 else {
                    throw EvidenceError.malformedTimestamp
                }
                let critical = fields.count == 3
                guard !critical || fields[1].encoded == Data([0x01, 0x01, 0xff]),
                      try extensions.updateValue((critical, value.value), forKey: fields[0].oid()) == nil else {
                    throw EvidenceError.malformedTimestamp
                }
            }
            return extensions
        }
    }

    enum Digest: String {
        case sha256 = "2.16.840.1.101.3.4.2.1"
        case sha384 = "2.16.840.1.101.3.4.2.2"
        case sha512 = "2.16.840.1.101.3.4.2.3"

        init(algorithm: EvidenceDER.Node) throws {
            let fields = try algorithm.children(0x30)
            guard let type = fields.first,
                  fields.count == 1 || (fields.count == 2 && fields[1].encoded == Data([0x05, 0])) else {
                throw EvidenceError.invalidSignature
            }
            let oid = try type.oid()
            guard let digest = Self(rawValue: oid) else { throw EvidenceError.unsupportedAlgorithm(oid) }
            self = digest
        }

        func hash(_ bytes: Data) -> Data {
            switch self {
            case .sha256: Data(SHA256.hash(data: bytes))
            case .sha384: Data(SHA384.hash(data: bytes))
            case .sha512: Data(SHA512.hash(data: bytes))
            }
        }

        func signatureAlgorithm(_ node: EvidenceDER.Node) throws -> SecKeyAlgorithm {
            let fields = try node.children(0x30)
            guard let type = fields.first else { throw EvidenceError.invalidSignature }
            let oid = try type.oid()
            let rsaParameters = fields.count == 1 || (fields.count == 2 && fields[1].encoded == Data([0x05, 0]))
            switch (self, oid) {
            case (.sha256, "1.2.840.10045.4.3.2") where fields.count == 1: return .ecdsaSignatureMessageX962SHA256
            case (.sha384, "1.2.840.10045.4.3.3") where fields.count == 1: return .ecdsaSignatureMessageX962SHA384
            case (.sha512, "1.2.840.10045.4.3.4") where fields.count == 1: return .ecdsaSignatureMessageX962SHA512
            case (.sha256, "1.2.840.113549.1.1.1"), (.sha256, "1.2.840.113549.1.1.11"):
                if rsaParameters { return .rsaSignatureMessagePKCS1v15SHA256 }
            case (.sha384, "1.2.840.113549.1.1.1"), (.sha384, "1.2.840.113549.1.1.12"):
                if rsaParameters { return .rsaSignatureMessagePKCS1v15SHA384 }
            case (.sha512, "1.2.840.113549.1.1.1"), (.sha512, "1.2.840.113549.1.1.13"):
                if rsaParameters { return .rsaSignatureMessagePKCS1v15SHA512 }
            case (_, "1.2.840.113549.1.1.10"):
                return try pssAlgorithm(fields)
            default:
                throw EvidenceError.unsupportedAlgorithm(oid)
            }
            throw EvidenceError.invalidSignature
        }

        private func pssAlgorithm(_ fields: [EvidenceDER.Node]) throws -> SecKeyAlgorithm {
            // Security.framework uses MGF1 with the selected hash and a salt as long as that hash.
            guard fields.count == 2 else { throw EvidenceError.invalidSignature }
            let parameters = try fields[1].children(0x30)
            guard parameters.count == 3,
                  let hash = try parameters[0].children(0xa0).onlyElement,
                  try Digest(algorithm: hash) == self,
                  let mask = try parameters[1].children(0xa1).onlyElement,
                  let salt = try parameters[2].children(0xa2).onlyElement else {
                throw EvidenceError.unsupportedAlgorithm("RSA-PSS")
            }
            let maskFields = try mask.children(0x30)
            guard maskFields.count == 2, try maskFields[0].oid() == "1.2.840.113549.1.1.8",
                  try Digest(algorithm: maskFields[1]) == self else {
                throw EvidenceError.unsupportedAlgorithm("RSA-PSS")
            }
            let saltLength = try salt.unsignedInteger()
            switch self {
            case .sha256 where saltLength == Data([32]): return .rsaSignatureMessagePSSSHA256
            case .sha384 where saltLength == Data([48]): return .rsaSignatureMessagePSSSHA384
            case .sha512 where saltLength == Data([64]): return .rsaSignatureMessagePSSSHA512
            default: throw EvidenceError.unsupportedAlgorithm("RSA-PSS")
            }
        }
    }
}

private extension Array {
    var onlyElement: Element? { count == 1 ? first : nil }
}
