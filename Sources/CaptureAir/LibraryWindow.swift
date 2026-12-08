import AppKit
import CaptureAirCore
import SwiftUI
import UniformTypeIdentifiers

enum LibraryTab: String, CaseIterable, Identifiable {
    case projectKits, history, clipboard, stash

    var id: String { rawValue }

    var title: String {
        switch self {
        case .projectKits: L10n.t("项目物料集", "Project Kits")
        case .history: L10n.t("截图历史", "History")
        case .clipboard: L10n.t("剪贴板", "Clipboard")
        case .stash: L10n.t("晾衣架", "Stash")
        }
    }

    var icon: String {
        switch self {
        case .projectKits: "shippingbox.fill"
        case .history: "photo.on.rectangle.angled"
        case .clipboard: "doc.on.clipboard"
        case .stash: "tray.full"
        }
    }
}

@MainActor
@Observable
final class LibraryViewModel {
    let store: LibraryStore
    let preferences: AppPreferences
    let clipboardMonitor: ClipboardMonitor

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
        case .projectKits:
            break
        }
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
            case .projectKits, .stash:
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
        assets.filter { selectedAssetIDs.contains($0.id) }.prefix(4).map { $0 }
    }

    func deleteAsset(_ asset: LibraryAsset) {
        try? store.deleteAsset(id: asset.id, forceRemoveFromStash: false)
        selectedAssetIDs.remove(asset.id)
        reloadAll()
    }

    func clearHistory() {
        try? store.clearUnreferencedHistory()
        selectedAssetIDs.removeAll()
        assetThumbnailCache.removeAllObjects()
        statusMessage = L10n.t("已清理未收纳的历史条目（晾衣架素材已保留）", "Cleared unreferenced history (Stashed items kept)")
        reloadAll()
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

@MainActor
final class LibraryWindowController {
    private var window: NSWindow?
    let viewModel: LibraryViewModel

    var isVisible: Bool { window?.isVisible == true }

    init(viewModel: LibraryViewModel) {
        self.viewModel = viewModel
    }

    /// Refreshes the Library UI only when its window is actually on screen; otherwise defers until `present`.
    func reloadIfVisible() {
        guard isVisible else { return }
        viewModel.reloadAll()
    }

    func present(tab: LibraryTab? = nil) {
        if let tab { viewModel.activeTab = tab }
        viewModel.reloadAll()
        if window == nil {
            let win = NSWindow(contentViewController: NSHostingController(rootView: LibraryRootView(vm: viewModel)))
            win.title = "\(L10n.appName) · \(L10n.t("资料库", "Library"))"
            win.styleMask = [.titled, .closable, .resizable, .miniaturizable]
            win.isReleasedWhenClosed = false
            win.setContentSize(NSSize(width: 1040, height: 680))
            AirTheme.styleWindow(win, unifiedToolbar: true, level: AirTheme.WindowPriority.workspace)
            win.center()
            window = win
        }
        if let window {
            AirTheme.presentWindow(window, level: AirTheme.WindowPriority.workspace)
        }
    }
}

private struct LibraryRootView: View {
    @Bindable var vm: LibraryViewModel
    @State private var isDropTargeted = false

    var body: some View {
        HSplitView {
            sidebar
                .frame(minWidth: 204, idealWidth: 218, maxWidth: 250)
                .background(.regularMaterial)

            VStack(spacing: 0) {
                topBar
                Divider()
                switch vm.activeTab {
                case .projectKits: ProjectKitWorkbenchView(vm: vm)
                case .history: historyView
                case .clipboard: clipboardView
                case .stash: stashView
                }
            }
            .frame(minWidth: 640)
            .background(Color(nsColor: .windowBackgroundColor))
        }
        .frame(minWidth: 860, minHeight: 560)
        .sheet(isPresented: $vm.showCollageSheet) {
            ImageCollageSheet(vm: vm)
        }
        .sheet(isPresented: $vm.showNewNoteSheet) {
            NewNoteSheet { title, body in
                vm.addNote(title: title, text: body)
                vm.showNewNoteSheet = false
            } onCancel: {
                vm.showNewNoteSheet = false
            }
        }
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(L10n.t("本地资料库", "Local Library"))
                .font(AirType.captionMedium)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 12)
                .padding(.top, 14)
                .padding(.bottom, 2)

            ForEach(LibraryTab.allCases) { tab in
                sidebarRow(tab)
            }

            Spacer()

            VStack(alignment: .leading, spacing: 6) {
                Divider()
                HStack {
                    Image(systemName: "internaldrive")
                        .font(.caption)
                        .foregroundStyle(AirTheme.glacialBlue)
                    Text(L10n.t("本地占用", "Storage"))
                        .font(.caption.weight(.semibold))
                    Spacer()
                    Text(vm.formatBytes(vm.stats.historyBytes + vm.stats.clipboardBytes))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                Text(L10n.t("历史 \(vm.stats.historyCount) · 剪贴板 \(vm.stats.clipboardCount) · 晾衣架 \(vm.stats.stashCount)", "History \(vm.stats.historyCount) · Clip \(vm.stats.clipboardCount) · Stash \(vm.stats.stashCount)"))
                    .font(AirType.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                if let msg = vm.statusMessage {
                    Text(msg)
                        .font(AirType.caption)
                        .foregroundStyle(AirTheme.glacialBlue)
                        .lineLimit(2)
                        .padding(.top, 2)
                }
            }
            .padding(12)
        }
    }

    private func sidebarRow(_ tab: LibraryTab) -> some View {
        let active = vm.activeTab == tab
        let count: Int = switch tab {
        case .projectKits: vm.projectKits.filter { !$0.isArchived }.count
        case .history: vm.stats.historyCount
        case .clipboard: vm.stats.clipboardCount
        case .stash: vm.stats.stashCount
        }
        return Button {
            withAnimation(AirTheme.quickSpring) {
                vm.activeTab = tab
                vm.reloadAll()
            }
        } label: {
            HStack(spacing: 9) {
                Image(systemName: tab.icon)
                    .font(.system(size: 13.5, weight: active ? .semibold : .regular))
                    .foregroundStyle(active ? AirTheme.glacialBlue : .secondary)
                    .frame(width: 20)
                Text(tab.title)
                    .font(.system(size: 13.5, weight: active ? .semibold : .medium))
                    .foregroundStyle(active ? Color.primary : Color.primary.opacity(0.84))
                Spacer()
                if tab == .clipboard && vm.clipboardMonitor.isRunning {
                    AirLiveDot(color: .green, pulsing: false)
                }
                if tab == .projectKits && vm.preferences.activeProjectKitID != nil {
                    AirLiveDot(color: .green, pulsing: true)
                }
                if count > 0 {
                    Text("\(count)")
                        .font(AirType.badge.monospacedDigit())
                        .foregroundStyle(active ? AirTheme.glacialBlue : .secondary)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(
                            (active ? AirTheme.glacialBlue.opacity(0.16) : Color.primary.opacity(0.06)),
                            in: Capsule()
                        )
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(
                active ? AirTheme.glacialBlue.opacity(0.14) : Color.clear,
                in: RoundedRectangle(cornerRadius: 8, style: .continuous)
            )
            .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 8)
    }

    private var topBar: some View {
        HStack(spacing: 10) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                TextField(L10n.t("搜索标题、应用名或 OCR 文字…", "Search title, app, or OCR text…"), text: $vm.searchText)
                    .textFieldStyle(.plain)
                    .font(.callout)
                    .onChange(of: vm.searchText) { _, _ in vm.scheduleSearch() }
                if !vm.searchText.isEmpty {
                    Button {
                        vm.searchText = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 9)
            .frame(height: 28)
            .frame(maxWidth: 280)
            .background(Color.primary.opacity(0.055), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Color.primary.opacity(0.08), lineWidth: 1))

            Spacer()

            if vm.activeTab == .history {
                AirPrimaryCTA(
                    title: L10n.t("多图拼图 (\(vm.selectedAssetIDs.count))", "Collage (\(vm.selectedAssetIDs.count))"),
                    icon: "rectangle.split.2x2",
                    height: 28,
                    compact: true
                ) {
                    vm.showCollageSheet = true
                }
                .disabled(vm.selectedAssetIDs.count < 2 || vm.selectedAssetIDs.count > 4)
                .opacity((vm.selectedAssetIDs.count < 2 || vm.selectedAssetIDs.count > 4) ? 0.42 : 1)
                .help(L10n.t("勾选 2–4 张图片生成横向、纵向或 2×2 对比拼图", "Select 2–4 images to create a horizontal, vertical, or 2×2 collage"))

                Button(L10n.t("清空历史", "Clear History")) { vm.clearHistory() }
                    .disabled(vm.assets.isEmpty)
            } else if vm.activeTab == .clipboard {
                AirPrimaryCTA(title: L10n.t("悬浮窗模式", "Floating Panel"), icon: "macwindow.on.rectangle", height: 28, compact: true) {
                    vm.onOpenFloatingClipboard?()
                }
                .help(L10n.t("呼出可 Pin 置顶的剪贴板悬浮窗 (⌥⇧V)", "Open pinnable floating Clipboard panel (⌥⇧V)"))

                Button {
                    if vm.clipboardMonitor.manualImportCurrentClipboard() {
                        vm.statusMessage = L10n.t("已导入当前剪贴板内容", "Imported current clipboard")
                        vm.reloadAll()
                    } else {
                        vm.statusMessage = L10n.t("剪贴板中暂无可导入的文本或图片", "No text or image available in clipboard")
                    }
                } label: {
                    Label(L10n.t("导入当前剪贴板", "Import Clipboard"), systemImage: "square.and.arrow.down")
                }
                Button(L10n.t("清空未置顶", "Clear Unpinned")) { vm.clearClipboard() }
                    .disabled(vm.clipboardItems.isEmpty)
            } else if vm.activeTab == .stash {
                Button {
                    vm.showNewNoteSheet = true
                } label: {
                    Label(L10n.t("新建便签", "New Note"), systemImage: "square.and.pencil")
                }
                AirPrimaryCTA(title: L10n.t("添加文件", "Add Files"), icon: "folder.badge.plus", height: 28, compact: true) {
                    chooseFilesToStash()
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(.bar)
    }

    // MARK: - History Tab

    private var historyView: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                filterPill(L10n.t("全部", "All"), active: vm.kindFilter == nil) { vm.kindFilter = nil; vm.reloadAll() }
                ForEach(AssetKind.allCases) { k in
                    filterPill(k.title, active: vm.kindFilter == k) { vm.kindFilter = k; vm.reloadAll() }
                }
                Spacer()
                Toggle(L10n.t("自动记录历史", "Auto-Save History"), isOn: Binding(
                    get: { vm.preferences.historyEnabled },
                    set: { vm.preferences.historyEnabled = $0 }
                ))
                .toggleStyle(.switch)
                .controlSize(.small)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 9)

            Divider()

            if vm.assets.isEmpty {
                ContentUnavailableView(
                    L10n.t("暂无历史记录", "No History Yet"),
                    systemImage: "photo.on.rectangle.angled",
                    description: Text(vm.preferences.historyEnabled
                        ? L10n.t("完成复制、保存或置顶截图后将自动出现在这里。", "Screenshots appear here automatically after copying, saving, or pinning.")
                        : L10n.t("启用上方开关后，截图成品将按 30 天 / 1 GB 上限本地留存。", "Turn on Auto-Save above to keep captures locally (up to 30 days / 1 GB)."))
                )
            } else {
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 224, maximum: 280), spacing: 16)], spacing: 16) {
                        ForEach(vm.assets) { asset in
                            HistoryAssetCard(vm: vm, asset: asset)
                        }
                    }
                    .padding(16)
                }
            }
        }
    }

    private func filterPill(_ title: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 12.5, weight: active ? .semibold : .medium))
                .foregroundStyle(active ? AirTheme.glacialBlue : .secondary)
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
                .background(
                    active ? AirTheme.glacialBlue.opacity(0.16) : Color.primary.opacity(0.045),
                    in: Capsule()
                )
                .overlay(
                    Capsule().strokeBorder(active ? AirTheme.glacialBlue.opacity(0.38) : .clear, lineWidth: 1)
                )
        }
        .buttonStyle(AirPressButtonStyle())
    }

    // MARK: - Clipboard Tab

    private var clipboardView: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Toggle(L10n.t("启用剪贴板历史", "Enable Clipboard History"), isOn: Binding(
                    get: { vm.preferences.clipboardHistoryEnabled },
                    set: { enabled in
                        vm.preferences.clipboardHistoryEnabled = enabled
                        vm.clipboardMonitor.setEnabled(enabled)
                    }
                ))
                Toggle(L10n.t("跳过密码管理器敏感标记", "Skip Password Manager Items"), isOn: Binding(
                    get: { vm.preferences.skipSensitiveClipboard },
                    set: { enabled in
                        vm.preferences.skipSensitiveClipboard = enabled
                        vm.clipboardMonitor.skipSensitiveTypes = enabled
                    }
                ))
                Spacer()
                if vm.clipboardMonitor.pausedBySystemPolicy {
                    Label(L10n.t("系统已拒绝自动读取，可改用手动导入", "Auto-read blocked by system; use Import Clipboard"), systemImage: "hand.raised.fill")
                        .font(.caption)
                        .foregroundStyle(AirTheme.adaptiveAmber)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(.quaternary.opacity(0.25))

            if vm.clipboardItems.isEmpty {
                ContentUnavailableView(
                    L10n.t("暂无剪贴板条目", "No Clipboard Items"),
                    systemImage: "doc.on.clipboard",
                    description: Text(L10n.t("开启后仅本地保存纯文本与图片，默认保留 7 天 / 200 条 / 128 MB。", "Stores plain text and images locally only (default: 7 days / 200 items / 128 MB)."))
                )
            } else {
                List(vm.clipboardItems) { entry in
                    HStack(spacing: 12) {
                        if entry.kind == .image {
                            LibraryThumbnail(id: entry.id, contentMode: .fit, placeholder: "photo") {
                                await vm.loadClipboardThumbnail(for: entry)
                            }
                                .frame(width: 64, height: 48)
                                .clipShape(RoundedRectangle(cornerRadius: 5))
                        } else {
                            Image(systemName: "text.alignleft")
                                .frame(width: 40, height: 40)
                                .background(.quaternary, in: RoundedRectangle(cornerRadius: 6))
                        }

                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 5) {
                                if entry.isPinned {
                                    Image(systemName: "pin.fill")
                                        .font(.caption2)
                                        .foregroundStyle(AirTheme.glacialBlue)
                                }
                                if entry.kind == .text {
                                    Text(entry.textContent ?? "")
                                        .lineLimit(2)
                                        .font(.callout)
                                } else {
                                    Text(L10n.t("剪贴板图片（\(vm.formatBytes(entry.byteSize))）", "Clipboard Image (\(vm.formatBytes(entry.byteSize)))"))
                                        .font(.callout.weight(.medium))
                                }
                            }
                            Text(AirTheme.compactTimestamp(entry.createdAt))
                                .font(AirType.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }

                        Spacer()

                        Button {
                            try? vm.store.setClipboardPinned(id: entry.id, pinned: !entry.isPinned)
                            vm.reloadAll()
                        } label: {
                            Image(systemName: entry.isPinned ? "pin.fill" : "pin")
                        }
                        .controlSize(.small)
                        .help(entry.isPinned ? L10n.t("取消置顶", "Unpin") : L10n.t("置顶常用条目", "Pin Item"))

                        Button(L10n.t("复制回剪贴板", "Copy")) {
                            if entry.kind == .text, let txt = entry.textContent {
                                vm.onCopyText?(txt)
                                vm.statusMessage = L10n.t("已复制文本回剪贴板", "Copied text to clipboard")
                            } else if let img = vm.loadClipboardImage(for: entry) {
                                vm.onCopyImage?(img)
                                vm.statusMessage = L10n.t("已复制图片回剪贴板", "Copied image to clipboard")
                            }
                        }
                        .controlSize(.small)

                        if entry.kind == .image {
                            Button(L10n.t("编辑", "Edit")) {
                                if let img = vm.loadClipboardImage(for: entry) {
                                    vm.onOpenEditor?(img, 2.0, L10n.t("剪贴板", "Clipboard"))
                                }
                            }
                            .controlSize(.small)
                        }

                        Button(role: .destructive) {
                            try? vm.store.deleteClipboardEntry(id: entry.id)
                            vm.reloadAll()
                        } label: { Image(systemName: "trash") }
                        .controlSize(.small)
                    }
                    .padding(.vertical, 4)
                }
            }
        }
    }

    // MARK: - Stash Tab (晾衣架)

    private var stashView: some View {
        Group {
            if vm.stashItems.isEmpty {
                ContentUnavailableView(
                    L10n.t("晾衣架还是空的", "Stash is Empty"),
                    systemImage: "tray.full",
                    description: Text(L10n.t("可将 Finder 文件直接拖入此处，或从截图历史/角落浮窗一键收纳素材与便签。", "Drop Finder files here, or stash captures and notes from History or the Quick Overlay."))
                )
            } else {
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 230, maximum: 300), spacing: 14)], spacing: 14) {
                        ForEach(vm.stashItems) { item in
                            stashCard(item)
                        }
                    }
                    .padding(14)
                }
            }
        }
        .onDrop(of: [.fileURL], isTargeted: nil) { providers in
            for provider in providers {
                _ = provider.loadObject(ofClass: URL.self) { url, _ in
                    guard let url else { return }
                    Task { @MainActor in vm.addFileBookmarks([url]) }
                }
            }
            return true
        }
    }

    private func stashCard(_ item: StashEntry) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Image(systemName: item.kind == .note ? "note.text" : item.kind == .fileBookmark ? "doc.fill" : "photo")
                    .foregroundStyle(.secondary)
                Text(item.title)
                    .font(.callout.weight(.semibold))
                    .lineLimit(1)
                Spacer()
                Button(role: .destructive) {
                    try? vm.store.removeStashEntry(id: item.id)
                    vm.reloadAll()
                } label: { Image(systemName: "xmark") }
                .buttonStyle(.plain)
                .help(L10n.t("从晾衣架移除", "Remove from Stash"))
            }

            switch item.kind {
            case .assetRef:
                if let assetID = item.assetID,
                   let asset = try? vm.store.fetchAsset(id: assetID) {
                    LibraryThumbnail(id: asset.id) {
                        await vm.loadThumbnail(for: asset)
                    }
                        .frame(height: 118)
                        .clipped()
                        .clipShape(RoundedRectangle(cornerRadius: 6))
                    HStack {
                        if asset.kind == .recording {
                            Button(L10n.t("播放", "Play")) {
                                NSWorkspace.shared.open(vm.store.assetURL(for: asset))
                            }
                            .controlSize(.small)
                            Button(L10n.t("复制视频", "Copy Video")) {
                                let url = vm.store.assetURL(for: asset)
                                let pb = NSPasteboard.general
                                pb.clearContents()
                                pb.writeObjects([url as NSURL])
                                pb.setData(Data([1]), forType: ClipboardMonitor.internalMarkerType)
                                vm.statusMessage = L10n.t("已复制视频文件，可直接 ⌘V 发送", "Video copied — press ⌘V to paste")
                            }
                            .controlSize(.small)
                            Button("Finder") {
                                NSWorkspace.shared.activateFileViewerSelecting([vm.store.assetURL(for: asset)])
                            }
                            .controlSize(.small)
                        } else {
                            Button(L10n.t("编辑", "Edit")) {
                                vm.openAssetInEditor(asset)
                            }
                            .controlSize(.small)
                            Button(L10n.t("复制", "Copy")) {
                                if let img = vm.loadImage(for: asset) {
                                    vm.onCopyImage?(img)
                                    vm.statusMessage = L10n.t("已复制收纳图片", "Copied stashed image")
                                }
                            }
                            .controlSize(.small)
                            Button(L10n.t("置顶", "Pin")) {
                                if let img = vm.loadImage(for: asset) {
                                    vm.onPinImage?(img, 2.0)
                                }
                            }
                            .controlSize(.small)
                        }
                    }
                } else {
                    Text(L10n.t("关联图片不可用", "Linked image unavailable")).font(.caption).foregroundStyle(.secondary)
                }

            case .note:
                Text(item.noteText ?? "")
                    .font(.callout)
                    .lineLimit(4)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Button(L10n.t("复制便签", "Copy Note")) {
                    vm.onCopyText?(item.noteText ?? "")
                    vm.statusMessage = L10n.t("已复制便签内容", "Copied note text")
                }
                .controlSize(.small)

            case .fileBookmark:
                if let resolved = vm.store.resolveStashFileURL(item) {
                    Text(resolved.path)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                    HStack {
                        Button(L10n.t("打开", "Open")) { NSWorkspace.shared.open(resolved) }
                            .controlSize(.small)
                        Button(L10n.t("在 Finder 显示", "Show in Finder")) {
                            NSWorkspace.shared.activateFileViewerSelecting([resolved])
                        }
                        .controlSize(.small)
                        Button(L10n.t("复制路径", "Copy Path")) {
                            vm.onCopyText?(resolved.path)
                            vm.statusMessage = L10n.t("已复制文件路径", "Copied file path")
                        }
                        .controlSize(.small)
                    }
                } else {
                    Label(L10n.t("原文件已移动或删除", "Original file moved or deleted"), systemImage: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(.orange)
                    Button(L10n.t("重新定位文件…", "Relocate File…")) {
                        vm.relocateFile(item)
                    }
                    .controlSize(.small)
                }
            }
        }
        .padding(10)
        .background(.background, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).strokeBorder(.primary.opacity(0.12)))
    }

    private func chooseFilesToStash() {
        let panel = NSOpenPanel()
        panel.title = L10n.t("收纳文件到晾衣架", "Add Files to Stash")
        panel.allowsMultipleSelection = true
        AirTheme.presentDialog(panel) { res in
            guard res == .OK else { return }
            vm.addFileBookmarks(panel.urls)
        }
    }
}

struct LibraryThumbnail: View {
    let id: UUID
    var contentMode: ContentMode = .fill
    var placeholder: String? = nil
    let load: @MainActor () async -> NSImage?
    @State private var image: NSImage?

    var body: some View {
        Group {
            if let image {
                Image(nsImage: image).resizable().aspectRatio(contentMode: contentMode)
            } else {
                Rectangle().fill(Color.primary.opacity(0.06))
                    .overlay {
                        if let placeholder {
                            Image(systemName: placeholder).font(.title3).foregroundStyle(.secondary)
                        }
                    }
            }
        }
        .task(id: id) {
            image = nil
            let thumbnail = await load()
            guard !Task.isCancelled else { return }
            image = thumbnail
        }
    }
}

private struct HistoryAssetCard: View {
    @Bindable var vm: LibraryViewModel
    let asset: LibraryAsset
    @State private var hovered = false

    var body: some View {
        let selected = vm.selectedAssetIDs.contains(asset.id)
        VStack(alignment: .leading, spacing: 8) {
            ZStack {
                LibraryThumbnail(id: asset.id) {
                    await vm.loadThumbnail(for: asset)
                }
                .frame(height: 142)
                .clipped()

                VStack {
                    HStack {
                        if asset.kind != .recording {
                            Button {
                                if selected {
                                    vm.selectedAssetIDs.remove(asset.id)
                                } else if vm.selectedAssetIDs.count < 4 {
                                    vm.selectedAssetIDs.insert(asset.id)
                                }
                            } label: {
                                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                                    .font(.system(size: 18))
                                    .symbolRenderingMode(.palette)
                                    .foregroundStyle(selected ? .white : .white.opacity(0.9), selected ? AirTheme.glacialBlue : .black.opacity(0.38))
                            }
                            .buttonStyle(.plain)
                            .opacity(selected || hovered ? 1 : 0.01)
                        }
                        Spacer()
                        if asset.kind != .recording && vm.store.hasEditableDocument(forAssetID: asset.id) {
                            HStack(spacing: 3) {
                                Image(systemName: "square.stack.3d.up.fill")
                                    .font(.system(size: 8.5, weight: .bold))
                                Text(L10n.t("可复改", "Editable"))
                                    .font(.system(size: 9.5, weight: .semibold))
                            }
                            .foregroundStyle(.white)
                            .padding(.horizontal, 6.5)
                            .padding(.vertical, 2.5)
                            .background(AirTheme.glacialBlue.opacity(0.88), in: Capsule())
                            .help(L10n.t("保留原始底图与矢量标注，可重新打开修改或删除标注", "Preserves original image & vector annotations for non-destructive re-editing"))
                        }
                        Text(asset.kind.title)
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2.5)
                            .background(Color.black.opacity(0.55), in: Capsule())
                    }
                    Spacer()

                    if hovered {
                        HStack(spacing: 4) {
                            if asset.kind == .recording {
                                overlayIcon("play.fill", help: L10n.t("播放录屏", "Play Recording")) {
                                    NSWorkspace.shared.open(vm.store.assetURL(for: asset))
                                }
                                overlayIcon("doc.on.doc", help: L10n.t("复制视频文件", "Copy Video File")) {
                                    let url = vm.store.assetURL(for: asset)
                                    let pb = NSPasteboard.general
                                    pb.clearContents()
                                    pb.writeObjects([url as NSURL])
                                    pb.setData(Data([1]), forType: ClipboardMonitor.internalMarkerType)
                                    vm.statusMessage = L10n.t("已复制视频文件，可直接 ⌘V 发送", "Video copied — press ⌘V to paste")
                                }
                                overlayIcon("folder", help: L10n.t("在 Finder 显示", "Show in Finder")) {
                                    NSWorkspace.shared.activateFileViewerSelecting([vm.store.assetURL(for: asset)])
                                }
                            } else {
                                let hasEditable = vm.store.hasEditableDocument(forAssetID: asset.id)
                                overlayIcon(hasEditable ? "square.stack.3d.up" : "slider.horizontal.3",
                                            help: hasEditable ? L10n.t("继续编辑标注（非破坏性）", "Re-edit Annotations (Non-Destructive)") : L10n.t("编辑", "Edit")) {
                                    vm.openAssetInEditor(asset)
                                }
                                overlayIcon("doc.on.doc", help: L10n.t("复制", "Copy")) {
                                    if let img = vm.loadImage(for: asset) {
                                        vm.onCopyImage?(img)
                                        vm.statusMessage = L10n.t("已复制图片", "Image copied")
                                    }
                                }
                                overlayIcon("pin", help: L10n.t("置顶贴图", "Pin to Screen")) {
                                    if let img = vm.loadImage(for: asset) { vm.onPinImage?(img, 2.0) }
                                }
                                overlayIcon("tray.and.arrow.down", help: L10n.t("收纳到晾衣架", "Save to Stash")) {
                                    vm.stash(asset: asset)
                                }
                                overlayIcon("text.viewfinder", help: L10n.t("识别文字并建索引", "OCR & Index Text")) {
                                    if let img = vm.loadImage(for: asset) { vm.onRecognizeImage?(img, asset.id) }
                                }
                            }
                            Spacer()
                            overlayIcon("trash", help: L10n.t("删除", "Delete")) { vm.deleteAsset(asset) }
                        }
                        .padding(6)
                        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                        .transition(.opacity.combined(with: .move(edge: .bottom)))
                    }
                }
                .padding(7)
            }
            .frame(height: 142)
            .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))

            VStack(alignment: .leading, spacing: 4) {
                Text(asset.title)
                    .font(AirType.sectionTitle)
                    .lineLimit(1)
                HStack(spacing: 5) {
                    Text("\(asset.width)×\(asset.height)")
                    if let app = asset.sourceApp, !app.isEmpty {
                        Text("· \(app)")
                    }
                    Spacer()
                    Text(AirTheme.compactTimestamp(asset.createdAt))
                }
                .font(AirType.caption.monospacedDigit())
                .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 2)
        }
        .padding(10)
        .background(Color.primary.opacity(hovered ? 0.06 : 0.032), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(
                    selected ? AirTheme.glacialBlue : (hovered ? Color.primary.opacity(0.20) : Color.primary.opacity(0.08)),
                    lineWidth: selected ? 2 : 1
                )
        )
        .shadow(color: Color.black.opacity(hovered ? 0.14 : 0.04), radius: hovered ? 12 : 3, y: hovered ? 4 : 1)
        .scaleEffect(hovered ? 1.008 : 1.0)
        .onHover { flag in
            withAnimation(AirTheme.quickSpring) { hovered = flag }
        }
        .contextMenu {
            if let activeID = vm.preferences.activeProjectKitID,
               let activeKit = vm.projectKits.first(where: { $0.id == activeID }) {
                Button(L10n.t("加入当前物料集「\(activeKit.name)」", "Add to Active Kit \"\(activeKit.name)\"")) {
                    vm.addHistoryAsset(asset, toKit: activeID)
                }
                Divider()
            }
            let openKits = vm.projectKits.filter { !$0.isArchived }
            if !openKits.isEmpty {
                Menu(L10n.t("加入项目物料集", "Add to Project Kit")) {
                    ForEach(openKits) { kit in
                        Button(kit.name) { vm.addHistoryAsset(asset, toKit: kit.id) }
                    }
                }
                Divider()
            }
            if asset.kind != .recording {
                Button(vm.store.hasEditableDocument(forAssetID: asset.id) ? L10n.t("继续编辑标注（非破坏性）", "Re-edit Annotations (Non-Destructive)") : L10n.t("在编辑器中打开", "Open in Editor")) {
                    vm.openAssetInEditor(asset)
                }
                Divider()
            }
            Button(L10n.t("收纳到晾衣架", "Save to Stash")) { vm.stash(asset: asset) }
            Button(L10n.t("删除", "Delete"), role: .destructive) { vm.deleteAsset(asset) }
        }
    }

    private func overlayIcon(_ symbol: String, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(.primary)
                .frame(width: 24, height: 24)
                .background(Color.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
        }
        .buttonStyle(AirPressButtonStyle())
        .help(help)
    }
}

private struct NewNoteSheet: View {
    @State private var title = ""
    @State private var text = ""
    let onSave: (String, String) -> Void
    let onCancel: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(L10n.t("新建晾衣架便签", "New Stash Note")).font(.headline)
            TextField(L10n.t("标题", "Title"), text: $title)
            TextEditor(text: $text)
                .frame(height: 120)
                .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(.primary.opacity(0.15)))
            HStack {
                Spacer()
                Button(L10n.t("取消", "Cancel"), action: onCancel)
                Button(L10n.t("保存", "Save")) { onSave(title, text) }
                    .buttonStyle(.borderedProminent)
                    .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(16)
        .frame(width: 400)
    }
}

private struct ImageCollageSheet: View {
    @Bindable var vm: LibraryViewModel
    @State private var options = CollageOptions()
    @State private var labels: [String] = [
        L10n.t("图 1", "Image 1"),
        L10n.t("图 2", "Image 2"),
        L10n.t("图 3", "Image 3"),
        L10n.t("图 4", "Image 4")
    ]
    @State private var previewImage: CGImage?

    var body: some View {
        VStack(spacing: 12) {
            HStack {
                Text(L10n.t("多图对比拼图", "Image Collage")).font(.title3.weight(.semibold))
                Spacer()
                Picker(L10n.t("布局", "Layout"), selection: $options.layout) {
                    ForEach(CollageLayout.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                .frame(width: 260)

                Picker(L10n.t("底色", "Background"), selection: $options.background) {
                    ForEach(BackgroundPreset.allCases) { Text($0.title).tag($0) }
                }
                .frame(width: 130)
            }

            HStack(spacing: 14) {
                HStack {
                    Text(L10n.t("间距 \(Int(options.spacing))", "Spacing \(Int(options.spacing))")).font(.caption)
                    Slider(value: $options.spacing, in: 0...64)
                }
                HStack {
                    Text(L10n.t("圆角 \(Int(options.cornerRadius))", "Radius \(Int(options.cornerRadius))")).font(.caption)
                    Slider(value: $options.cornerRadius, in: 0...28)
                }
            }

            let chosen = vm.selectedAssetsForCollage()
            HStack(spacing: 8) {
                ForEach(Array(chosen.enumerated()), id: \.element.id) { idx, _ in
                    TextField(L10n.t("图 \(idx + 1) 标签（可留空）", "Label \(idx + 1) (optional)"), text: Binding(
                        get: { idx < labels.count ? labels[idx] : "" },
                        set: { if idx < labels.count { labels[idx] = $0 } }
                    ))
                    .textFieldStyle(.roundedBorder)
                }
            }

            if let previewImage {
                Image(decorative: previewImage, scale: 2)
                    .resizable()
                    .scaledToFit()
                    .frame(maxWidth: .infinity, maxHeight: 340)
                    .background(Color.black.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
            }

            HStack {
                Button(L10n.t("取消", "Cancel")) { vm.showCollageSheet = false }
                Spacer()
                Button(L10n.t("在编辑器打开", "Open in Editor")) {
                    if let img = previewImage {
                        vm.showCollageSheet = false
                        vm.onOpenEditor?(img, 2.0, L10n.t("多图拼图", "Collage"))
                    }
                }
                .disabled(previewImage == nil)
                Button(L10n.t("复制并入库", "Copy & Save")) {
                    if let img = previewImage {
                        vm.onSaveCollage?(img)
                        vm.onCopyImage?(img)
                        vm.showCollageSheet = false
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(previewImage == nil)
            }
        }
        .padding(16)
        .frame(width: 740, height: 540)
        .onAppear { regenerate() }
        .onChange(of: options) { _, _ in regenerate() }
        .onChange(of: labels) { _, _ in regenerate() }
    }

    private func regenerate() {
        let chosen = vm.selectedAssetsForCollage()
        let items: [CollageItem] = chosen.enumerated().compactMap { idx, asset in
            guard let img = vm.loadImage(for: asset) else { return nil }
            let label = idx < labels.count ? labels[idx] : ""
            return CollageItem(image: img, label: label)
        }
        previewImage = try? ImageCollage.render(items: items, options: options)
    }
}
