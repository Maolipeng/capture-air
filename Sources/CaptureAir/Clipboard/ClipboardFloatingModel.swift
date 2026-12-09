import AppKit
import CaptureAirCore
import Observation

enum ClipboardFilterKind: String, CaseIterable, Identifiable {
    case all, text, image

    var id: String { rawValue }
    var title: String {
        switch self {
        case .all: L10n.t("全部", "All")
        case .text: L10n.t("文本", "Text")
        case .image: L10n.t("图片", "Image")
        }
    }
}

@MainActor
@Observable
final class ClipboardFloatingModel {
    let store: LibraryStore
    let preferences: AppPreferences
    let monitor: ClipboardMonitor

    var entries: [ClipboardEntry] = []
    var searchText = ""
    var filter: ClipboardFilterKind = .all
    var selectedID: UUID?
    var isWindowPinned = false
    var isMinimized = false
    var editingEntry: ClipboardEntry?
    var statusMessage: String?
    var needsAccessibilityPrompt = false

    @ObservationIgnored var onCopyImage: ((CGImage) -> Void)?
    @ObservationIgnored var onCopyText: ((String) throws -> Void)?
    @ObservationIgnored var onOpenEditor: ((CGImage, CGFloat, String?) -> Void)?
    @ObservationIgnored var onPinImage: ((CGImage, CGFloat) -> Void)?
    @ObservationIgnored var onRecognizeImage: ((CGImage) -> Void)?
    @ObservationIgnored var onStashNote: ((String, String) -> Void)?
    @ObservationIgnored var onAutoPaste: (() -> Void)?
    @ObservationIgnored var onToggleMinimize: (() -> Void)?
    @ObservationIgnored var onClose: (() -> Void)?
    @ObservationIgnored var onDataChanged: (() -> Void)?

    @ObservationIgnored private var statusClearTask: Task<Void, Never>?
    @ObservationIgnored private let thumbnailCache: NSCache<NSUUID, NSImage> = {
        let c = NSCache<NSUUID, NSImage>()
        c.countLimit = 48
        return c
    }()

    init(store: LibraryStore, preferences: AppPreferences, monitor: ClipboardMonitor) {
        self.store = store
        self.preferences = preferences
        self.monitor = monitor
    }

    var filteredEntries: [ClipboardEntry] {
        entries.filter { entry in
            switch filter {
            case .all: return true
            case .text: return entry.kind == .text
            case .image: return entry.kind == .image
            }
        }
    }

    func reload() {
        entries = (try? store.fetchClipboardEntries(search: searchText)) ?? []
        if let sel = selectedID, !filteredEntries.contains(where: { $0.id == sel }) {
            selectedID = filteredEntries.first?.id
        } else if selectedID == nil {
            selectedID = filteredEntries.first?.id
        }
    }

    func loadThumbnail(for entry: ClipboardEntry) -> NSImage? {
        guard entry.kind == .image else { return nil }
        let key = entry.id as NSUUID
        if let cached = thumbnailCache.object(forKey: key) {
            return cached
        }
        guard let url = store.clipboardFileURL(for: entry),
              let src = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCacheImmediately: true,
                kCGImageSourceThumbnailMaxPixelSize: 140
              ] as CFDictionary) else { return nil }
        let img = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
        thumbnailCache.setObject(img, forKey: key)
        return img
    }

    func loadCGImage(for entry: ClipboardEntry) -> CGImage? {
        guard entry.kind == .image, let url = store.clipboardFileURL(for: entry) else { return nil }
        return try? ImageDocument.loadNormalizedImage(from: url)
    }

    @discardableResult
    func copyEntry(_ entry: ClipboardEntry, silent: Bool = false) -> Bool {
        selectedID = entry.id
        if entry.kind == .text, let text = entry.textContent {
            return copyText(text, message: silent ? nil : L10n.t("已复制文本", "Copied text"))
        } else if let img = loadCGImage(for: entry) {
            onCopyImage?(img)
            if !silent { flashStatus(L10n.t("已复制图片", "Copied image")) }
            return true
        }
        return false
    }

    func pasteEntry(_ entry: ClipboardEntry) {
        guard copyEntry(entry, silent: true) else { return }
        if AXIsProcessTrusted() {
            needsAccessibilityPrompt = false
            flashStatus(L10n.t("已粘贴到光标处", "Pasted at cursor"))
            onAutoPaste?()
        } else {
            needsAccessibilityPrompt = true
            flashStatus(L10n.t("已复制 · 授权辅助功能后双击即可直粘", "Copied · Enable Accessibility to double-click paste"))
        }
    }

    func togglePinEntry(_ entry: ClipboardEntry) {
        do {
            try store.setClipboardPinned(id: entry.id, pinned: !entry.isPinned)
            reload()
            onDataChanged?()
            flashStatus(entry.isPinned ? L10n.t("已取消置顶", "Unpinned") : L10n.t("已置顶为常用条目", "Pinned item"))
        } catch {
            flashStatus(L10n.t("更新失败：\(error.localizedDescription)", "Update failed: \(error.localizedDescription)"))
        }
    }

    func saveEditedText(for entry: ClipboardEntry, newText: String) {
        do {
            try store.updateClipboardText(id: entry.id, text: newText)
            editingEntry = nil
            reload()
            onDataChanged?()
            flashStatus(L10n.t("已保存修改", "Changes saved"))
        } catch {
            flashStatus(L10n.t("保存失败：\(error.localizedDescription)", "Save failed: \(error.localizedDescription)"))
        }
    }

    func deleteEntry(_ entry: ClipboardEntry) {
        thumbnailCache.removeObject(forKey: entry.id as NSUUID)
        try? store.deleteClipboardEntry(id: entry.id)
        reload()
        onDataChanged?()
        flashStatus(L10n.t("已删除", "Deleted"))
    }

    func copyCollapsedLine(_ text: String) {
        let joined = ClipboardTextTransform.collapseLineBreaks(text)
        copyText(joined, message: L10n.t("已合并断行并复制", "Joined lines & copied"))
    }

    func copyPrettyJSON(_ text: String) {
        guard let pretty = ClipboardTextTransform.prettyPrintedJSON(text) else { return }
        copyText(pretty, message: L10n.t("已格式化 JSON 并复制", "Formatted JSON & copied"))
    }

    @discardableResult
    private func copyText(_ text: String, message: String?) -> Bool {
        guard let onCopyText else { return false }
        do {
            try onCopyText(text)
            if let message { flashStatus(message) }
            return true
        } catch {
            flashStatus(error.localizedDescription)
            return false
        }
    }

    func stashEntry(_ entry: ClipboardEntry) {
        guard entry.kind == .text, let text = entry.textContent else { return }
        let title = String(text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(24))
        onStashNote?(title.isEmpty ? L10n.t("剪贴板收藏", "Clipboard Clip") : title, text)
        flashStatus(L10n.t("已收藏到晾衣架", "Saved to Stash"))
    }

    func moveSelection(delta: Int) {
        let list = filteredEntries
        guard !list.isEmpty else { return }
        if let current = selectedID, let idx = list.firstIndex(where: { $0.id == current }) {
            let next = max(0, min(list.count - 1, idx + delta))
            selectedID = list[next].id
        } else {
            selectedID = list.first?.id
        }
    }

    func pasteSelected() {
        guard let sel = selectedID, let entry = filteredEntries.first(where: { $0.id == sel }) else { return }
        pasteEntry(entry)
    }

    func copySelected() {
        guard let sel = selectedID, let entry = filteredEntries.first(where: { $0.id == sel }) else { return }
        copyEntry(entry)
    }

    func requestAccessibilityPermission() {
        let key = "AXTrustedCheckOptionPrompt" as CFString
        let opts = [key: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(opts)
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    func flashStatus(_ msg: String) {
        statusClearTask?.cancel()
        statusMessage = msg
        statusClearTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(2.4))
            guard let self, !Task.isCancelled, self.statusMessage == msg else { return }
            self.statusMessage = nil
        }
    }
}
