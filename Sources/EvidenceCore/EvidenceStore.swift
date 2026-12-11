import CryptoKit
import Foundation

public struct EvidenceRecord: Identifiable, Sendable {
    public let id: UUID
    public let manifest: EvidenceManifest?
    public let annotations: EvidenceAnnotations?
    public let hasTimestamp: Bool
}

public struct EvidenceVerification: Sendable {
    public let manifest: EvidenceManifest
    public let timeProof: TimeProof
    public let openSSLCommands: String?
    public let timestamps: [TimestampCheck]

    public struct TimestampCheck: Identifiable, Sendable {
        public let id: String
        public let timeProof: TimeProof
        public let openSSLCommands: String?
    }

    public enum TimeProof: Sendable {
        case absent
        case verified(EvidenceTimestamp)
        case invalid(EvidenceError)
    }

    public init(manifest: EvidenceManifest, timeProof: TimeProof, openSSLCommands: String? = nil) {
        let checks: [TimestampCheck] = if case .absent = timeProof {
            []
        } else {
            [TimestampCheck(id: "legacy", timeProof: timeProof, openSSLCommands: openSSLCommands)]
        }
        self.init(manifest: manifest, timestamps: checks)
    }

    init(manifest: EvidenceManifest, timestamps: [TimestampCheck], selectedID: String? = nil) {
        self.manifest = manifest
        self.timestamps = timestamps
        let selected = timestamps.first { $0.id == selectedID } ?? timestamps.first
        timeProof = selected?.timeProof ?? .absent
        openSSLCommands = selected?.openSSLCommands
    }
}

public actor EvidenceStore {
    private let root: URL
    private let appVersion: String
    private var stamping: Set<UUID> = []

    public init(root: URL, appVersion: String) {
        self.root = root
        self.appVersion = appVersion
    }

    public func list() async throws -> [EvidenceRecord] {
        let root = self.root
        return try await Self.runIO {
            try Self.prepareRoot(root)
            let folders = try FileManager.default.contentsOfDirectory(
                at: root, includingPropertiesForKeys: [.isDirectoryKey], options: .skipsHiddenFiles
            )
            return folders.compactMap { url in
                guard let id = UUID(uuidString: url.lastPathComponent), id.uuidString == url.lastPathComponent else { return nil }
                return Self.readRecord(id: id, at: url)
            }.sorted { ($0.manifest?.archivedAt ?? .distantPast, $0.id.uuidString) > ($1.manifest?.archivedAt ?? .distantPast, $1.id.uuidString) }
        }
    }

    public func record(for id: UUID) async -> EvidenceRecord? {
        let folder = location(id)
        return try? await Self.runIO {
            guard FileManager.default.fileExists(atPath: folder.path) else { return nil }
            return Self.readRecord(id: id, at: folder)
        }
    }

    public func archive(_ urls: [URL]) async throws -> EvidenceManifest {
        try await archive(urls.map { EvidenceInput(url: $0, source: .importedFile) })
    }

    public func archive(_ inputs: [EvidenceInput], annotations: EvidenceAnnotations? = nil) async throws -> EvidenceManifest {
        guard (1...EvidenceManifest.maximumFileCount).contains(inputs.count),
              inputs.allSatisfy({ $0.url.isFileURL }) else {
            throw EvidenceError.invalidInput("")
        }
        let root = self.root
        let appVersion = self.appVersion
        let id = UUID()
        let destination = location(id)
        return try await Self.runIO {
            try Self.prepareRoot(root)
            let stage = try Self.makeStage(in: root)
            defer { try? FileManager.default.removeItem(at: stage) }
            try FileManager.default.createDirectory(at: stage.appending(path: EvidencePackage.originalsName), withIntermediateDirectories: false)

            let entries = try inputs.enumerated().map { index, input in
                let candidateName = input.displayName?.trimmingCharacters(in: .whitespacesAndNewlines)
                let name = (candidateName?.isEmpty == false ? candidateName! : input.url.lastPathComponent)
                let path = EvidenceManifest.path(for: index, originalName: name)
                let access = input.url.startAccessingSecurityScopedResource()
                defer { if access { input.url.stopAccessingSecurityScopedResource() } }
                let result = try EvidencePackage.archiveFile(input.url, to: stage.appending(path: path))
                let cleanedApp = input.sourceApp?.trimmingCharacters(in: .whitespacesAndNewlines)
                return EvidenceManifest.File(
                    path: path,
                    name: name,
                    size: result.size,
                    sha256: result.hash,
                    source: input.source,
                    sourceApp: cleanedApp?.isEmpty == false ? cleanedApp : nil,
                    capturedAt: input.capturedAt,
                    captureEndedAt: input.captureEndedAt
                )
            }
            let manifest = EvidenceManifest(version: 1, id: id, archivedAt: .now, appVersion: appVersion, files: entries)
            try manifest.encoded().write(to: stage.appending(path: EvidencePackage.manifestName), options: .withoutOverwriting)
            if let annotations, !annotations.isEmpty {
                try annotations.encoded().write(to: stage.appending(path: EvidencePackage.annotationsName), options: .withoutOverwriting)
            }
            try Self.publish(stage, to: destination)
            return manifest
        }
    }

    public func readAnnotations(_ id: UUID) async throws -> EvidenceAnnotations {
        let folder = location(id)
        return try await Self.runIO {
            let package = try EvidencePackage(folder)
            return package.annotations() ?? EvidenceAnnotations()
        }
    }

    public func saveAnnotations(_ annotations: EvidenceAnnotations, for id: UUID) async throws {
        let folder = location(id)
        try await Self.runIO {
            _ = try EvidencePackage(folder).manifest()
            let fileURL = folder.appending(path: EvidencePackage.annotationsName)
            if annotations.isEmpty {
                if FileManager.default.fileExists(atPath: fileURL.path) {
                    try FileManager.default.removeItem(at: fileURL)
                }
                return
            }
            var updated = annotations
            updated.updatedAt = .now
            try updated.encoded().write(to: fileURL, options: .atomic)
        }
    }

    public func recordDirectory(for id: UUID) -> URL {
        location(id)
    }

    public func verify(
        _ id: UUID,
        trustedAnchor: EvidenceTrustAnchor? = nil,
        additionalAnchors: [Data] = []
    ) async throws -> EvidenceVerification {
        let folder = location(id)
        let anchors = trustedAnchor.map { [$0.der] } ?? (EvidenceTimestampProvider.allBuiltInAnchors + additionalAnchors)
        return try await Self.runIO {
            let package = try EvidencePackage(folder)
            let (manifest, bytes) = try package.manifest()
            guard manifest.id == id else { throw EvidenceError.invalidManifest }
            return try Self.verifyPackage(package, manifest: manifest, bytes: bytes, trustedAnchors: anchors)
        }
    }

    public func verify(
        at url: URL,
        trustedAnchor: Data? = nil,
        additionalAnchors: [Data] = []
    ) async throws -> EvidenceVerification {
        let anchors = trustedAnchor.map { [$0] } ?? (EvidenceTimestampProvider.allBuiltInAnchors + additionalAnchors)
        return try await Self.runIO {
            let access = url.startAccessingSecurityScopedResource()
            defer { if access { url.stopAccessingSecurityScopedResource() } }
            let package = try EvidencePackage(url)
            let (manifest, bytes) = try package.manifest()
            return try Self.verifyPackage(package, manifest: manifest, bytes: bytes, trustedAnchors: anchors)
        }
    }

    public func verify(
        at url: URL,
        using trustedAnchor: EvidenceTrustAnchor?,
        additionalAnchors: [Data] = []
    ) async throws -> EvidenceVerification {
        try await verify(at: url, trustedAnchor: trustedAnchor?.der, additionalAnchors: additionalAnchors)
    }

    public func readTrustAnchor(_ url: URL) async throws -> EvidenceTrustAnchor {
        try await Self.runIO {
            try EvidenceTrustAnchor(EvidencePackage.readExternalFile(url, maximumSize: 64 * 1024))
        }
    }

    public func exportTimestampRequest(_ id: UUID, into parent: URL, includeProtocolRequest: Bool = true) async throws -> URL {
        let folder = location(id)
        return try await Self.runIO {
            let package = try EvidencePackage(folder)
            let (manifest, bytes) = try package.manifest()
            guard manifest.id == id else { throw EvidenceError.invalidManifest }
            try package.verifyFiles(manifest)
            let access = parent.startAccessingSecurityScopedResource()
            defer { if access { parent.stopAccessingSecurityScopedResource() } }
            let stage = try Self.makeStage(in: parent)
            defer { try? FileManager.default.removeItem(at: stage) }
            try bytes.write(to: stage.appending(path: EvidencePackage.manifestName), options: .withoutOverwriting)
            if includeProtocolRequest {
                try EvidenceTimestampProtocol.makeRequest(for: bytes).write(
                    to: stage.appending(path: EvidencePackage.requestName), options: .withoutOverwriting
                )
            }
            let prefix = includeProtocolRequest ? "Timestamp-Request" : "Timestamp-Manifest"
            let destination = parent.appending(path: "\(prefix)-\(UUID().uuidString.prefix(8))", directoryHint: .isDirectory)
            try Self.publish(stage, to: destination, allowNonExclusiveFallback: true)
            return destination
        }
    }

    public func attachTimestamp(
        _ id: UUID, response url: URL, request: URL?, trustedAnchor: EvidenceTrustAnchor,
        additionalAnchors: [Data] = []
    ) async throws -> EvidenceVerification {
        guard stamping.insert(id).inserted else { throw EvidenceError.recordBusy }
        defer { stamping.remove(id) }
        let folder = location(id)
        return try await Self.runIO {
            let package = try EvidencePackage(folder)
            let (manifest, bytes) = try package.manifest()
            guard manifest.id == id else { throw EvidenceError.invalidManifest }
            try package.verifyFiles(manifest)
            let material = try EvidencePackage.TimestampMaterial(
                query: request.map { try EvidencePackage.readExternalFile($0, maximumSize: 4096) },
                reply: EvidencePackage.readExternalFile(url, maximumSize: EvidenceTimestampProtocol.maximumReplySize)
            )
            _ = try EvidenceTimestampProtocol.verify(
                material.reply, request: material.query, manifestBytes: bytes, anchors: [trustedAnchor.der]
            )
            return try Self.appendTimestamp(
                material, in: folder, manifest: manifest, bytes: bytes,
                additionalAnchors: additionalAnchors + [trustedAnchor.der]
            )
        }
    }

    public func timestamp(
        _ id: UUID, provider: EvidenceTimestampProvider = .sectigo, additionalAnchors: [Data] = []
    ) async throws -> EvidenceVerification {
        try await performTimestamp(
            id,
            policyOID: nil,
            anchor: provider.anchor,
            additionalAnchors: additionalAnchors
        ) { request in
            try await EvidenceTimestampService.response(for: request, provider: provider)
        }
    }

    public func timestamp(
        _ id: UUID, customProvider: EvidenceCustomTSA, secret: String?, additionalAnchors: [Data] = []
    ) async throws -> EvidenceVerification {
        try await performTimestamp(
            id,
            policyOID: customProvider.policyOID,
            anchor: customProvider.rootAnchorDER,
            additionalAnchors: additionalAnchors + [customProvider.rootAnchorDER]
        ) { request in
            try await EvidenceTimestampService.response(for: request, customProvider: customProvider, secret: secret)
        }
    }

    private func performTimestamp(
        _ id: UUID,
        policyOID: String?,
        anchor: Data,
        additionalAnchors: [Data],
        fetch: @Sendable (Data) async throws -> Data
    ) async throws -> EvidenceVerification {
        guard stamping.insert(id).inserted else { throw EvidenceError.recordBusy }
        defer { stamping.remove(id) }
        let folder = location(id)

        let (manifest, bytes, request) = try await Self.runIO {
            let package = try EvidencePackage(folder)
            let (manifest, bytes) = try package.manifest()
            guard manifest.id == id else { throw EvidenceError.invalidManifest }
            try package.verifyFiles(manifest)
            let request = try EvidenceTimestampProtocol.makeRequest(for: bytes, policyOID: policyOID)
            return (manifest, bytes, request)
        }

        let response = try await fetch(request)

        return try await Self.runIO {
            _ = try EvidenceTimestampProtocol.verify(response, request: request, manifestBytes: bytes, anchors: [anchor])
            let current = try EvidencePackage(folder)
            guard try current.manifest().1 == bytes else { throw EvidenceError.invalidManifest }
            try current.verifyFiles(manifest)
            return try Self.appendTimestamp(
                .init(query: request, reply: response),
                in: folder, manifest: manifest, bytes: bytes, additionalAnchors: additionalAnchors
            )
        }
    }

    /// Sends a probe RFC 3161 request for a synthetic digest and verifies the full CMS signature and trust chain.
    public func testCustomProvider(_ provider: EvidenceCustomTSA, secret: String?) async throws -> EvidenceTimestamp {
        let probe = Data("CaptureAir-TSA-Probe-\(UUID().uuidString)".utf8)
        let request = try EvidenceTimestampProtocol.makeRequest(for: probe, policyOID: provider.policyOID)
        let response = try await EvidenceTimestampService.response(for: request, customProvider: provider, secret: secret)
        return try EvidenceTimestampProtocol.verify(
            response, request: request, manifestBytes: probe, anchors: [provider.rootAnchorDER]
        )
    }

    public func export(
        _ id: UUID,
        into parent: URL,
        trustedAnchor: EvidenceTrustAnchor? = nil,
        additionalAnchors: [Data] = []
    ) async throws -> URL {
        let folder = location(id)
        let anchors = trustedAnchor.map { [$0.der] } ?? (EvidenceTimestampProvider.allBuiltInAnchors + additionalAnchors)
        let userSelectedAnchor = trustedAnchor != nil
        return try await Self.runIO {
            let package = try EvidencePackage(folder)
            let (manifest, bytes) = try package.manifest()
            guard manifest.id == id else { throw EvidenceError.invalidManifest }
            let annotations = package.annotations()
            let timestamps = try package.timestampEntries().map { entry in
                let material = try entry.material.get()
                let timestamp = try EvidenceTimestampProtocol.verify(
                    material.reply, request: material.query, manifestBytes: bytes, anchors: anchors
                )
                return EvidenceExportNotes.VerifiedTimestamp(location: entry.location, material: material, timestamp: timestamp)
            }

            let access = parent.startAccessingSecurityScopedResource()
            defer { if access { parent.stopAccessingSecurityScopedResource() } }
            let stage = try Self.makeStage(in: parent)
            defer { try? FileManager.default.removeItem(at: stage) }
            try FileManager.default.createDirectory(at: stage.appending(path: EvidencePackage.originalsName), withIntermediateDirectories: false)
            try package.verifyFiles(manifest, copyingTo: stage)
            try bytes.write(to: stage.appending(path: EvidencePackage.manifestName), options: .withoutOverwriting)
            if let annotations, !annotations.isEmpty {
                try annotations.encoded().write(to: stage.appending(path: EvidencePackage.annotationsName), options: .withoutOverwriting)
            }

            for entry in timestamps {
                let timestampFolder = stage.appending(path: entry.location.relativePath)
                try FileManager.default.createDirectory(at: timestampFolder, withIntermediateDirectories: true)
                try entry.material.write(to: timestampFolder)
            }

            let manifestSHA256 = Data(SHA256.hash(data: bytes)).evidenceHex
            let checksums = ["\(manifestSHA256)  manifest.json"]
                + manifest.files.map { "\($0.sha256)  \($0.path)" }
            try (checksums.joined(separator: "\n") + "\n").write(
                to: stage.appending(path: "SHA256SUMS.txt"), atomically: false, encoding: .utf8
            )
            try EvidenceExportNotes.write(
                to: stage, manifest: manifest, manifestSHA256: manifestSHA256,
                annotations: annotations, timestamps: timestamps, userSelectedAnchor: userSelectedAnchor
            )
            let suffix = UUID().uuidString.prefix(8)
            let destination = parent.appending(path: "Evidence-\(id.uuidString.prefix(8))-\(suffix).evidence", directoryHint: .isDirectory)
            try Self.publish(stage, to: destination, allowNonExclusiveFallback: true)
            return destination
        }
    }

    public func remove(_ id: UUID) async throws {
        guard !stamping.contains(id) else { throw EvidenceError.recordBusy }
        let folder = location(id)
        try await Self.runIO {
            try FileManager.default.removeItem(at: folder)
        }
    }

    private func location(_ id: UUID) -> URL {
        root.appending(path: id.uuidString, directoryHint: .isDirectory)
    }

    /// Runs blocking filesystem / SHA-256 I/O off the actor executor while propagating task cancellation.
    private static func runIO<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
        let task = Task.detached(priority: .userInitiated) {
            try Task.checkCancellation()
            return try work()
        }
        return try await withTaskCancellationHandler {
            try await task.value
        } onCancel: {
            task.cancel()
        }
    }

    private static func readRecord(id: UUID, at url: URL) -> EvidenceRecord {
        let package = try? EvidencePackage(url)
        let manifest = try? package?.manifest().0
        let annotations = package?.annotations()
        return EvidenceRecord(
            id: id,
            manifest: manifest?.id == id ? manifest : nil,
            annotations: annotations,
            hasTimestamp: package?.hasTimestampDirectory() == true
        )
    }

    private static func verifyPackage(
        _ package: EvidencePackage, manifest: EvidenceManifest, bytes: Data, trustedAnchors: [Data]
    ) throws -> EvidenceVerification {
        try package.verifyFiles(manifest)
        return EvidenceVerification(manifest: manifest, timestamps: try verifyTimestamps(
            in: package, bytes: bytes, trustedAnchors: trustedAnchors
        ))
    }

    private static func verifyTimestamps(
        in package: EvidencePackage, bytes: Data, trustedAnchors: [Data]
    ) throws -> [EvidenceVerification.TimestampCheck] {
        do {
            return try package.timestampEntries().map { entry in
                var commands: String?
                let proof: EvidenceVerification.TimeProof
                do {
                    let material = try entry.material.get()
                    let verified = try EvidenceTimestampProtocol.verify(
                        material.reply, request: material.query, manifestBytes: bytes, anchors: trustedAnchors
                    )
                    commands = EvidenceExportNotes.openSSLCommands(
                        material: material, location: entry.location, verifyAt: verified.signedAt
                    )
                    proof = .verified(verified)
                } catch let error as EvidenceError {
                    proof = .invalid(error)
                }
                return EvidenceVerification.TimestampCheck(id: entry.location.id, timeProof: proof, openSSLCommands: commands)
            }
        } catch let error as EvidenceError {
            return [EvidenceVerification.TimestampCheck(id: "timestamps", timeProof: .invalid(error), openSSLCommands: nil)]
        }
    }

    private static func prepareRoot(_ root: URL) throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    }

    private static func makeStage(in parent: URL) throws -> URL {
        let stage = parent.appending(path: ".capture-air-evidence-\(UUID())", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: stage, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        return stage
    }

    private static func appendTimestamp(
        _ material: EvidencePackage.TimestampMaterial, in folder: URL, manifest: EvidenceManifest,
        bytes: Data, additionalAnchors: [Data]
    ) throws -> EvidenceVerification {
        let package = try EvidencePackage(folder)
        let entries = try package.timestampEntries()
        guard entries.count < EvidencePackage.maximumTimestamps else { throw EvidenceError.tooManyTimestamps }
        let token = try EvidenceTimestampProtocol.tokenNode(material.reply).encoded
        for entry in entries {
            if let existing = try? entry.material.get(),
               let existingToken = try? EvidenceTimestampProtocol.tokenNode(existing.reply),
               token == existingToken.encoded {
                throw EvidenceError.timestampExists
            }
        }
        let location = EvidencePackage.TimestampLocation(directoryName: entries.isEmpty ? nil : UUID().uuidString)
        let stage = try makeStage(in: folder)
        defer { try? FileManager.default.removeItem(at: stage) }
        try material.write(to: stage)
        try publish(stage, to: folder.appending(path: location.relativePath))
        let verified = try verifyTimestamps(
            in: package, bytes: bytes, trustedAnchors: EvidenceTimestampProvider.allBuiltInAnchors + additionalAnchors
        )
        return EvidenceVerification(manifest: manifest, timestamps: verified, selectedID: location.id)
    }

    private static func publish(_ stage: URL, to destination: URL, allowNonExclusiveFallback: Bool = false) throws {
        try Task.checkCancellation()
        if renamex_np(stage.path, destination.path, UInt32(RENAME_EXCL)) == 0 {
            return
        }
        let code = errno
        if allowNonExclusiveFallback, code == ENOTSUP {
            var existing = stat()
            if lstat(destination.path, &existing) != 0, errno == ENOENT,
               rename(stage.path, destination.path) == 0 {
                return
            }
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
    }
}
