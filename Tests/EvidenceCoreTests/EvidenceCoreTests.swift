import CryptoKit
import Foundation
import XCTest
@testable import EvidenceCore

final class EvidenceCoreTests: XCTestCase {
    private var tempRoot: URL!

    override func setUpWithError() throws {
        tempRoot = FileManager.default.temporaryDirectory
            .appending(path: "capture-air-evidence-tests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let tempRoot {
            try? FileManager.default.removeItem(at: tempRoot)
        }
    }

    // MARK: - Built-in Trust Anchors & Archive Basics

    func testBuiltInAnchorsParseAsValidCAsAndMatchFingerprints() throws {
        let expected: [EvidenceTimestampProvider: String] = [
            .sectigo: "e793c9b02fd8aa13e21c31228accb08119643b749c898964b1746d46c3d4cbd2",
            .dfn: "3cdc2c9e9e5a36cb5888fd1796cb912f846253b682c1b32057532033510c7bb6",
            .freeTSA: "a6379e7cecc05faa3cbf076013d745e327bbbaa38c0b9af22469d4701d18aabc",
        ]
        for provider in EvidenceTimestampProvider.allCases {
            let anchor = try EvidenceTrustAnchor(provider.anchor)
            XCTAssertEqual(anchor.sha256, expected[provider])
            XCTAssertEqual(provider.anchorSHA256, expected[provider])
            XCTAssertEqual(EvidenceTimestampProvider.builtIn(matchingAnchorSHA256: anchor.sha256), provider)
        }
    }

    func testArchiveProvenanceVerifyTamperMissingAndExport() async throws {
        let store = EvidenceStore(root: tempRoot.appending(path: "vault"), appVersion: "0.4.5-test")
        let sample = tempRoot.appending(path: "sample.png")
        let payload = Data("Capture Air unedited capture bytes".utf8)
        try payload.write(to: sample)

        let capturedAt = Date(timeIntervalSince1970: 1_735_689_600)
        let manifest = try await store.archive([
            EvidenceInput(url: sample, displayName: "证据截图.png", source: .uneditedCapture, sourceApp: "Safari", capturedAt: capturedAt)
        ])
        XCTAssertEqual(manifest.files.count, 1)
        XCTAssertEqual(manifest.files[0].name, "证据截图.png")
        XCTAssertEqual(manifest.files[0].path, "originals/1.png")
        XCTAssertEqual(manifest.files[0].source, .uneditedCapture)
        XCTAssertEqual(manifest.files[0].sourceApp, "Safari")
        XCTAssertEqual(manifest.files[0].sha256, Data(SHA256.hash(data: payload)).evidenceHex)

        let verified = try await store.verify(manifest.id)
        if case .absent = verified.timeProof {
            // Expected for local archive without timestamp
        } else {
            XCTFail("Expected absent timeProof")
        }

        // Export and verify exported folder + CN index contains provenance
        let exportParent = tempRoot.appending(path: "exports")
        try FileManager.default.createDirectory(at: exportParent, withIntermediateDirectories: true)
        let exported = try await store.export(manifest.id, into: exportParent)
        let externalVerified = try await store.verify(at: exported)
        XCTAssertEqual(externalVerified.manifest.id, manifest.id)
        XCTAssertEqual(externalVerified.manifest.files[0].source, .uneditedCapture)
        XCTAssertEqual(externalVerified.manifest.files[0].sourceApp, "Safari")
        XCTAssertEqual(externalVerified.manifest.files[0].capturedAt, capturedAt)

        let cnIndex = try String(contentsOf: exported.appending(path: "CN-evidence-index.txt"), encoding: .utf8)
        XCTAssertTrue(cnIndex.contains("未编辑原始截图"))
        XCTAssertTrue(cnIndex.contains("Safari"))
        XCTAssertTrue(cnIndex.contains("本机采集时间（UTC）：2025-01-01T00:00:00Z"))
        let cnGuide = try String(contentsOf: exported.appending(path: "中文核验说明.txt"), encoding: .utf8)
        XCTAssertTrue(cnGuide.contains("openssl dgst -sha256 originals/1.png"))
        XCTAssertTrue(cnGuide.contains("本包没有第三方时间戳"))
        XCTAssertFalse(cnGuide.contains("openssl ts -verify"))

        // Tamper 1 byte in exported original file -> changedFile
        let exportedOriginal = exported.appending(path: "originals/1.png")
        var tampered = try Data(contentsOf: exportedOriginal)
        tampered[0] ^= 0xff
        try tampered.write(to: exportedOriginal)
        do {
            _ = try await store.verify(at: exported)
            XCTFail("Expected tamper error")
        } catch let error as EvidenceError {
            guard case .changedFile("证据截图.png") = error else {
                XCTFail("Unexpected error: \(error)")
                return
            }
        }

        // Delete original file -> missingFile
        try FileManager.default.removeItem(at: exportedOriginal)
        do {
            _ = try await store.verify(at: exported)
            XCTFail("Expected missingFile error")
        } catch let error as EvidenceError {
            guard case .missingFile("证据截图.png") = error else {
                XCTFail("Unexpected error: \(error)")
                return
            }
        }
    }

    func testManifestBackwardCompatibilityWithoutSourceFields() throws {
        let legacyJSON = """
        {
          "appVersion": "0.4.5",
          "archivedAt": "2026-12-10T12:00:00Z",
          "files": [
            {
              "name": "legacy.txt",
              "path": "originals/1.txt",
              "sha256": "2cf24dba5fb0a30e26e83b2ac5b9e29e1b161e5c1fa7425e73043362938b9824",
              "size": 5
            }
          ],
          "id": "11111111-2222-3333-4444-555555555555",
          "version": 1
        }
        """
        let manifest = try EvidenceManifest.decode(Data(legacyJSON.utf8))
        XCTAssertNil(manifest.files[0].source)
        XCTAssertNil(manifest.files[0].sourceApp)
        XCTAssertEqual(manifest.files[0].name, "legacy.txt")
    }

    func testSymlinkInputIsRejected() async throws {
        let store = EvidenceStore(root: tempRoot.appending(path: "vault"), appVersion: "0.4.5-test")
        let target = tempRoot.appending(path: "real.txt")
        try Data("hello".utf8).write(to: target)
        let link = tempRoot.appending(path: "link.txt")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)

        do {
            _ = try await store.archive([link])
            XCTFail("Expected symlink rejection")
        } catch let error as EvidenceError {
            guard case .invalidInput = error else {
                XCTFail("Unexpected error: \(error)")
                return
            }
        }
    }

    // MARK: - Deterministic Local OpenSSL RSA & ECDSA RFC 3161 Cross-Verification

    func testLocalRSATimestampEndToEndAndOpenSSLCrossVerification() async throws {
        let fixture = try makeLocalTSA(name: "rsa", keyType: .rsa2048, eku: "critical,timeStamping")
        try await assertLocalTSARoundTrip(fixture: fixture, digestFlag: "-sha256")
    }

    func testLocalECDSAP384TimestampEndToEndAndOpenSSLCrossVerification() async throws {
        let fixture = try makeLocalTSA(name: "ecdsa384", keyType: .ecdsaP384, eku: "critical,timeStamping")
        try await assertLocalTSARoundTrip(fixture: fixture, digestFlag: "-sha384")
    }

    func testExternalBareTokenWithoutRequestReportsRequestUnavailable() async throws {
        let fixture = try makeLocalTSA(name: "bare", keyType: .rsa2048, eku: "critical,timeStamping")
        let store = EvidenceStore(root: tempRoot.appending(path: "vault-bare"), appVersion: "0.4.5-test")
        let sample = tempRoot.appending(path: "contract.pdf")
        try Data("PDF sample".utf8).write(to: sample)
        let manifest = try await store.archive([sample])

        let reqDir = try await store.exportTimestampRequest(manifest.id, into: tempRoot)
        let tsrURL = tempRoot.appending(path: "bare.tsr")
        let tstURL = tempRoot.appending(path: "bare.tst")
        try issueTimestamp(fixture: fixture, queryURL: reqDir.appending(path: "request.tsq"), responseURL: tsrURL, digestFlag: "-sha256")
        try runOpenSSL(["ts", "-reply", "-in", tsrURL.path, "-token_out", "-out", tstURL.path])

        let anchor = try await store.readTrustAnchor(fixture.caCertURL)
        let attached = try await store.attachTimestamp(manifest.id, response: tstURL, request: nil, trustedAnchor: anchor)
        guard case .verified(let ts) = attached.timeProof else {
            XCTFail("Expected verified bare token, got \(attached.timeProof)")
            return
        }
        XCTAssertEqual(ts.nonceCheck, .requestUnavailable)
        XCTAssertEqual(ts.trustAnchorSHA256, anchor.sha256)
    }

    func testCryptographicNegativeCasesRejected() async throws {
        let validTSA = try makeLocalTSA(name: "valid", keyType: .rsa2048, eku: "critical,timeStamping")
        let otherCA = try makeLocalTSA(name: "other", keyType: .rsa2048, eku: "critical,timeStamping")
        let nonCriticalEKU = try makeLocalTSA(name: "noncrit", keyType: .rsa2048, eku: "timeStamping")
        let multiEKU = try makeLocalTSA(name: "multi", keyType: .rsa2048, eku: "critical,timeStamping,codeSigning")

        let store = EvidenceStore(root: tempRoot.appending(path: "vault-neg"), appVersion: "0.4.5-test")
        let sample = tempRoot.appending(path: "doc.txt")
        try Data("immutable content".utf8).write(to: sample)
        let manifest = try await store.archive([sample])

        let reqDir = try await store.exportTimestampRequest(manifest.id, into: tempRoot)
        let reqURL = reqDir.appending(path: "request.tsq")
        let manifestBytes = try Data(contentsOf: reqDir.appending(path: "manifest.json"))
        let validAnchor = try await store.readTrustAnchor(validTSA.caCertURL)
        let otherAnchor = try await store.readTrustAnchor(otherCA.caCertURL)

        let validTSR = tempRoot.appending(path: "valid.tsr")
        try issueTimestamp(fixture: validTSA, queryURL: reqURL, responseURL: validTSR, digestFlag: "-sha256")
        let validReply = try Data(contentsOf: validTSR)
        let validQuery = try Data(contentsOf: reqURL)

        // 1. Untrusted CA anchor -> untrustedCertificate
        XCTAssertThrowsError(try EvidenceTimestampProtocol.verify(validReply, request: validQuery, manifestBytes: manifestBytes, anchors: [otherAnchor.der])) {
            guard case EvidenceError.untrustedCertificate = $0 else { return XCTFail("Expected untrustedCertificate, got \($0)") }
        }

        // 2. Non-critical EKU certificate -> checkTimestampUsage rejects as untrustedCertificate
        let nonCritCertDER = try pemToDER(nonCriticalEKU.tsaCertURL)
        let nonCritCert = try EvidenceCMS.Certificate(EvidenceDER.parse(nonCritCertDER))
        XCTAssertThrowsError(try nonCritCert.checkTimestampUsage()) {
            guard case EvidenceError.untrustedCertificate = $0 else { return XCTFail("Expected untrustedCertificate, got \($0)") }
        }

        // 3. Multi-purpose EKU (critical, timeStamping + codeSigning) -> checkTimestampUsage rejects
        let multiCertDER = try pemToDER(multiEKU.tsaCertURL)
        let multiCert = try EvidenceCMS.Certificate(EvidenceDER.parse(multiCertDER))
        XCTAssertThrowsError(try multiCert.checkTimestampUsage()) {
            guard case EvidenceError.untrustedCertificate = $0 else { return XCTFail("Expected untrustedCertificate, got \($0)") }
        }

        // 4. Mismatched nonce in request -> mismatchedTimestamp
        let otherRequest = try EvidenceTimestampProtocol.makeRequest(for: manifestBytes)
        XCTAssertThrowsError(try EvidenceTimestampProtocol.verify(validReply, request: otherRequest, manifestBytes: manifestBytes, anchors: [validAnchor.der])) {
            guard case EvidenceError.mismatchedTimestamp = $0 else { return XCTFail("Expected mismatchedTimestamp, got \($0)") }
        }

        // 5. Tampered manifest bytes -> mismatchedTimestamp
        var tamperedManifest = manifestBytes
        tamperedManifest[0] ^= 0x01
        XCTAssertThrowsError(try EvidenceTimestampProtocol.verify(validReply, request: validQuery, manifestBytes: tamperedManifest, anchors: [validAnchor.der])) {
            guard case EvidenceError.mismatchedTimestamp = $0 else { return XCTFail("Expected mismatchedTimestamp, got \($0)") }
        }

        // 6. Corrupted CMS signature byte -> invalidSignature
        var corruptedReply = validReply
        corruptedReply[corruptedReply.count - 5] ^= 0xff
        XCTAssertThrowsError(try EvidenceTimestampProtocol.verify(corruptedReply, request: validQuery, manifestBytes: manifestBytes, anchors: [validAnchor.der])) {
            guard case EvidenceError.invalidSignature = $0 else { return XCTFail("Expected invalidSignature, got \($0)") }
        }
    }

    func testAnnotationsEditAfterTimestampPreservesVerificationAndFillsExportIndex() async throws {
        let fixture = try makeLocalTSA(name: "annot", keyType: .rsa2048, eku: "critical,timeStamping")
        let store = EvidenceStore(root: tempRoot.appending(path: "vault-annot"), appVersion: "0.4.5-test")
        let sample = tempRoot.appending(path: "payslip.pdf")
        try Data("2026-03 payslip bytes".utf8).write(to: sample)

        let manifest = try await store.archive([
            EvidenceInput(url: sample, displayName: "2026-03工资条.pdf", source: .importedFile)
        ])
        let reqFolder = try await store.exportTimestampRequest(manifest.id, into: tempRoot)
        let tsqURL = reqFolder.appending(path: "request.tsq")
        let tsrURL = fixture.dir.appending(path: "annot.tsr")
        try issueTimestamp(fixture: fixture, queryURL: tsqURL, responseURL: tsrURL, digestFlag: "-sha256")
        let anchor = try await store.readTrustAnchor(fixture.caCertURL)
        _ = try await store.attachTimestamp(manifest.id, response: tsrURL, request: tsqURL, trustedAnchor: anchor)

        // Mutate annotations AFTER timestamping: must not affect manifest.json or timestamp verification!
        let notes = EvidenceAnnotations(
            caseName: "劳动争议证据",
            evidenceCode: "E-01",
            category: "工资条",
            purpose: "证明 2026 年 3 月实发薪资构成",
            sourceDetail: "企业邮箱原始附件导出",
            notes: "已保留原始邮件 eml"
        )
        try await store.saveAnnotations(notes, for: manifest.id)

        let listed = try await store.list()
        XCTAssertEqual(listed.first?.annotations?.caseName, "劳动争议证据")
        XCTAssertEqual(listed.first?.annotations?.evidenceCode, "E-01")

        let verified = try await store.verify(manifest.id, trustedAnchor: anchor)
        guard case .verified = verified.timeProof else {
            XCTFail("Expected timestamp verification to still pass after saving annotations")
            return
        }
        XCTAssertNotNil(verified.openSSLCommands)
        XCTAssertTrue(verified.openSSLCommands?.contains("openssl ts -verify") == true)
        XCTAssertTrue(verified.openSSLCommands?.contains("-attime ") == true)

        let exportParent = tempRoot.appending(path: "export-annot")
        try FileManager.default.createDirectory(at: exportParent, withIntermediateDirectories: true)
        let exported = try await store.export(manifest.id, into: exportParent, trustedAnchor: anchor)

        let readme = try String(contentsOf: exported.appending(path: "README.txt"), encoding: .utf8)
        XCTAssertTrue(readme.contains("-attime "))
        let verificationRaw = try String(contentsOf: exported.appending(path: "verification.json"), encoding: .utf8)
        XCTAssertTrue(verificationRaw.contains("\"timestamps/response.tsr\""))
        XCTAssertFalse(verificationRaw.contains("\\/"))

        let cnIndex = try String(contentsOf: exported.appending(path: "CN-evidence-index.txt"), encoding: .utf8)
        XCTAssertTrue(cnIndex.contains("劳动争议证据"))
        XCTAssertTrue(cnIndex.contains("E-01-1"))
        XCTAssertTrue(cnIndex.contains("工资条"))
        XCTAssertTrue(cnIndex.contains("证明 2026 年 3 月实发薪资构成"))
        XCTAssertTrue(cnIndex.contains("企业邮箱原始附件导出"))
        XCTAssertTrue(FileManager.default.fileExists(atPath: exported.appending(path: "annotations.json").path))

        // OpenSSL cross-verify still passes after annotations were added and exported
        try runOpenSSL([
            "ts", "-verify",
            "-data", exported.appending(path: "manifest.json").path,
            "-in", exported.appending(path: "timestamps/response.tsr").path,
            "-CAfile", fixture.caCertURL.path,
        ])
    }

    func testCustomTSAConfigurationValidationPolicyOIDAndPersistence() async throws {
        let fixture = try makeLocalTSA(name: "custom", keyType: .rsa2048, eku: "critical,timeStamping")
        let store = EvidenceStore(root: tempRoot.appending(path: "vault-custom"), appVersion: "0.4.5-test")
        let anchor = try await store.readTrustAnchor(fixture.caCertURL)

        // Reject plain HTTP URL
        XCTAssertThrowsError(try EvidenceCustomTSA(
            name: "Insecure",
            endpointURL: URL(string: "http://tsa.example.com/tsr")!,
            anchor: anchor
        ))

        // Reject invalid policy OID
        XCTAssertThrowsError(try EvidenceCustomTSA(
            name: "BadOID",
            endpointURL: URL(string: "https://tsa.example.com/tsr")!,
            policyOID: "not.an.oid",
            anchor: anchor
        ))

        // Valid HTTPS custom TSA with Basic auth & policy OID
        let valid = try EvidenceCustomTSA(
            name: "Corp TSA",
            endpointURL: URL(string: "https://tsa.example.com/tsr")!,
            policyOID: "1.2.3.4.1",
            anchor: anchor,
            authMode: .basic,
            username: "alice",
            timeoutSeconds: 25
        )
        XCTAssertEqual(valid.authorizationHeader(secret: "s3cr3t"), "Basic YWxpY2U6czNjcjN0")

        // Persist and reload without any secret written to disk
        let configURL = tempRoot.appending(path: "custom-tsa.json")
        let configStore = EvidenceCustomTSAConfigStore(fileURL: configURL)
        try configStore.save([valid])
        let rawJSON = try String(contentsOf: configURL, encoding: .utf8)
        XCTAssertFalse(rawJSON.contains("s3cr3t"))
        XCTAssertEqual(configStore.load(), [valid])

        // Verify DER OID round-trip & policy-bound RFC 3161 request
        let encodedOID = try EvidenceDER.encodeOID("1.2.3.4.1")
        XCTAssertEqual(try EvidenceDER.parse(encodedOID).oid(), "1.2.3.4.1")
        let probe = Data("policy probe".utf8)
        let reqWithPolicy = try EvidenceTimestampProtocol.makeRequest(for: probe, policyOID: "1.2.3.4.1")
        let reqURL = tempRoot.appending(path: "policy.tsq")
        let tsrURL = tempRoot.appending(path: "policy.tsr")
        try reqWithPolicy.write(to: reqURL)
        try issueTimestamp(fixture: fixture, queryURL: reqURL, responseURL: tsrURL, digestFlag: "-sha256")
        let verifiedTS = try EvidenceTimestampProtocol.verify(
            try Data(contentsOf: tsrURL), request: reqWithPolicy, manifestBytes: probe, anchors: [anchor.der]
        )
        XCTAssertEqual(verifiedTS.policy, "1.2.3.4.1")
        XCTAssertEqual(verifiedTS.nonceCheck, .matched)
    }

    func testMultiFileBatchArchiveSingleTimestampAndSingleFileTamper() async throws {
        let fixture = try makeLocalTSA(name: "batch", keyType: .rsa2048, eku: "critical,timeStamping")
        let store = EvidenceStore(root: tempRoot.appending(path: "vault-batch"), appVersion: "0.4.5-test")
        let f1 = tempRoot.appending(path: "f1.png")
        let f2 = tempRoot.appending(path: "f2.png")
        let f3 = tempRoot.appending(path: "f3.mp4")
        try Data("frame-1".utf8).write(to: f1)
        try Data("frame-2".utf8).write(to: f2)
        try Data("video-3".utf8).write(to: f3)

        let manifest = try await store.archive(
            [
                EvidenceInput(url: f1, displayName: "01_login.png", source: .uneditedCapture, sourceApp: "Chrome"),
                EvidenceInput(url: f2, displayName: "02_chat.png", source: .editedImage, sourceApp: "WeChat"),
                EvidenceInput(url: f3, displayName: "03_flow.mp4", source: .rawRecording, sourceApp: "Safari"),
            ],
            annotations: EvidenceAnnotations(caseName: "交付验收包", category: "项目物料集批量存证")
        )
        XCTAssertEqual(manifest.files.count, 3)

        let reqFolder = try await store.exportTimestampRequest(manifest.id, into: tempRoot)
        let tsqURL = reqFolder.appending(path: "request.tsq")
        let tsrURL = fixture.dir.appending(path: "batch.tsr")
        try issueTimestamp(fixture: fixture, queryURL: tsqURL, responseURL: tsrURL, digestFlag: "-sha256")
        let anchor = try await store.readTrustAnchor(fixture.caCertURL)
        _ = try await store.attachTimestamp(manifest.id, response: tsrURL, request: tsqURL, trustedAnchor: anchor)

        // Verify via additionalAnchors (simulating saved custom provider anchors after app restart)
        let exportParent = tempRoot.appending(path: "export-batch")
        try FileManager.default.createDirectory(at: exportParent, withIntermediateDirectories: true)
        let exported = try await store.export(manifest.id, into: exportParent, additionalAnchors: [anchor.der])
        let external = try await store.verify(at: exported, additionalAnchors: [anchor.der])
        guard case .verified = external.timeProof else {
            XCTFail("Expected batch archive verification via additionalAnchors to succeed")
            return
        }

        // Tamper only file #2 -> exact changedFile("02_chat.png")
        let targetFile = exported.appending(path: "originals/2.png")
        try Data("frame-2-tampered".utf8).write(to: targetFile)
        do {
            _ = try await store.verify(at: exported, additionalAnchors: [anchor.der])
            XCTFail("Expected changedFile error for 02_chat.png")
        } catch let error as EvidenceError {
            guard case .changedFile("02_chat.png") = error else {
                XCTFail("Unexpected error: \(error)")
                return
            }
        }
    }

    func testMultipleTimestampsCoexistDeduplicateAndCrossVerifyWithOpenSSL() async throws {
        let rsaTSA = try makeLocalTSA(name: "dual-rsa", keyType: .rsa2048, eku: "critical,timeStamping")
        let ecdsaTSA = try makeLocalTSA(name: "dual-ecdsa", keyType: .ecdsaP384, eku: "critical,timeStamping")
        let store = EvidenceStore(root: tempRoot.appending(path: "vault-dual"), appVersion: "0.4.5-test")
        let sample = tempRoot.appending(path: "contract.pdf")
        try Data("Dual-stamped contract payload".utf8).write(to: sample)

        let manifest = try await store.archive([sample])
        let rsaAnchor = try await store.readTrustAnchor(rsaTSA.caCertURL)
        let ecdsaAnchor = try await store.readTrustAnchor(ecdsaTSA.caCertURL)

        // 1st timestamp (RSA with .tsq)
        let req1Dir = try await store.exportTimestampRequest(manifest.id, into: tempRoot)
        let req1URL = req1Dir.appending(path: "request.tsq")
        let tsr1URL = rsaTSA.dir.appending(path: "first.tsr")
        try issueTimestamp(fixture: rsaTSA, queryURL: req1URL, responseURL: tsr1URL, digestFlag: "-sha256")
        let firstResult = try await store.attachTimestamp(manifest.id, response: tsr1URL, request: req1URL, trustedAnchor: rsaAnchor)
        XCTAssertEqual(firstResult.timestamps.count, 1)

        // Attaching the exact same token again must throw .timestampExists
        do {
            _ = try await store.attachTimestamp(manifest.id, response: tsr1URL, request: req1URL, trustedAnchor: rsaAnchor)
            XCTFail("Expected duplicate timestamp to be rejected")
        } catch let error as EvidenceError {
            guard case .timestampExists = error else {
                XCTFail("Expected timestampExists, got \(error)")
                return
            }
        }

        // 2nd timestamp (ECDSA P-384, bare .tst without .tsq like a portal receipt)
        let req2Dir = try await store.exportTimestampRequest(manifest.id, into: tempRoot)
        let req2URL = req2Dir.appending(path: "request.tsq")
        let tsr2URL = ecdsaTSA.dir.appending(path: "second.tsr")
        let tst2URL = ecdsaTSA.dir.appending(path: "second.tst")
        try issueTimestamp(fixture: ecdsaTSA, queryURL: req2URL, responseURL: tsr2URL, digestFlag: "-sha384")
        try runOpenSSL(["ts", "-reply", "-in", tsr2URL.path, "-token_out", "-out", tst2URL.path])

        let secondResult = try await store.attachTimestamp(
            manifest.id, response: tst2URL, request: nil, trustedAnchor: ecdsaAnchor,
            additionalAnchors: [rsaAnchor.der]
        )
        XCTAssertEqual(secondResult.timestamps.count, 2)
        for check in secondResult.timestamps {
            guard case .verified = check.timeProof else {
                XCTFail("Expected both timestamps verified, got \(check.timeProof)")
                return
            }
        }

        // Export folder with both anchors -> verification.json must record both timestamps
        let exportParent = tempRoot.appending(path: "export-dual")
        try FileManager.default.createDirectory(at: exportParent, withIntermediateDirectories: true)
        let exported = try await store.export(manifest.id, into: exportParent, additionalAnchors: [rsaAnchor.der, ecdsaAnchor.der])

        let verifiedExternal = try await store.verify(at: exported, additionalAnchors: [rsaAnchor.der, ecdsaAnchor.der])
        XCTAssertEqual(verifiedExternal.timestamps.count, 2)

        let reportData = try Data(contentsOf: exported.appending(path: "verification.json"))
        let reportJSON = try XCTUnwrap(JSONSerialization.jsonObject(with: reportData) as? [String: Any])
        let reportTimestamps = try XCTUnwrap(reportJSON["timestamps"] as? [[String: Any]])
        XCTAssertEqual(reportTimestamps.count, 2)

        let cnGuide = try String(contentsOf: exported.appending(path: "中文核验说明.txt"), encoding: .utf8)
        XCTAssertTrue(cnGuide.contains("openssl ts -verify -data manifest.json"))
        XCTAssertTrue(cnGuide.contains("openssl ts -verify -queryfile timestamps/request.tsq"))
        XCTAssertTrue(cnGuide.contains("openssl ts -verify -token_in -data manifest.json"))
        XCTAssertTrue(cnGuide.contains("原请求随机数无法核对"))
        XCTAssertEqual(cnGuide.components(separatedBy: "openssl ts -verify -queryfile").count, 2)
        for check in verifiedExternal.timestamps {
            guard case .verified(let timestamp) = check.timeProof else { return XCTFail("Expected a verified timestamp") }
            let organization = try XCTUnwrap(timestamp.signerOrganization)
            XCTAssertTrue(organization.hasPrefix("CaptureAir Test Issuer "))
            XCTAssertTrue(cnGuide.contains(organization))
            XCTAssertTrue(cnGuide.contains(timestamp.signedTimeDER))
            XCTAssertTrue(cnGuide.contains(timestamp.trustAnchorSHA256))
        }

        // Run the guide's independent verification commands with the appropriate test root for each receipt.
        let verificationCommands = cnGuide.split(separator: "\n")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { $0.hasPrefix("openssl ts -verify") }
        XCTAssertEqual(verificationCommands.count, 3)
        for entry in reportTimestamps {
            let artifact = try XCTUnwrap(entry["artifact"] as? String)
            let anchorSHA = try XCTUnwrap(entry["trustAnchorSHA256"] as? String)
            let caPath = anchorSHA == rsaAnchor.sha256 ? rsaTSA.caCertURL.path : ecdsaTSA.caCertURL.path
            let commands = verificationCommands.filter { $0.contains(" -in \(artifact) ") }
            XCTAssertEqual(commands.count, artifact.hasSuffix(".tst") ? 1 : 2)
            for command in commands {
                let arguments = command.split(separator: " ").dropFirst().map {
                    $0 == "/path/to/trusted-root.pem" ? caPath : String($0)
                }
                try runOpenSSL(arguments, in: exported)
            }
        }
    }

    func testCustomTSARegionBackwardCompatibilityAndMissingCredentialError() async throws {
        let fixture = try makeLocalTSA(name: "region", keyType: .rsa2048, eku: "critical,timeStamping")
        let store = EvidenceStore(root: tempRoot.appending(path: "vault-region"), appVersion: "0.4.5-test")
        let anchor = try await store.readTrustAnchor(fixture.caCertURL)

        // Legacy custom-tsa.json omitting configuredRegion decodes cleanly as .unspecified
        let legacyConfig = """
        [
          {
            "authMode": "bearer",
            "endpointURL": "https://tsa.example.com/tsr",
            "id": "22222222-3333-4444-5555-666666666666",
            "name": "Legacy TSA",
            "rootAnchorDER": "\(anchor.der.base64EncodedString())",
            "rootAnchorSHA256": "\(anchor.sha256)",
            "rootAnchorSubject": "\(anchor.subject)",
            "timeoutSeconds": 20
          }
        ]
        """
        let configURL = tempRoot.appending(path: "legacy-custom-tsa.json")
        try Data(legacyConfig.utf8).write(to: configURL)
        let loaded = EvidenceCustomTSAConfigStore(fileURL: configURL).load()
        XCTAssertEqual(loaded.count, 1)
        XCTAssertEqual(loaded[0].region, .unspecified)

        // Missing credential for bearer-auth custom provider must fail fast with .serviceCredentialUnavailable
        do {
            _ = try await store.testCustomProvider(loaded[0], secret: nil)
            XCTFail("Expected serviceCredentialUnavailable")
        } catch let error as EvidenceError {
            guard case .serviceCredentialUnavailable = error else {
                XCTFail("Expected serviceCredentialUnavailable, got \(error)")
                return
            }
        }

        // Corrupted config file throws via loadThrowing() so UI does not silently overwrite it
        let corruptURL = tempRoot.appending(path: "corrupt-custom-tsa.json")
        try Data("{ invalid json".utf8).write(to: corruptURL)
        XCTAssertThrowsError(try EvidenceCustomTSAConfigStore(fileURL: corruptURL).loadThrowing())
    }

    func testPEMTrustAnchorSupportsBOMAndCommentsButRejectsMultiCertBundles() async throws {
        let fixture = try makeLocalTSA(name: "pem-variants", keyType: .rsa2048, eku: "critical,timeStamping")
        let rawPEM = try String(contentsOf: fixture.caCertURL, encoding: .utf8)
        let baseline = try EvidenceTrustAnchor(Data(rawPEM.utf8))

        // UTF-8 BOM + OpenSSL human-readable header comment before PEM block
        let commentedPEM = "\u{FEFF}Subject: CN=Test Root CA\nIssuer: CN=Test Root CA\n\(rawPEM)\n# trailing note\n"
        let parsed = try EvidenceTrustAnchor(Data(commentedPEM.utf8))
        XCTAssertEqual(parsed.sha256, baseline.sha256)

        // Multi-certificate bundle must still be rejected
        let bundlePEM = rawPEM + "\n" + rawPEM
        XCTAssertThrowsError(try EvidenceTrustAnchor(Data(bundlePEM.utf8)))
    }

    func testIncrementalSingleRecordLookupMatchesStoreLifecycle() async throws {
        let store = EvidenceStore(root: tempRoot.appending(path: "vault-inc"), appVersion: "0.4.5-test")
        let sample = tempRoot.appending(path: "inc.txt")
        try Data("incremental".utf8).write(to: sample)

        let manifest = try await store.archive([sample])
        let initial = await store.record(for: manifest.id)
        XCTAssertEqual(initial?.id, manifest.id)
        XCTAssertNil(initial?.annotations)

        try await store.saveAnnotations(EvidenceAnnotations(caseName: "案件A"), for: manifest.id)
        let updated = await store.record(for: manifest.id)
        XCTAssertEqual(updated?.annotations?.caseName, "案件A")

        try await store.remove(manifest.id)
        let removed = await store.record(for: manifest.id)
        XCTAssertNil(removed)
    }

    // MARK: - Opt-in Live Network Integration Test

    /// Run with: CAPTURE_AIR_LIVE_TSA=1 swift test --filter testLivePublicTSAsEndToEnd
    func testLivePublicTSAsEndToEnd() async throws {
        guard ProcessInfo.processInfo.environment["CAPTURE_AIR_LIVE_TSA"] == "1" else {
            throw XCTSkip("Set CAPTURE_AIR_LIVE_TSA=1 to run live network TSA integration tests.")
        }

        for provider in [EvidenceTimestampProvider.sectigo, .dfn] {
            let store = EvidenceStore(root: tempRoot.appending(path: "vault-\(provider.rawValue)"), appVersion: "0.4.5-test")
            let sample = tempRoot.appending(path: "sample-\(provider.rawValue).txt")
            try Data("Capture Air live TSA test (\(provider.displayName))".utf8).write(to: sample)

            let manifest = try await store.archive([sample])
            let stamped = try await store.timestamp(manifest.id, provider: provider)
            guard case .verified(let ts) = stamped.timeProof else {
                XCTFail("\(provider.displayName): expected verified timestamp, got \(stamped.timeProof)")
                continue
            }
            XCTAssertEqual(ts.trustAnchorSHA256, provider.anchorSHA256)
            XCTAssertEqual(ts.nonceCheck, .matched)

            let reverified = try await store.verify(manifest.id)
            guard case .verified(let ts2) = reverified.timeProof else {
                XCTFail("\(provider.displayName): re-verify failed: \(reverified.timeProof)")
                continue
            }
            XCTAssertEqual(ts2.serialNumber, ts.serialNumber)

            let exportParent = tempRoot.appending(path: "export-\(provider.rawValue)")
            try FileManager.default.createDirectory(at: exportParent, withIntermediateDirectories: true)
            let exported = try await store.export(manifest.id, into: exportParent)
            let external = try await store.verify(at: exported)
            guard case .verified(let ts3) = external.timeProof else {
                XCTFail("\(provider.displayName): external folder verify failed: \(external.timeProof)")
                continue
            }
            XCTAssertEqual(ts3.trustAnchorSHA256, provider.anchorSHA256)

            let readme = try String(contentsOf: exported.appending(path: "README.txt"), encoding: .utf8)
            XCTAssertTrue(readme.contains(provider.anchorSHA256))
        }
    }

    // MARK: - Local OpenSSL Test Harness

    private enum KeyType {
        case rsa2048
        case ecdsaP384
    }

    private struct LocalTSAFixture {
        let dir: URL
        let caCertURL: URL
        let tsaCertURL: URL
        let tsaKeyURL: URL
        let configURL: URL
    }

    private func assertLocalTSARoundTrip(fixture: LocalTSAFixture, digestFlag: String) async throws {
        let store = EvidenceStore(root: tempRoot.appending(path: "vault-\(fixture.dir.lastPathComponent)"), appVersion: "0.4.5-test")
        let sample = tempRoot.appending(path: "file-\(fixture.dir.lastPathComponent).bin")
        try Data("EvidenceCore OpenSSL cross-check payload".utf8).write(to: sample)

        let manifest = try await store.archive([
            EvidenceInput(url: sample, displayName: "screen.png", source: .uneditedCapture, sourceApp: "Xcode")
        ])
        let reqFolder = try await store.exportTimestampRequest(manifest.id, into: tempRoot)
        let tsqURL = reqFolder.appending(path: "request.tsq")
        let tsrURL = fixture.dir.appending(path: "reply.tsr")
        try issueTimestamp(fixture: fixture, queryURL: tsqURL, responseURL: tsrURL, digestFlag: digestFlag)

        let anchor = try await store.readTrustAnchor(fixture.caCertURL)
        let attached = try await store.attachTimestamp(manifest.id, response: tsrURL, request: tsqURL, trustedAnchor: anchor)
        guard case .verified(let ts) = attached.timeProof else {
            XCTFail("Expected verified local TSA timestamp, got \(attached.timeProof)")
            return
        }
        XCTAssertEqual(ts.nonceCheck, .matched)
        XCTAssertEqual(ts.trustAnchorSHA256, anchor.sha256)
        XCTAssertEqual(ts.policy, "1.2.3.4.1")

        let exportParent = tempRoot.appending(path: "out-\(fixture.dir.lastPathComponent)")
        try FileManager.default.createDirectory(at: exportParent, withIntermediateDirectories: true)
        let exported = try await store.export(manifest.id, into: exportParent, trustedAnchor: anchor)

        let verifiedExternal = try await store.verify(at: exported, using: anchor)
        guard case .verified(let ts2) = verifiedExternal.timeProof else {
            XCTFail("Expected external folder verify to succeed")
            return
        }
        XCTAssertEqual(ts2.serialNumber, ts.serialNumber)

        // Independent OpenSSL cross-verification of exported folder!
        try runOpenSSL([
            "ts", "-verify",
            "-data", exported.appending(path: "manifest.json").path,
            "-in", exported.appending(path: "timestamps/response.tsr").path,
            "-CAfile", fixture.caCertURL.path,
        ])
        try runOpenSSL([
            "ts", "-verify",
            "-queryfile", exported.appending(path: "timestamps/request.tsq").path,
            "-in", exported.appending(path: "timestamps/response.tsr").path,
            "-CAfile", fixture.caCertURL.path,
        ])
    }

    private func makeLocalTSA(name: String, keyType: KeyType, eku: String) throws -> LocalTSAFixture {
        let dir = tempRoot.appending(path: "tsa-\(name)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        let caKey = dir.appending(path: "ca.key")
        let caCert = dir.appending(path: "ca.pem")
        let tsaKey = dir.appending(path: "tsa.key")
        let tsaCSR = dir.appending(path: "tsa.csr")
        let tsaCert = dir.appending(path: "tsa.pem")
        let extFile = dir.appending(path: "tsa.ext")
        let serialFile = dir.appending(path: "tsa.serial")
        let configURL = dir.appending(path: "tsa.cnf")

        try "01\n".write(to: serialFile, atomically: true, encoding: .utf8)

        switch keyType {
        case .rsa2048:
            try runOpenSSL(["genpkey", "-algorithm", "RSA", "-pkeyopt", "rsa_keygen_bits:2048", "-out", caKey.path])
            try runOpenSSL(["genpkey", "-algorithm", "RSA", "-pkeyopt", "rsa_keygen_bits:2048", "-out", tsaKey.path])
        case .ecdsaP384:
            try runOpenSSL(["ecparam", "-name", "secp384r1", "-genkey", "-noout", "-out", caKey.path])
            try runOpenSSL(["ecparam", "-name", "secp384r1", "-genkey", "-noout", "-out", tsaKey.path])
        }

        let caConfig = dir.appending(path: "ca.cnf")
        try """
        [req]
        distinguished_name = dn
        x509_extensions = v3_ca
        prompt = no

        [dn]
        CN = CaptureAir Test Root CA \(name)

        [v3_ca]
        basicConstraints = critical, CA:TRUE
        keyUsage = critical, keyCertSign, cRLSign
        subjectKeyIdentifier = hash
        """.write(to: caConfig, atomically: true, encoding: .utf8)

        try runOpenSSL([
            "req", "-x509", "-new", "-key", caKey.path, "-sha256", "-days", "30",
            "-config", caConfig.path,
            "-out", caCert.path,
        ])

        try runOpenSSL([
            "req", "-new", "-key", tsaKey.path,
            "-subj", "/O=CaptureAir Test Issuer \(name)/CN=CaptureAir Test TSA \(name)",
            "-out", tsaCSR.path,
        ])

        try """
        [v3_tsa]
        basicConstraints = critical, CA:FALSE
        keyUsage = critical, digitalSignature
        extendedKeyUsage = \(eku)
        subjectKeyIdentifier = hash
        authorityKeyIdentifier = keyid
        """.write(to: extFile, atomically: true, encoding: .utf8)

        try runOpenSSL([
            "x509", "-req", "-in", tsaCSR.path, "-CA", caCert.path, "-CAkey", caKey.path,
            "-CAcreateserial", "-days", "30", "-sha256",
            "-extfile", extFile.path, "-extensions", "v3_tsa",
            "-out", tsaCert.path,
        ])

        try """
        [tsa]
        default_tsa = tsa_config1

        [tsa_config1]
        dir = \(dir.path)
        serial = \(serialFile.path)
        signer_cert = \(tsaCert.path)
        signer_key = \(tsaKey.path)
        signer_digest = sha256
        default_policy = 1.2.3.4.1
        digests = sha256, sha384, sha512
        accuracy = secs:1
        ess_cert_id_alg = sha256
        """.write(to: configURL, atomically: true, encoding: .utf8)

        return LocalTSAFixture(dir: dir, caCertURL: caCert, tsaCertURL: tsaCert, tsaKeyURL: tsaKey, configURL: configURL)
    }

    private func issueTimestamp(fixture: LocalTSAFixture, queryURL: URL, responseURL: URL, digestFlag: String) throws {
        // Override signer_digest to match digestFlag when testing SHA-384 ECDSA
        let digestName = digestFlag.trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        var configText = try String(contentsOf: fixture.configURL, encoding: .utf8)
        configText = configText.replacingOccurrences(of: "signer_digest = sha256", with: "signer_digest = \(digestName)")
        try configText.write(to: fixture.configURL, atomically: true, encoding: .utf8)

        try runOpenSSL([
            "ts", "-reply",
            "-config", fixture.configURL.path,
            "-queryfile", queryURL.path,
            "-out", responseURL.path,
        ])
    }

    private func pemToDER(_ pemURL: URL) throws -> Data {
        let outURL = tempRoot.appending(path: "cert-\(UUID().uuidString).der")
        try runOpenSSL(["x509", "-in", pemURL.path, "-outform", "DER", "-out", outURL.path])
        return try Data(contentsOf: outURL)
    }

    private func runOpenSSL(_ arguments: [String], in directory: URL? = nil) throws {
        let candidates = ["/opt/homebrew/bin/openssl", "/usr/local/bin/openssl", "/usr/bin/openssl"]
        let executable = candidates.first { FileManager.default.isExecutableFile(atPath: $0) } ?? "/usr/bin/openssl"
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.currentDirectoryURL = directory
        process.arguments = arguments
        let stderr = Pipe()
        let stdout = Pipe()
        process.standardError = stderr
        process.standardOutput = stdout
        try process.run()
        process.waitUntilExit()
        if process.terminationStatus != 0 {
            let err = String(data: stderr.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
            let out = String(data: stdout.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
            XCTFail("openssl \(arguments.joined(separator: " ")) failed (\(process.terminationStatus)): \(out) \(err)")
            throw EvidenceError.invalidService
        }
    }
}
