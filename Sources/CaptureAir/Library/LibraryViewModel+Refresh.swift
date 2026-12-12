import CaptureAirCore
import Foundation

private actor LibraryReader {
    static let shared = LibraryReader()
    static let pageSize = 100

    func history(_ store: LibraryStore, _ query: String, _ kind: AssetKind?, offset: Int) throws -> [LibraryAsset] {
        try store.fetchAssets(search: query, kind: kind, limit: Self.pageSize + 1, offset: offset)
    }

    func clipboard(_ store: LibraryStore, _ query: String) throws -> [ClipboardEntry] {
        try store.fetchClipboardEntries(search: query)
    }

    func stash(_ store: LibraryStore) throws -> [StashEntry] {
        try store.fetchStashEntries()
    }

    func metadata(_ store: LibraryStore) throws -> ([ProjectKit], StorageStats) {
        try Task.checkCancellation()
        let kits = try store.fetchProjectKits(includeArchived: true)
        try Task.checkCancellation()
        return (kits, store.storageStats())
    }

    func items(_ store: LibraryStore, _ id: UUID) throws -> [ProjectKitItem] {
        try Task.checkCancellation()
        return try store.fetchProjectKitItems(kitID: id)
    }
}

extension LibraryViewModel {
    func reloadAll() {
        refreshRows()
        evidence.refreshIfNeeded()
        kitTask?.cancel()
        metadataTask?.cancel()
        metadataTask = Task { [weak self, store] in
            do {
                let (kits, stats) = try await LibraryReader.shared.metadata(store)
                guard !Task.isCancelled, let self else { return }
                self.metadataError = nil
                self.projectKits = kits
                self.stats = stats
                let preferred = self.selectedProjectKitID ?? self.preferences.activeProjectKitID
                self.selectedProjectKitID = kits.first { $0.id == preferred }?.id ?? kits.first?.id
                if self.activeTab == .projectKits { self.loadKitItems(self.selectedProjectKitID) }
            } catch {
                if !Task.isCancelled { self?.metadataError = error.localizedDescription }
            }
        }
    }

    func loadKitItems(_ id: UUID?) {
        kitTask?.cancel()
        if selectedKitItems.first?.kitID != id { selectedKitItems = [] }
        guard let id else { return }
        kitTask = Task { [weak self, store] in
            do {
                let items = try await LibraryReader.shared.items(store, id)
                guard !Task.isCancelled, self?.selectedProjectKitID == id else { return }
                self?.selectedKitItems = items
                self?.readError = nil
            } catch {
                if !Task.isCancelled { self?.readError = error.localizedDescription }
            }
        }
    }

    func scheduleSearch() {
        guard activeTab == .history || activeTab == .clipboard else { return }
        refreshRows(debounce: true)
    }

    func loadMoreHistory() {
        guard activeTab == .history, hasMoreHistory, !isLoading else { return }
        refreshRows(offset: assets.count)
    }

    private func refreshRows(debounce: Bool = false, offset: Int = 0) {
        searchTask?.cancel()
        readError = nil
        isLoading = false
        if offset == 0 { hasMoreHistory = false }
        let tab = activeTab
        guard tab != .projectKits, tab != .evidence else { return }
        isLoading = true
        let query = searchText
        let kind = kindFilter
        searchTask = Task { [weak self, store] in
            defer { if !Task.isCancelled { self?.isLoading = false } }
            do {
                if debounce { try await Task.sleep(for: .milliseconds(160)) }
                let reader = LibraryReader.shared
                switch tab {
                case .history:
                    let rows = try await reader.history(store, query, kind, offset: offset)
                    guard !Task.isCancelled, let self, self.activeTab == tab else { return }
                    self.hasMoreHistory = rows.count > LibraryReader.pageSize
                    let page = rows.prefix(LibraryReader.pageSize)
                    if offset == 0 { self.assets = Array(page) }
                    else {
                        let existing = Set(self.assets.map(\.id))
                        self.assets.append(contentsOf: page.filter { !existing.contains($0.id) })
                    }
                case .clipboard:
                    let rows = try await reader.clipboard(store, query)
                    guard !Task.isCancelled, self?.activeTab == tab else { return }
                    self?.clipboardItems = rows
                case .stash:
                    let rows = try await reader.stash(store)
                    guard !Task.isCancelled, self?.activeTab == tab else { return }
                    self?.stashItems = rows
                default: break
                }
            } catch {
                if !Task.isCancelled { self?.readError = error.localizedDescription }
            }
        }
    }
}
