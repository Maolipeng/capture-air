import AppKit
import CaptureAirCore
import EvidenceCore
import Observation

@MainActor
@Observable
final class EvidenceLibraryModel {
    struct AutomaticService: Identifiable {
        let id: String
        let name: String
    }

    enum OriginalCapture: Sendable {
        case screenshot(CGImage)
        case recording(URL)
        case gif([GIFFrameArchive.Frame], maxLongEdge: Int)
    }

    enum Filter: String, CaseIterable, Identifiable {
        case all, localOnly, timestamped
        var id: Self { self }

        var title: String {
            switch self {
            case .all: L10n.t("全部", "All")
            case .localOnly: L10n.t("仅本地", "Local")
            case .timestamped: L10n.t("已签发", "Stamped")
            }
        }
    }

    struct Notice {
        let text: String
        var isError = false
    }

    private let store: EvidenceStore
    private let customConfigStore: EvidenceCustomTSAConfigStore
    private static let automaticServiceKey = "evidenceAutomaticTimestampService"
    private struct AnnotationSave {
        let revision: UUID
        let draft: EvidenceAnnotations
        var task: Task<Void, Never>?
    }

    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var automaticTasks: [UUID: Task<Void, Never>] = [:]
    private var annotationSaves: [UUID: AnnotationSave] = [:]
    @ObservationIgnored private var sessionAnchors: [UUID: Set<Data>] = [:]
    @ObservationIgnored private var externalAnchors: Set<Data> = []
    @ObservationIgnored private var hasLoadedOnce = false
    @ObservationIgnored private var customConfigLoadFailed = false

    private(set) var records: [EvidenceRecord] = []
    private(set) var customProviders: [EvidenceCustomTSA] = []
    private(set) var selectedID: UUID?
    private(set) var externalFolder: URL?
    private(set) var verification: EvidenceVerification?
    private(set) var operation: String?
    private(set) var notice: Notice?
    private(set) var exportedFolder: URL?
    var pendingExportParent: URL?

    var searchQuery = ""
    var filter: Filter = .all
    var annotationsDraft = EvidenceAnnotations()
    var automaticServiceID: String {
        didSet { UserDefaults.standard.set(automaticServiceID, forKey: Self.automaticServiceKey) }
    }

    var automaticServices: [AutomaticService] {
        EvidenceTimestampProvider.allCases.map { AutomaticService(id: $0.rawValue, name: $0.displayName) }
            + customProviders.map { AutomaticService(id: $0.id.uuidString, name: $0.name) }
    }

    var automaticTimestampEnabled: Bool {
        automaticServices.contains { $0.id == automaticServiceID }
    }

    var selected: EvidenceRecord? { records.first { $0.id == selectedID } }
    var isWorking: Bool { operation != nil }

    var hasUnsavedAnnotations: Bool {
        guard let selected else { return false }
        let saved = selected.annotations ?? EvidenceAnnotations()
        return !matchesDraft(saved) || annotationSaves[selected.id] != nil
    }

    private func matchesDraft(_ snapshot: EvidenceAnnotations) -> Bool {
        var snapshot = snapshot
        snapshot.updatedAt = annotationsDraft.updatedAt
        return snapshot == annotationsDraft
    }

    var filteredRecords: [EvidenceRecord] {
        let q = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        return records.filter { record in
            switch filter {
            case .all: break
            case .localOnly: if record.hasTimestamp { return false }
            case .timestamped: if !record.hasTimestamp { return false }
            }
            guard !q.isEmpty else { return true }
            let fileMatch = record.manifest?.files.contains {
                $0.name.localizedCaseInsensitiveContains(q)
                    || ($0.sourceApp?.localizedCaseInsensitiveContains(q) == true)
            } ?? false
            if fileMatch { return true }
            if let note = record.annotations {
                return note.caseName.localizedCaseInsensitiveContains(q)
                    || note.evidenceCode.localizedCaseInsensitiveContains(q)
                    || note.category.localizedCaseInsensitiveContains(q)
                    || note.purpose.localizedCaseInsensitiveContains(q)
                    || note.sourceDetail.localizedCaseInsensitiveContains(q)
                    || note.notes.localizedCaseInsensitiveContains(q)
            }
            return false
        }
    }

    private var savedCustomAnchors: [Data] {
        customProviders.map(\.rootAnchorDER)
    }

    init(root: URL) {
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "development"
        store = EvidenceStore(root: root, appVersion: version)
        let configURL = root.deletingLastPathComponent().appending(path: "custom-tsa.json")
        customConfigStore = EvidenceCustomTSAConfigStore(fileURL: configURL)
        do {
            customProviders = try customConfigStore.loadThrowing()
        } catch {
            customProviders = []
            customConfigLoadFailed = true
            notice = Notice(
                text: L10n.t("无法读取自定义 TSA 配置文件，已暂停写入以避免覆盖原配置。", "Could not read custom TSA configuration. Saving is paused to avoid overwriting the file."),
                isError: true
            )
        }
        automaticServiceID = UserDefaults.standard.string(forKey: Self.automaticServiceKey) ?? ""
    }

    func refresh() {
        guard !isWorking else { return }
        perform(L10n.t("正在读取归档…", "Reading archives…")) {
            try await self.reload()
        }
    }

    func refreshIfNeeded() {
        guard !hasLoadedOnce, !isWorking else { return }
        refresh()
    }

    func select(_ id: UUID) {
        guard !isWorking, selectedID != id || externalFolder != nil else { return }
        flushUnsavedAnnotationsInBackground()
        externalFolder = nil
        selectedID = id
        verification = nil
        notice = nil
        exportedFolder = nil
        syncAnnotationsDraft()
    }

    @discardableResult
    func archive(_ urls: [URL]) -> Bool {
        archiveInputs(urls.map { EvidenceInput(url: $0, source: .importedFile) })
    }

    @discardableResult
    func archiveInputs(
        _ inputs: [EvidenceInput],
        annotations: EvidenceAnnotations? = nil
    ) -> Bool {
        guard !isWorking, !inputs.isEmpty else { return false }
        flushUnsavedAnnotationsInBackground()
        perform(L10n.t("正在复制文件并计算摘要…", "Copying files and calculating hashes…")) {
            let manifest = try await self.store.archive(inputs, annotations: annotations)
            try await self.upsertOrReload(manifest.id)
            self.externalFolder = nil
            self.selectedID = manifest.id
            self.syncAnnotationsDraft()
            self.verification = nil
            self.notice = Notice(text: L10n.t("已归档到本机。可按需请求第三方时间戳。", "Archived on this Mac. You can request a third-party timestamp next."))
        }
        return true
    }

    @discardableResult
    func archiveImage(
        _ image: CGImage,
        title: String,
        source: EvidenceSourceKind,
        sourceApp: String?,
        capturedAt: Date? = nil
    ) -> Bool {
        guard !isWorking else { return false }
        flushUnsavedAnnotationsInBackground()
        let safeBase = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let displayName = (safeBase.isEmpty ? "capture" : safeBase) + ".png"
        perform(L10n.t("正在生成无损 PNG 并归档…", "Encoding lossless PNG and archiving…")) {
            let tempURL = FileManager.default.temporaryDirectory
                .appending(path: "capture-air-evidence-\(UUID().uuidString).png")
            defer { try? FileManager.default.removeItem(at: tempURL) }
            let png = try await Task.detached(priority: .userInitiated) {
                try ImageDocument.pngData(image)
            }.value
            try png.write(to: tempURL, options: .atomic)
            let input = EvidenceInput(
                url: tempURL, displayName: displayName, source: source, sourceApp: sourceApp, capturedAt: capturedAt
            )
            let manifest = try await self.store.archive([input])
            try await self.upsertOrReload(manifest.id)
            self.externalFolder = nil
            self.selectedID = manifest.id
            self.syncAnnotationsDraft()
            self.verification = nil
            self.notice = Notice(text: L10n.t("已归档到本机。可按需请求第三方时间戳。", "Archived on this Mac. You can request a third-party timestamp next."))
        }
        return true
    }

    func saveAnnotations() {
        guard let record = selected, !isWorking else { return }
        let draft = annotationsDraft
        perform(L10n.t("正在保存证据说明…", "Saving evidence notes…")) {
            try await self.saveCurrentAnnotations(draft, for: record.id)
            self.syncAnnotationsDraft()
            self.notice = Notice(text: L10n.t("已保存说明（不影响已固化清单和时间戳）。", "Saved notes (immutable manifest and timestamps unchanged)."))
        }
    }

    func archiveAutomatically(
        _ capture: OriginalCapture, title: String, sourceApp: String?, capturedAt: Date?, endedAt: Date? = nil,
        onFailure: @escaping @MainActor (String) -> Void
    ) {
        guard automaticTimestampEnabled else { return }
        let serviceID = automaticServiceID
        let safeBase = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let baseName = safeBase.isEmpty ? "capture" : safeBase
        let taskID = UUID()
        let bgTask = Task { @MainActor [weak self] in
            defer { self?.automaticTasks.removeValue(forKey: taskID) }
            guard let self else { return }
            let tempDirectory = FileManager.default.temporaryDirectory
                .appending(path: "capture-air-automatic-\(UUID())", directoryHint: .isDirectory)
            defer { try? FileManager.default.removeItem(at: tempDirectory) }
            let manifest: EvidenceManifest
            do {
                let input = try await Task.detached(priority: .utility) {
                    try Task.checkCancellation()
                    let url: URL
                    let source: EvidenceSourceKind
                    switch capture {
                    case .screenshot(let image):
                        source = .uneditedCapture
                        url = tempDirectory.appending(path: "capture.png")
                        try FileManager.default.createDirectory(at: tempDirectory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
                        try ImageDocument.pngData(image).write(to: url, options: .atomic)
                    case .recording(let recording):
                        source = .rawRecording
                        url = recording
                    case .gif(let frames, let maxLongEdge):
                        source = .rawRecording
                        url = tempDirectory.appending(path: "capture.gif")
                        try FileManager.default.createDirectory(at: tempDirectory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
                        try MediaExporter.exportGIF(frames: frames, maxLongEdge: maxLongEdge, loopCount: 0, to: url)
                    }
                    return EvidenceInput(
                        url: url, displayName: baseName + "." + url.pathExtension, source: source,
                        sourceApp: sourceApp, capturedAt: capturedAt, captureEndedAt: endedAt
                    )
                }.value
                try Task.checkCancellation()
                manifest = try await self.store.archive([input])
            } catch is CancellationError {
                return
            } catch {
                onFailure(L10n.t("无法自动归档原件。", "Could not automatically archive the original."))
                return
            }

            if self.hasLoadedOnce {
                await self.upsertRecord(manifest.id)
            }
            do {
                try Task.checkCancellation()
                if self.automaticServiceID == serviceID {
                    if let provider = EvidenceTimestampProvider(rawValue: serviceID) {
                        _ = try await self.store.timestamp(manifest.id, provider: provider)
                    } else if let provider = self.customProviders.first(where: { $0.id.uuidString == serviceID }) {
                        let secret = provider.authMode == .none ? nil : EvidenceKeychain.readSecret(account: provider.keychainAccount)
                        _ = try await self.store.timestamp(manifest.id, customProvider: provider, secret: secret)
                    }
                }
            } catch is CancellationError {
                return
            } catch {
                onFailure(L10n.t(
                    "原件已归档，自动签发失败。可在存证中手动重试。",
                    "The original was archived. Automatic timestamping failed and can be retried in Evidence."
                ))
            }
            if self.hasLoadedOnce {
                await self.upsertRecord(manifest.id)
            }
        }
        automaticTasks[taskID] = bgTask
    }

    func cancelBackgroundTasksOnTerminate() {
        task?.cancel()
        for bgTask in automaticTasks.values {
            bgTask.cancel()
        }
        automaticTasks.removeAll()
    }

    func revealSelectedInFinder() {
        guard let record = selected else { return }
        Task {
            let dir = await store.recordDirectory(for: record.id)
            NSWorkspace.shared.activateFileViewerSelecting([dir])
        }
    }

    func copyOpenSSLCommands(_ commands: String) {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(commands, forType: .string)
        notice = Notice(text: L10n.t("已复制独立核验命令（shasum + OpenSSL）。", "Copied independent verification commands (shasum + OpenSSL)."))
    }

    func verifySelected(using anchor: EvidenceTrustAnchor? = nil) {
        guard let record = selected, !isWorking else { return }
        verification = nil
        perform(L10n.t("正在重新计算摘要并核验…", "Recalculating hashes and verifying…")) {
            let result = try await self.store.verify(
                record.id, additionalAnchors: self.anchors(for: record.id, adding: anchor)
            )
            self.verification = result
            if let anchor, self.used(anchor, in: result) {
                self.sessionAnchors[record.id, default: []].insert(anchor.der)
            }
        }
    }

    func verifyFolder(_ folder: URL, using anchor: EvidenceTrustAnchor? = nil) {
        guard !isWorking else { return }
        flushUnsavedAnnotationsInBackground()
        selectedID = nil
        if externalFolder != folder { externalAnchors.removeAll() }
        externalFolder = folder
        verification = nil
        perform(L10n.t("正在核验外部证据文件夹…", "Verifying the external evidence folder…")) {
            let extra = Array(self.externalAnchors) + (anchor.map { [$0.der] } ?? [])
            let result = try await self.store.verify(
                at: folder, additionalAnchors: self.savedCustomAnchors + extra
            )
            self.verification = result
            if let anchor, self.used(anchor, in: result) { self.externalAnchors.insert(anchor.der) }
        }
    }

    func requestTimestamp(for recordID: UUID? = nil, from provider: EvidenceTimestampProvider = .sectigo) {
        guard let id = recordID ?? selected?.id, !isWorking else { return }
        perform(L10n.t("正在向 \(provider.displayName) 请求并核验时间戳…", "Requesting and verifying a \(provider.displayName) timestamp…")) {
            self.verification = try await self.store.timestamp(
                id, provider: provider, additionalAnchors: self.anchors(for: id)
            )
            try await self.upsertOrReload(id)
        }
    }

    func requestTimestamp(for recordID: UUID? = nil, from customProvider: EvidenceCustomTSA) {
        guard let id = recordID ?? selected?.id, !isWorking else { return }
        let secret = customProvider.authMode == .none ? nil : EvidenceKeychain.readSecret(account: customProvider.keychainAccount)
        perform(L10n.t("正在向 \(customProvider.name) 请求并核验时间戳…", "Requesting and verifying a \(customProvider.name) timestamp…")) {
            self.verification = try await self.store.timestamp(
                id, customProvider: customProvider, secret: secret, additionalAnchors: self.anchors(for: id)
            )
            try await self.upsertOrReload(id)
        }
    }

    func testCustomProvider(_ provider: EvidenceCustomTSA, secret: String?) async throws -> EvidenceTimestamp {
        try await store.testCustomProvider(provider, secret: secret)
    }

    func addCustomProvider(_ provider: EvidenceCustomTSA, secret: String?) throws {
        guard !customConfigLoadFailed else { throw EvidenceError.invalidService }
        let usesCredentials = provider.authMode != .none
        if usesCredentials {
            guard let secret, !secret.isEmpty,
                  EvidenceKeychain.saveSecret(secret, account: provider.keychainAccount) else {
                throw EvidenceError.serviceCredentialUnavailable
            }
        }
        let next = customProviders + [provider]
        do {
            try customConfigStore.save(next)
        } catch {
            if usesCredentials { EvidenceKeychain.deleteSecret(account: provider.keychainAccount) }
            throw error
        }
        customProviders = next
    }

    func removeCustomProvider(_ provider: EvidenceCustomTSA) {
        var next = customProviders
        next.removeAll { $0.id == provider.id }
        do {
            try customConfigStore.save(next)
        } catch {
            notice = Notice(text: Self.message(for: error), isError: true)
            return
        }
        EvidenceKeychain.deleteSecret(account: provider.keychainAccount)
        customProviders = next
        if automaticServiceID == provider.id.uuidString { automaticServiceID = "" }
    }

    func export(to parent: URL, using anchor: EvidenceTrustAnchor? = nil) {
        guard let record = selected, !isWorking else { return }
        pendingExportParent = nil
        let pendingDraft = hasUnsavedAnnotations ? annotationsDraft : nil
        perform(L10n.t("正在校验并导出证据文件夹…", "Checking and exporting the evidence folder…")) {
            if let pendingDraft {
                try await self.saveCurrentAnnotations(pendingDraft, for: record.id)
                self.syncAnnotationsDraft()
            }
            let anchors = self.anchors(for: record.id, adding: anchor)
            do {
                let folder = try await self.store.export(
                    record.id, into: parent, additionalAnchors: anchors
                )
                if let anchor { self.sessionAnchors[record.id, default: []].insert(anchor.der) }
                self.exportedFolder = folder
                self.notice = Notice(text: L10n.t("已导出 \(folder.lastPathComponent)", "Exported \(folder.lastPathComponent)"))
            } catch EvidenceError.untrustedCertificate where record.hasTimestamp {
                if let anchor {
                    let result = try await self.store.verify(record.id, additionalAnchors: anchors)
                    self.verification = result
                    if self.used(anchor, in: result) {
                        self.sessionAnchors[record.id, default: []].insert(anchor.der)
                    }
                } else {
                    self.pendingExportParent = parent
                }
                throw EvidenceError.untrustedCertificate
            }
        }
    }

    func exportTimestampRequest(to parent: URL, includeProtocolRequest: Bool = true) {
        guard let record = selected, !isWorking else { return }
        let operation = includeProtocolRequest
            ? L10n.t("正在生成 RFC 3161 请求…", "Preparing the RFC 3161 request…")
            : L10n.t("正在导出待签发清单…", "Exporting the manifest for issuance…")
        perform(operation) {
            let folder = try await self.store.exportTimestampRequest(
                record.id, into: parent, includeProtocolRequest: includeProtocolRequest
            )
            self.exportedFolder = folder
            self.notice = Notice(text: includeProtocolRequest
                ? L10n.t("已导出请求和需签发的清单。", "Exported the request and the manifest to timestamp.")
                : L10n.t("已导出待签发的 manifest.json。", "Exported manifest.json for timestamp issuance."))
        }
    }

    func readTrustAnchor(_ url: URL) async throws -> EvidenceTrustAnchor {
        try await store.readTrustAnchor(url)
    }

    func attachTimestamp(_ response: URL, request: URL?, anchor: EvidenceTrustAnchor) {
        guard let record = selected, !isWorking else { return }
        perform(L10n.t("正在核验外部签发材料…", "Verifying the external timestamp…")) {
            self.verification = try await self.store.attachTimestamp(
                record.id, response: response, request: request, trustedAnchor: anchor,
                additionalAnchors: self.anchors(for: record.id)
            )
            self.sessionAnchors[record.id, default: []].insert(anchor.der)
            try await self.upsertOrReload(record.id)
        }
    }

    private func anchors(for recordID: UUID, adding anchor: EvidenceTrustAnchor? = nil) -> [Data] {
        savedCustomAnchors + Array(sessionAnchors[recordID] ?? []) + (anchor.map { [$0.der] } ?? [])
    }

    private func used(_ anchor: EvidenceTrustAnchor, in result: EvidenceVerification) -> Bool {
        result.timestamps.contains {
            guard case .verified(let timestamp) = $0.timeProof else { return false }
            return timestamp.trustAnchorSHA256 == anchor.sha256
        }
    }

    func removeRecord(_ id: UUID) {
        guard !isWorking, records.contains(where: { $0.id == id }) else { return }
        perform(L10n.t("正在删除归档…", "Deleting archive…")) {
            await self.annotationSaves[id]?.task?.value
            try await self.store.remove(id)
            self.annotationSaves.removeValue(forKey: id)
            self.sessionAnchors.removeValue(forKey: id)
            self.records.removeAll { $0.id == id }
            if self.selectedID == id {
                self.selectedID = nil
                self.verification = nil
                self.annotationsDraft = EvidenceAnnotations()
            }
            self.notice = Notice(text: L10n.t("已删除该归档。", "Archive deleted."))
        }
    }

    func cancel() {
        task?.cancel()
    }

    private func syncAnnotationsDraft() {
        let pendingDraft = selectedID.flatMap { annotationSaves[$0]?.draft }
        annotationsDraft = pendingDraft ?? selected?.annotations ?? EvidenceAnnotations()
    }

    private func saveCurrentAnnotations(_ draft: EvidenceAnnotations, for id: UUID) async throws {
        await annotationSaves[id]?.task?.value
        try Task.checkCancellation()
        try await store.saveAnnotations(draft, for: id)
        annotationSaves.removeValue(forKey: id)
        try await upsertOrReload(id)
    }

    private func flushUnsavedAnnotationsInBackground() {
        guard let record = selected, hasUnsavedAnnotations else { return }
        let draft = annotationsDraft
        let id = record.id
        let previous = annotationSaves[id]
        if let previous, previous.task != nil, matchesDraft(previous.draft) { return }
        let revision = UUID()
        let save = Task { @MainActor [weak self] in
            await previous?.task?.value
            guard let self else { return }
            do {
                try await self.store.saveAnnotations(draft, for: id)
                await self.upsertRecord(id)
                if self.annotationSaves[id]?.revision == revision {
                    self.annotationSaves.removeValue(forKey: id)
                }
            } catch {
                guard self.annotationSaves[id]?.revision == revision else { return }
                self.annotationSaves[id]?.task = nil
                if self.selectedID == id {
                    self.notice = Notice(text: Self.message(for: error), isError: true)
                }
            }
        }
        annotationSaves[id] = AnnotationSave(revision: revision, draft: draft, task: save)
    }

    private func upsertOrReload(_ id: UUID) async throws {
        if hasLoadedOnce {
            await upsertRecord(id)
        } else {
            try await reload()
        }
    }

    private func upsertRecord(_ id: UUID) async {
        guard let updated = await store.record(for: id) else {
            records.removeAll { $0.id == id }
            return
        }
        if let idx = records.firstIndex(where: { $0.id == id }) {
            records[idx] = updated
        } else {
            records.append(updated)
            records.sort { ($0.manifest?.archivedAt ?? .distantPast, $0.id.uuidString) > ($1.manifest?.archivedAt ?? .distantPast, $1.id.uuidString) }
        }
    }

    private func reload() async throws {
        records = try await store.list()
        hasLoadedOnce = true
        if let selectedID, !records.contains(where: { $0.id == selectedID }) {
            self.selectedID = nil
            verification = nil
            annotationsDraft = EvidenceAnnotations()
        }
    }

    private func perform(_ label: String, action: @escaping @MainActor () async throws -> Void) {
        guard !isWorking else { return }
        operation = label
        notice = nil
        exportedFolder = nil
        task = Task {
            defer {
                operation = nil
                task = nil
            }
            do {
                try await action()
            } catch is CancellationError {
                notice = Notice(text: L10n.t("操作已取消。", "Operation cancelled."))
            } catch let error as URLError where error.code == .cancelled {
                notice = Notice(text: L10n.t("操作已取消。", "Operation cancelled."))
            } catch {
                notice = Notice(text: Self.message(for: error), isError: true)
            }
        }
    }

    static func message(for error: Error) -> String {
        if let network = error as? URLError {
            switch network.code {
            case .timedOut:
                return L10n.t("时间戳请求超时。可稍后重试。", "The timestamp request timed out. Try again later.")
            case .notConnectedToInternet, .networkConnectionLost:
                return L10n.t("网络未连接或已中断。可联网后重试。", "The network is offline or disconnected. Retry when connected.")
            default:
                return L10n.t("无法连接到时间戳服务。可稍后重试。", "Could not connect to the timestamp service. Try again later.")
            }
        }
        guard let error = error as? EvidenceError else { return error.localizedDescription }
        return switch error {
        case .invalidInput(let name):
            name.isEmpty
                ? L10n.t("每次可归档 1 至 500 个普通文件。", "Select 1 to 500 regular files per archive.")
                : L10n.t("无法读取文件「\(name)」。", "Could not read the file “\(name)”.")
        case .missingFile(let name):
            L10n.t("缺少归档文件「\(name)」。", "The archived file “\(name)” is missing.")
        case .changedFile(let name):
            L10n.t("「\(name)」的大小或摘要与归档记录不一致。", "The size or hash of “\(name)” differs from the archive.")
        case .invalidManifest:
            L10n.t("证据清单损坏或格式版本不受支持。", "The evidence manifest is damaged or uses an unsupported format.")
        case .invalidPackage:
            L10n.t("无法读取证据文件夹。请选择完整导出的文件夹。", "Could not read the evidence folder. Select the complete exported folder.")
        case .incompleteTimestamp:
            L10n.t("时间戳请求或响应文件缺失、不可读或过大。", "The timestamp request or response is missing, unreadable, or too large.")
        case .invalidService:
            L10n.t("时间戳服务配置无效（仅支持 HTTPS 地址及合法策略 OID）。", "Invalid timestamp service configuration (HTTPS URL and valid policy OID required).")
        case .serviceCredentialUnavailable:
            L10n.t("时间戳服务凭据缺失或钥匙串不可用。请检查钥匙串和服务配置。", "The timestamp service credential is missing or Keychain is unavailable. Check Keychain and the service configuration.")
        case .malformedTimestamp:
            L10n.t("时间戳材料格式无效或不受支持。", "The timestamp material uses an invalid or unsupported format.")
        case .timestampRejected:
            L10n.t("时间戳服务拒绝了请求。", "The timestamp service rejected the request.")
        case .mismatchedTimestamp:
            L10n.t("时间戳与证据清单或原始请求不匹配。", "The timestamp does not match the manifest or original request.")
        case .invalidSignature:
            L10n.t("时间戳签名无效。", "The timestamp signature is invalid.")
        case .unsupportedAlgorithm(let identifier):
            L10n.t("此时间戳使用当前版本不支持的算法或参数（\(identifier)）。", "This timestamp uses an unsupported algorithm or parameters (\(identifier)).")
        case .untrustedCertificate:
            L10n.t("证书链无法链接到当前信任锚。外部签发材料可选择独立取得的信任锚重新核验。", "The certificate chain did not match the current trust anchor. For an external timestamp, select an independently obtained anchor to verify again.")
        case .revokedCertificate:
            L10n.t("系统报告时间戳证书已撤销。", "The system reports that the timestamp certificate was revoked.")
        case .httpStatus(401), .httpStatus(403):
            L10n.t("时间戳服务拒绝访问。请检查凭据和该接口的签发权限。", "The timestamp service denied access. Check your credentials and timestamp issuance permissions for this endpoint.")
        case .httpStatus(429):
            L10n.t("时间戳服务已限流。请稍后重试。", "The timestamp service is rate-limiting requests. Try again later.")
        case .httpStatus(let status):
            L10n.t("时间戳服务返回 HTTP \(status)。可以继续使用本地归档。", "The timestamp service returned HTTP \(status). The local archive is available.")
        case .timestampExists:
            L10n.t("这份时间戳已经归档。", "This timestamp is already archived.")
        case .tooManyTimestamps:
            L10n.t("每份归档最多可以保存 32 份时间戳。", "An archive can contain up to 32 timestamps.")
        case .recordBusy:
            L10n.t("此归档正在请求时间戳。", "A timestamp request is in progress for this archive.")
        }
    }
}

extension ImageDocument {
    /// Honest evidence provenance classification for the current rendered composite.
    var evidenceCompositeSourceKind: EvidenceSourceKind {
        if isUneditedComposite {
            .uneditedCapture
        } else if (provenance == .stitchedScroll || provenance == .crossDisplayStitch),
                  !hasNonDestructiveEdits, !hasPixelMutation {
            .stitchedImage
        } else if hasNonDestructiveEdits || hasPixelMutation {
            .editedImage
        } else {
            .importedFile
        }
    }
}
