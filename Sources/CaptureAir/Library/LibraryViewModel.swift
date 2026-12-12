import AppKit
import CaptureAirCore
import EvidenceCore
import Observation
import SwiftUI
import UniformTypeIdentifiers

enum LibraryTab: String, CaseIterable, Identifiable {
    case projectKits, history, clipboard, stash, evidence

    var id: String { rawValue }

    var title: String {
        switch self {
        case .projectKits: L10n.t("项目物料集", "Project Kits")
        case .history: L10n.t("截图历史", "History")
        case .clipboard: L10n.t("剪贴板", "Clipboard")
        case .stash: L10n.t("晾衣架", "Stash")
        case .evidence: L10n.t("存证", "Evidence")
        }
    }

    var icon: String {
        switch self {
        case .projectKits: "shippingbox.fill"
        case .history: "photo.on.rectangle.angled"
        case .clipboard: "doc.on.clipboard"
        case .stash: "tray.full"
        case .evidence: "checkmark.shield"
        }
    }
}

@MainActor
@Observable
final class LibraryViewModel {
    let store: LibraryStore
    let preferences: AppPreferences
    let clipboardMonitor: ClipboardMonitor
    let evidence: EvidenceLibraryModel

    var activeTab: LibraryTab = .history
    var searchText = ""
    var kindFilter: AssetKind? = nil
    var assets: [LibraryAsset] = []
    var clipboardItems: [ClipboardEntry] = []
    var stashItems: [StashEntry] = []
    var projectKits: [ProjectKit] = []
    var selectedProjectKitID: UUID? = nil
    var selectedKitItems: [ProjectKitItem] = []
    var stats = StorageStats(historyCount: 0, historyBytes: 0, clipboardCount: 0, clipboardBytes: 0, stashCount: 0)
    var selectedAssetIDs: Set<UUID> = []
    var showCollageSheet = false
    var showNewNoteSheet = false
    var statusMessage: String?
    private var pendingHistoryDeletions: [UUID] = []
    var canUndoHistoryDeletion: Bool { !pendingHistoryDeletions.isEmpty }

    var onCopyImage: ((CGImage) -> Void)?
    var onCopyText: ((String) -> Void)?
    var onOpenEditor: ((CGImage, CGFloat, String?) -> Void)?
    var onOpenEditableDocument: ((ImageDocument, UUID) -> Void)?
    var onPinImage: ((CGImage, CGFloat) -> Void)?
    var onRecognizeImage: ((CGImage, UUID?) -> Void)?
    var onSaveCollage: ((CGImage) -> Void)?
    var onOpenFloatingClipboard: (() -> Void)?
    var onActiveProjectKitChanged: ((UUID?) -> Void)?
    var onProjectKitsMutated: (() -> Void)?
    @ObservationIgnored private var searchTask: Task<Void, Never>?
    private let thumbnailQueue = DispatchQueue(label: "com.captureair.library-thumbnails", qos: .utility)

    @ObservationIgnored private let assetThumbnailCache: NSCache<NSUUID, NSImage> = {
        let c = NSCache<NSUUID, NSImage>()
        c.countLimit = 120
        c.totalCostLimit = 48 * 1024 * 1024
        return c
    }()

    @ObservationIgnored private let clipboardThumbnailCache: NSCache<NSUUID, NSImage> = {
        let c = NSCache<NSUUID, NSImage>()
        c.countLimit = 80
        c.totalCostLimit = 24 * 1024 * 1024
        return c
    }()

    init(store: LibraryStore, preferences: AppPreferences, clipboardMonitor: ClipboardMonitor) {
        self.store = store
        self.preferences = preferences
        self.clipboardMonitor = clipboardMonitor
        evidence = EvidenceLibraryModel(root: store.rootDirectory.appending(path: "evidence/records", directoryHint: .isDirectory))
        for pending in (try? store.pendingHistoryDeletions()) ?? [] {
            trackHistoryDeletion(id: pending.id, expires: pending.expires)
        }
    }

    func reloadAll() {
        searchTask?.cancel()
        searchTask = nil
        switch activeTab {
        case .history:
            assets = (try? store.fetchAssets(search: searchText, kind: kindFilter)) ?? []
        case .clipboard:
            clipboardItems = (try? store.fetchClipboardEntries(search: searchText)) ?? []
        case .stash:
            stashItems = (try? store.fetchStashEntries()) ?? []
        case .projectKits, .evidence:
            break
        }
        evidence.refreshIfNeeded()
        projectKits = (try? store.fetchProjectKits(includeArchived: true)) ?? []
        if let activeID = preferences.activeProjectKitID, selectedProjectKitID == nil,
           projectKits.contains(where: { $0.id == activeID }) {
            selectedProjectKitID = activeID
        } else if let current = selectedProjectKitID, !projectKits.contains(where: { $0.id == current }) {
            selectedProjectKitID = projectKits.first?.id
        } else if selectedProjectKitID == nil {
            selectedProjectKitID = projectKits.first?.id
        }
        if activeTab == .projectKits {
            selectedKitItems = selectedProjectKitID.flatMap { try? store.fetchProjectKitItems(kitID: $0) } ?? []
        }
        stats = store.storageStats()
    }

    func scheduleSearch() {
        searchTask?.cancel()
        let tab = activeTab
        let query = searchText
        guard tab == .history || tab == .clipboard else { return }
        let store = self.store
        let kind = kindFilter
        searchTask = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(160)) } catch { return }
            switch tab {
            case .history:
                let matches = await Task.detached(priority: .userInitiated) {
                    (try? store.fetchAssets(search: query, kind: kind)) ?? []
                }.value
                guard !Task.isCancelled, let self, self.activeTab == tab else { return }
                self.assets = matches
            case .clipboard:
                let matches = await Task.detached(priority: .userInitiated) {
                    (try? store.fetchClipboardEntries(search: query)) ?? []
                }.value
                guard !Task.isCancelled, let self, self.activeTab == tab else { return }
                self.clipboardItems = matches
            case .projectKits, .stash, .evidence:
                break
            }
        }
    }

    // MARK: - Project Kit Actions

    func isProjectKitActive(_ id: UUID) -> Bool {
        preferences.activeProjectKitID == id
    }

    func selectProjectKit(_ id: UUID) {
        selectedProjectKitID = id
        selectedKitItems = (try? store.fetchProjectKitItems(kitID: id)) ?? []
    }

    func setActiveProjectKit(_ id: UUID?) {
        preferences.activeProjectKitID = id
        onActiveProjectKitChanged?(id)
        if let id, let kit = projectKits.first(where: { $0.id == id }) {
            selectedProjectKitID = id
            statusMessage = L10n.t("已开启「\(kit.name)」自动归集", "Auto-collecting into \"\(kit.name)\"")
        } else {
            statusMessage = L10n.t("已暂停项目物料自动归集", "Paused auto-collection")
        }
        reloadAll()
    }

    func createAndActivateProjectKit(name: String) {
        do {
            let kit = try store.createProjectKit(name: name)
            selectedProjectKitID = kit.id
            preferences.activeProjectKitID = kit.id
            onActiveProjectKitChanged?(kit.id)
            onProjectKitsMutated?()
            statusMessage = L10n.t("已创建并开启「\(kit.name)」自动归集", "Created & auto-collecting into \"\(kit.name)\"")
            reloadAll()
        } catch {
            statusMessage = error.localizedDescription
        }
    }

    func renameProjectKit(_ id: UUID, to newName: String) {
        do {
            try store.renameProjectKit(id: id, name: newName)
            onProjectKitsMutated?()
            statusMessage = L10n.t("已重命名项目物料集", "Renamed Project Kit")
            reloadAll()
        } catch {
            statusMessage = error.localizedDescription
        }
    }

    func updateProjectKitNaming(_ id: UUID, preset: ProjectKitNamingPreset, customTemplate: String) {
        do {
            try store.updateProjectKitNaming(id: id, preset: preset, customTemplate: customTemplate)
            onProjectKitsMutated?()
            reloadAll()
        } catch {
            statusMessage = error.localizedDescription
        }
    }

    func setProjectKitArchived(_ id: UUID, archived: Bool) {
        do {
            try store.setProjectKitArchived(id: id, archived: archived)
            if archived && preferences.activeProjectKitID == id {
                preferences.activeProjectKitID = nil
                onActiveProjectKitChanged?(nil)
            }
            onProjectKitsMutated?()
            statusMessage = archived ? L10n.t("已归档物料集", "Archived kit") : L10n.t("已恢复物料集", "Restored kit")
            reloadAll()
        } catch {
            statusMessage = error.localizedDescription
        }
    }

    func deleteProjectKit(_ id: UUID) {
        do {
            try store.deleteProjectKit(id: id)
            if preferences.activeProjectKitID == id {
                preferences.activeProjectKitID = nil
                onActiveProjectKitChanged?(nil)
            }
            if selectedProjectKitID == id {
                selectedProjectKitID = nil
            }
            onProjectKitsMutated?()
            statusMessage = L10n.t("已删除项目物料集", "Deleted Project Kit")
            reloadAll()
        } catch {
            statusMessage = error.localizedDescription
        }
    }

    func addHistoryAsset(_ asset: LibraryAsset, toKit kitID: UUID) {
        do {
            _ = try store.addAssetToProjectKit(kitID: kitID, assetID: asset.id)
            onProjectKitsMutated?()
            let kitName = projectKits.first(where: { $0.id == kitID })?.name ?? L10n.t("项目物料集", "Project Kit")
            statusMessage = L10n.t("已加入「\(kitName)」", "Added to \"\(kitName)\"")
            reloadAll()
        } catch {
            statusMessage = error.localizedDescription
        }
    }

    func updateProjectKitItem(_ itemID: UUID, kitID: UUID, label: String, note: String) {
        do {
            try store.updateProjectKitItem(id: itemID, label: label, note: note)
            selectedKitItems = (try? store.fetchProjectKitItems(kitID: kitID)) ?? []
            statusMessage = L10n.t("已更新素材备注", "Updated item notes")
        } catch {
            statusMessage = error.localizedDescription
        }
    }

    func moveProjectKitItem(in kitID: UUID, from sourceIndex: Int, to destIndex: Int) {
        guard sourceIndex != destIndex,
              sourceIndex >= 0, sourceIndex < selectedKitItems.count,
              destIndex >= 0, destIndex < selectedKitItems.count else { return }
        var list = selectedKitItems
        let moved = list.remove(at: sourceIndex)
        list.insert(moved, at: destIndex)
        do {
            try store.reorderProjectKitItems(kitID: kitID, orderedItemIDs: list.map(\.id))
            selectedKitItems = (try? store.fetchProjectKitItems(kitID: kitID)) ?? []
            statusMessage = L10n.t("已调整顺序并重新编号", "Reordered and renumbered")
        } catch {
            statusMessage = error.localizedDescription
        }
    }

    func moveProjectKitItem(in kitID: UUID, draggedID: UUID, targetID: UUID) {
        guard let from = selectedKitItems.firstIndex(where: { $0.id == draggedID }),
              let to = selectedKitItems.firstIndex(where: { $0.id == targetID }) else { return }
        moveProjectKitItem(in: kitID, from: from, to: to)
    }

    func archiveAssetAsEvidence(_ asset: LibraryAsset) {
        let url = store.assetURL(for: asset)
        let ext = url.pathExtension
        let cleanTitle = asset.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let displayName: String
        if cleanTitle.isEmpty {
            displayName = url.lastPathComponent
        } else if !ext.isEmpty && !cleanTitle.lowercased().hasSuffix(".\(ext.lowercased())") {
            displayName = "\(cleanTitle).\(ext)"
        } else {
            displayName = cleanTitle
        }
        // Historical library items cannot guarantee unedited origin; record honestly as importedFile.
        let input = EvidenceInput(url: url, displayName: displayName, source: .importedFile, sourceApp: asset.sourceApp)
        if evidence.archiveInputs([input]) {
            activeTab = .evidence
        } else {
            statusMessage = L10n.t("存证正在处理其他任务，请稍后再试。", "Evidence is busy with another task. Try again shortly.")
        }
    }

    func archiveProjectKitAsEvidence(_ kit: ProjectKit) {
        let items = selectedKitItems
        guard !items.isEmpty else { return }
        let fm = FileManager.default
        var inputs: [EvidenceInput] = []
        var noteLines: [String] = []
        for (index, item) in items.enumerated() {
            let url = store.assetURL(for: item.asset)
            guard fm.fileExists(atPath: url.path) else { continue }
            let position = index + 1
            let displayName = ProjectKitExporter.formatFilename(kit: kit, item: item, position: position)
            inputs.append(EvidenceInput(
                url: url,
                displayName: displayName,
                source: .importedFile,
                sourceApp: item.asset.sourceApp
            ))
            let label = item.label.trimmingCharacters(in: .whitespacesAndNewlines)
            let note = item.note.trimmingCharacters(in: .whitespacesAndNewlines)
            if !label.isEmpty || !note.isEmpty {
                let desc = [label.isEmpty ? nil : label, note.isEmpty ? nil : note].compactMap { $0 }.joined(separator: " — ")
                noteLines.append("\(String(format: "%02d", position)). \(desc)")
            }
        }
        guard !inputs.isEmpty else {
            statusMessage = L10n.t("当前物料集中没有可归档的文件。", "No files available to archive in this kit.")
            return
        }
        let annotations = EvidenceAnnotations(
            caseName: kit.name,
            category: L10n.t("项目物料集批量存证", "Project Kit Batch Archive"),
            notes: noteLines.joined(separator: "\n")
        )
        if evidence.archiveInputs(inputs, annotations: annotations) {
            activeTab = .evidence
        } else {
            statusMessage = L10n.t("存证正在处理其他任务，请稍后再试。", "Evidence is busy with another task. Try again shortly.")
        }
    }

    func removeProjectKitItem(_ itemID: UUID, from kitID: UUID) {
        do {
            try store.removeProjectKitItem(id: itemID)
            onProjectKitsMutated?()
            statusMessage = L10n.t("已从物料集移除", "Removed from kit")
            reloadAll()
        } catch {
            statusMessage = error.localizedDescription
        }
    }

    func importFilesIntoProjectKit(_ kitID: UUID) {
        let panel = NSOpenPanel()
        panel.title = L10n.t("导入本地素材到项目物料集", "Import Files into Project Kit")
        panel.allowsMultipleSelection = true
        AirTheme.presentDialog(panel) { [weak self] res in
            guard let self, res == .OK else { return }
            self.importExternalURLs(panel.urls, into: kitID)
        }
    }

    func importExternalURLs(_ urls: [URL], into kitID: UUID) {
        var added = 0
        for url in urls where url.isFileURL {
            if let asset = try? store.recordImportedFileAsset(sourceURL: url),
               (try? store.addAssetToProjectKit(kitID: kitID, assetID: asset.id, label: url.deletingPathExtension().lastPathComponent)) != nil {
                added += 1
            }
        }
        if added > 0 {
            onProjectKitsMutated?()
            statusMessage = L10n.t("已导入 \(added) 份素材到当前物料集", "Imported \(added) file(s) into kit")
            reloadAll()
        }
    }

    func exportProjectKitFolder(_ kit: ProjectKit, layout: ProjectKitExportLayout, includeMarkdown: Bool) {
        let items = selectedKitItems
        guard !items.isEmpty else { return }
        let panel = NSSavePanel()
        panel.title = L10n.t("导出项目物料文件夹", "Export Project Kit Folder")
        let safeName = ProjectKitExporter.sanitizeSegment(kit.name)
        panel.nameFieldStringValue = safeName.isEmpty ? L10n.t("项目物料包", "ProjectKit") : safeName
        panel.canCreateDirectories = true
        AirTheme.presentDialog(panel) { [weak self] res in
            guard let self, res == .OK, let dest = panel.url else { return }
            do {
                let exported = try ProjectKitExporter.exportFolder(
                    kit: kit, items: items, store: self.store, to: dest,
                    layout: layout, includeMarkdownManifest: includeMarkdown
                )
                self.statusMessage = L10n.t("已导出 \(exported.count) 份物料至「\(dest.lastPathComponent)」", "Exported \(exported.count) item(s) to \"\(dest.lastPathComponent)\"")
                NSWorkspace.shared.activateFileViewerSelecting([dest])
            } catch {
                self.statusMessage = L10n.t("导出失败：\(error.localizedDescription)", "Export failed: \(error.localizedDescription)")
            }
        }
    }

    func exportProjectKitZip(_ kit: ProjectKit, layout: ProjectKitExportLayout, includeMarkdown: Bool) {
        let items = selectedKitItems
        guard !items.isEmpty else { return }
        let panel = NSSavePanel()
        panel.title = L10n.t("打包导出项目物料 ZIP", "Export Project Kit as ZIP")
        panel.allowedContentTypes = [.zip]
        let safeName = ProjectKitExporter.sanitizeSegment(kit.name)
        panel.nameFieldStringValue = (safeName.isEmpty ? L10n.t("项目物料包", "ProjectKit") : safeName) + ".zip"
        panel.canCreateDirectories = true
        AirTheme.presentDialog(panel) { [weak self] res in
            guard let self, res == .OK, let dest = panel.url else { return }
            do {
                let exported = try ProjectKitExporter.exportZip(
                    kit: kit, items: items, store: self.store, to: dest,
                    layout: layout, includeMarkdownManifest: includeMarkdown
                )
                self.statusMessage = L10n.t("已打包 \(exported.count) 份物料为 \(dest.lastPathComponent)", "Zipped \(exported.count) item(s) into \(dest.lastPathComponent)")
                NSWorkspace.shared.activateFileViewerSelecting([dest])
            } catch {
                self.statusMessage = L10n.t("打包失败：\(error.localizedDescription)", "ZIP export failed: \(error.localizedDescription)")
            }
        }
    }

    func loadImage(for asset: LibraryAsset) -> CGImage? {
        try? ImageDocument.loadNormalizedImage(from: store.assetURL(for: asset))
    }

    func openAssetInEditor(_ asset: LibraryAsset) {
        if let doc = store.loadEditableDocument(forAssetID: asset.id) {
            onOpenEditableDocument?(doc, asset.id)
            statusMessage = L10n.t("已恢复原始底图与可编辑标注图层", "Restored original canvas and editable layers")
            return
        }
        if let img = loadImage(for: asset) {
            onOpenEditor?(img, 2.0, asset.sourceApp)
        }
    }

    func loadThumbnail(for asset: LibraryAsset) async -> NSImage? {
        let key = asset.id as NSUUID
        if let cached = assetThumbnailCache.object(forKey: key) {
            return cached
        }
        let image = await loadThumbnail(from: [store.thumbnailURL(for: asset.id), store.assetURL(for: asset)], maxPixelSize: 360)
        if let image {
            let cost = max(1, Int(image.size.width * image.size.height) * 4)
            assetThumbnailCache.setObject(image, forKey: key, cost: cost)
        }
        return image
    }

    func loadClipboardThumbnail(for entry: ClipboardEntry) async -> NSImage? {
        guard entry.kind == .image else { return nil }
        let key = entry.id as NSUUID
        if let cached = clipboardThumbnailCache.object(forKey: key) {
            return cached
        }
        guard let url = store.clipboardFileURL(for: entry),
              let image = await loadThumbnail(from: [url], maxPixelSize: 160) else { return nil }
        let cost = max(1, Int(image.size.width * image.size.height) * 4)
        clipboardThumbnailCache.setObject(image, forKey: key, cost: cost)
        return image
    }

    private func loadThumbnail(from urls: [URL], maxPixelSize: Int) async -> NSImage? {
        guard !Task.isCancelled else { return nil }
        let cg: CGImage? = await withCheckedContinuation { continuation in
            thumbnailQueue.async {
                let image = urls.lazy.compactMap { Self.downsampledThumbnail(from: $0, maxPixelSize: maxPixelSize) }.first
                continuation.resume(returning: image)
            }
        }
        guard !Task.isCancelled, let cg else { return nil }
        return NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
    }

    nonisolated private static func downsampledThumbnail(from url: URL, maxPixelSize: Int) -> CGImage? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary) else {
            return nil
        }
        let opts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize
        ]
        return CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary)
    }

    func loadClipboardImage(for entry: ClipboardEntry) -> CGImage? {
        guard let url = store.clipboardFileURL(for: entry) else { return nil }
        return try? ImageDocument.loadNormalizedImage(from: url)
    }

    func stash(asset: LibraryAsset) {
        do {
            _ = try store.stashAsset(asset)
            statusMessage = L10n.t("已收纳到晾衣架（历史过期时仍保留）", "Saved to Stash (kept even after history expires)")
            reloadAll()
        } catch {
            statusMessage = error.localizedDescription
        }
    }

    func stash(assets: [LibraryAsset]) {
        let saved = assets.reduce(0) { count, asset in
            count + ((try? store.stashAsset(asset)) == nil ? 0 : 1)
        }
        statusMessage = L10n.t("已收纳 \(saved)/\(assets.count) 项", "Saved \(saved)/\(assets.count) to Stash")
        if saved > 0 { reloadAll() }
    }

    func addNote(title: String, text: String) {
        do {
            _ = try store.stashNote(title: title, text: text)
            statusMessage = L10n.t("已新建便签", "Note created")
            reloadAll()
        } catch {
            statusMessage = error.localizedDescription
        }
    }

    func addFileBookmarks(_ urls: [URL]) {
        var added = 0
        for url in urls where url.isFileURL {
            if (try? store.stashFileBookmark(url: url)) != nil {
                added += 1
            }
        }
        if added > 0 {
            statusMessage = L10n.t("已收纳 \(added) 个文件引用", "Stashed \(added) file bookmark(s)")
            reloadAll()
        }
    }

    func relocateFile(_ entry: StashEntry) {
        let panel = NSOpenPanel()
        panel.title = L10n.t("重新定位「\(entry.title)」", "Relocate \"\(entry.title)\"")
        panel.allowsMultipleSelection = false
        AirTheme.presentDialog(panel) { [weak self] res in
            guard let self, res == .OK, let url = panel.url else { return }
            do {
                try self.store.relocateStashFile(id: entry.id, newURL: url)
                self.statusMessage = L10n.t("已重新关联到 \(url.lastPathComponent)", "Relocated to \(url.lastPathComponent)")
                self.reloadAll()
            } catch {
                self.statusMessage = L10n.t("重新定位失败：\(error.localizedDescription)", "Relocate failed: \(error.localizedDescription)")
            }
        }
    }

    func selectedAssetsForCollage() -> [LibraryAsset] {
        Array(assets.lazy.filter { self.selectedAssetIDs.contains($0.id) && $0.kind != .recording }.prefix(4))
    }

    func deleteAsset(_ asset: LibraryAsset) {
        let id = asset.id
        let expires = Date.now.addingTimeInterval(10)
        do {
            guard try store.scheduleHistoryDeletion(id: id, expires: expires) else {
                statusMessage = L10n.t("这项素材已被物料集或晾衣架保留。", "This item is kept by a project kit or the stash.")
                return
            }
            selectedAssetIDs.remove(id)
            trackHistoryDeletion(id: id, expires: expires)
            reloadAll()
        } catch {
            statusMessage = error.localizedDescription
        }
    }

    private func trackHistoryDeletion(id: UUID, expires: Date) {
        pendingHistoryDeletions.append(id)
        Task { [weak self, store] in
            try? await Task.sleep(for: .seconds(max(0, expires.timeIntervalSinceNow)))
            do { try store.purgeExpiredHistoryDeletions() }
            catch { self?.statusMessage = error.localizedDescription }
            self?.pendingHistoryDeletions.removeAll { $0 == id }
            self?.reloadAll()
        }
    }

    func undoHistoryDeletion() {
        guard let id = pendingHistoryDeletions.last else { return }
        do {
            let restored = try store.undoHistoryDeletion(id: id)
            pendingHistoryDeletions.removeLast()
            statusMessage = restored ? L10n.t("已恢复历史条目", "History item restored")
                : L10n.t("撤销时间已过", "Undo period expired")
            reloadAll()
        } catch {
            statusMessage = error.localizedDescription
        }
    }

    func prepareHistoryCleanup() -> HistoryCleanupPlan? {
        do {
            let plan = try store.historyCleanupPlan()
            guard plan.count > 0 else {
                statusMessage = L10n.t("没有可清理的历史条目。", "There are no history items to clear.")
                return nil
            }
            return plan
        } catch {
            statusMessage = error.localizedDescription
            return nil
        }
    }

    func clearHistory(confirming plan: HistoryCleanupPlan) {
        do {
            guard try store.clearUnreferencedHistory(confirming: plan) else {
                statusMessage = L10n.t("历史记录已变化，请重新查看清理范围。", "History changed. Review the cleanup again.")
                reloadAll()
                return
            }
            pendingHistoryDeletions.removeAll()
            selectedAssetIDs.removeAll()
            assetThumbnailCache.removeAllObjects()
            statusMessage = L10n.t("已清理 \(plan.count) 项历史", "Cleared \(plan.count) history items")
            reloadAll()
        } catch {
            statusMessage = error.localizedDescription
        }
    }

    func clearClipboard() {
        try? store.clearClipboard()
        clipboardThumbnailCache.removeAllObjects()
        statusMessage = L10n.t("已清空剪贴板历史", "Cleared clipboard history")
        reloadAll()
    }

    func formatBytes(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}
