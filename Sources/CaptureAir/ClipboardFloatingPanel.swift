import AppKit
import ApplicationServices
import Carbon
import CaptureAirCore
import Observation
import SwiftUI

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
private final class ClipboardHUDPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

@MainActor
private final class ClipboardOrbPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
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
    @ObservationIgnored var onCopyText: ((String) -> Void)?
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

    func copyEntry(_ entry: ClipboardEntry, silent: Bool = false) {
        selectedID = entry.id
        if entry.kind == .text, let text = entry.textContent {
            onCopyText?(text)
            if !silent { flashStatus(L10n.t("已复制文本", "Copied text")) }
        } else if let img = loadCGImage(for: entry) {
            onCopyImage?(img)
            if !silent { flashStatus(L10n.t("已复制图片", "Copied image")) }
        }
    }

    func pasteEntry(_ entry: ClipboardEntry) {
        copyEntry(entry, silent: true)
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
        onCopyText?(joined)
        flashStatus(L10n.t("已合并断行并复制", "Joined lines & copied"))
    }

    func copyPrettyJSON(_ text: String) {
        guard let pretty = ClipboardTextTransform.prettyPrintedJSON(text) else { return }
        onCopyText?(pretty)
        flashStatus(L10n.t("已格式化 JSON 并复制", "Formatted JSON & copied"))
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

@MainActor
final class ClipboardFloatingController {
    let model: ClipboardFloatingModel
    private var panel: ClipboardHUDPanel?
    private var orbPanel: ClipboardOrbPanel?
    private var previousApp: NSRunningApplication?
    private var outsideClickMonitor: Any?
    private var localKeyMonitor: Any?
    /// Once the user explicitly minimizes into a floating orb, clicking outside or pasting
    /// while unpinned folds back into the orb instead of dismissing it completely.
    private var keepsOrbWhenDismissed = false

    private static let defaultExpandedSize = CGSize(width: 392, height: 520)
    private static let minExpandedSize = CGSize(width: 340, height: 320)
    private static let maxExpandedSize = CGSize(width: 780, height: 960)
    private static let minimizedSize = CGSize(width: 48, height: 48)
    private var rememberedExpandedSize = CGSize(width: 392, height: 520)

    var isVisible: Bool { panel?.isVisible == true || orbPanel?.isVisible == true }

    init(store: LibraryStore, preferences: AppPreferences, monitor: ClipboardMonitor) {
        self.model = ClipboardFloatingModel(store: store, preferences: preferences, monitor: monitor)
        self.model.onAutoPaste = { [weak self] in self?.performAutoPaste() }
        self.model.onToggleMinimize = { [weak self] in self?.toggleMinimize() }
        self.model.onClose = { [weak self] in self?.hide() }
    }

    func reloadIfVisible() {
        guard panel?.isVisible == true else { return }
        model.reload()
    }

    func toggle() {
        if orbPanel?.isVisible == true {
            setMinimized(false)
        } else if panel?.isVisible == true {
            if keepsOrbWhenDismissed {
                setMinimized(true)
            } else {
                hide()
            }
        } else {
            show()
        }
    }

    func toggleMinimize() {
        setMinimized(!model.isMinimized)
    }

    func setMinimized(_ minimized: Bool) {
        if minimized {
            guard let p = panel else { return }
            let current = p.frame
            if p.isVisible {
                rememberExpandedSize(from: current.size)
            }
            keepsOrbWhenDismissed = true
            model.editingEntry = nil
            model.isMinimized = true

            let screen = NSScreen.screens.first(where: { $0.frame.intersects(current) }) ?? NSScreen.main
            let vis = screen?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1280, height: 800)
            let anchorRight = current.midX >= vis.midX
            let s = Self.minimizedSize
            let rawX = anchorRight ? current.maxX - s.width : current.minX
            let rawY = current.maxY - s.height
            let orbRect = Self.clampedRect(origin: CGPoint(x: rawX, y: rawY), size: s, visible: vis, margin: 10)

            let orb = ensureOrbPanel(frame: orbRect)
            orb.setFrame(orbRect, display: true)
            orb.hidesOnDeactivate = false
            orb.level = AirTheme.WindowPriority.popup

            removeMonitors()
            p.orderOut(nil)
            orb.orderFrontRegardless()
        } else {
            captureFrontmostApp()
            model.needsAccessibilityPrompt = false
            model.reload()
            model.isMinimized = false

            let anchorFrame = orbPanel?.frame ?? panel?.frame ?? CGRect(origin: NSEvent.mouseLocation, size: Self.minimizedSize)
            let screen = NSScreen.screens.first(where: { $0.frame.intersects(anchorFrame) }) ?? NSScreen.main
            let vis = screen?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1280, height: 800)
            let anchorRight = anchorFrame.midX >= vis.midX
            let s = fittedExpandedSize(for: vis)
            let rawX = anchorRight ? anchorFrame.maxX - s.width : anchorFrame.minX
            let rawY = anchorFrame.maxY - s.height
            let rect = Self.clampedRect(origin: CGPoint(x: rawX, y: rawY), size: s, visible: vis, margin: 12)

            let p = ensureExpandedPanel(frame: rect)
            p.setFrame(rect, display: true)
            p.hidesOnDeactivate = false
            p.level = AirTheme.WindowPriority.popup

            orbPanel?.orderOut(nil)
            p.orderFrontRegardless()
            installMonitors()
        }
    }

    private func rememberExpandedSize(from size: CGSize) {
        guard size.width >= Self.minExpandedSize.width,
              size.height >= Self.minExpandedSize.height else { return }
        rememberedExpandedSize = CGSize(
            width: min(max(size.width, Self.minExpandedSize.width), Self.maxExpandedSize.width).rounded(),
            height: min(max(size.height, Self.minExpandedSize.height), Self.maxExpandedSize.height).rounded()
        )
    }

    private func fittedExpandedSize(for visible: CGRect) -> CGSize {
        let maxW = max(Self.minExpandedSize.width, min(Self.maxExpandedSize.width, visible.width - 24))
        let maxH = max(Self.minExpandedSize.height, min(Self.maxExpandedSize.height, visible.height - 24))
        return CGSize(
            width: min(max(rememberedExpandedSize.width, Self.minExpandedSize.width), maxW).rounded(),
            height: min(max(rememberedExpandedSize.height, Self.minExpandedSize.height), maxH).rounded()
        )
    }

    private func captureFrontmostApp() {
        let front = NSWorkspace.shared.frontmostApplication
        if front?.processIdentifier != ProcessInfo.processInfo.processIdentifier {
            previousApp = front
        }
    }

    private func ensureExpandedPanel(frame rect: CGRect) -> ClipboardHUDPanel {
        if let existing = panel { return existing }
        let created = ClipboardHUDPanel(
            contentRect: rect,
            styleMask: [.borderless, .nonactivatingPanel, .resizable],
            backing: .buffered, defer: false
        )
        created.backgroundColor = .clear
        created.isOpaque = false
        created.hasShadow = true
        created.isFloatingPanel = true
        created.isMovable = true
        created.isMovableByWindowBackground = true
        created.minSize = Self.minExpandedSize
        created.maxSize = Self.maxExpandedSize
        created.level = AirTheme.WindowPriority.popup
        created.isReleasedWhenClosed = false
        created.hidesOnDeactivate = false
        created.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]

        let host = NSHostingView(rootView: ClipboardFloatingView(model: model))
        host.sizingOptions = []
        host.autoresizingMask = [.width, .height]
        host.frame = CGRect(origin: .zero, size: rect.size)
        created.contentView = host
        created.setFrame(rect, display: true)
        panel = created
        return created
    }

    private func ensureOrbPanel(frame rect: CGRect) -> ClipboardOrbPanel {
        if let existing = orbPanel { return existing }
        let created = ClipboardOrbPanel(
            contentRect: rect,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered, defer: false
        )
        created.backgroundColor = .clear
        created.isOpaque = false
        created.hasShadow = true
        created.isFloatingPanel = true
        created.isMovable = true
        created.isMovableByWindowBackground = false
        created.level = AirTheme.WindowPriority.popup
        created.isReleasedWhenClosed = false
        created.hidesOnDeactivate = false
        created.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]

        let host = NSHostingView(rootView: ClipboardMinimizedOrbView(model: model))
        host.sizingOptions = []
        host.frame = CGRect(origin: .zero, size: rect.size)
        created.contentView = host
        created.setFrame(rect, display: true)
        orbPanel = created
        return created
    }

    func show() {
        captureFrontmostApp()
        model.needsAccessibilityPrompt = false
        model.isMinimized = false
        model.reload()
        orbPanel?.orderOut(nil)

        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first(where: { $0.frame.contains(mouse) }) ?? NSScreen.main
        let vis = screen?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1280, height: 800)
        let size = fittedExpandedSize(for: vis)

        let hadExisting = panel != nil
        let initialRect = Self.anchoredRect(size: size, near: mouse, visible: vis)
        let p = ensureExpandedPanel(frame: initialRect)
        if hadExisting {
            if !model.isWindowPinned {
                p.setFrame(initialRect, display: true)
            } else {
                let rect = Self.clampedRect(origin: p.frame.origin, size: size, visible: vis, margin: 12)
                p.setFrame(rect, display: true)
            }
        }
        p.hidesOnDeactivate = false
        p.level = AirTheme.WindowPriority.popup
        p.orderFrontRegardless()
        installMonitors()
    }

    func hide() {
        if let p = panel, p.isVisible {
            rememberExpandedSize(from: p.frame.size)
        }
        removeMonitors()
        keepsOrbWhenDismissed = false
        model.editingEntry = nil
        model.isMinimized = false
        panel?.orderOut(nil)
        orbPanel?.orderOut(nil)
    }

    private func dismissTransientPanel() {
        if keepsOrbWhenDismissed {
            setMinimized(true)
        } else {
            hide()
        }
    }

    private func performAutoPaste() {
        let targetApp = previousApp
        if !model.isWindowPinned {
            dismissTransientPanel()
        }
        if let targetApp, !targetApp.isTerminated {
            targetApp.activate()
        }
        // Delay slightly so target app regains key focus before synthesizing ⌘V.
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(75))
            Self.postCommandV()
        }
    }

    private static func postCommandV() {
        guard let src = CGEventSource(stateID: .hidSystemState),
              let down = CGEvent(keyboardEventSource: src, virtualKey: CGKeyCode(kVK_ANSI_V), keyDown: true),
              let up = CGEvent(keyboardEventSource: src, virtualKey: CGKeyCode(kVK_ANSI_V), keyDown: false) else {
            return
        }
        down.flags = .maskCommand
        up.flags = .maskCommand
        down.post(tap: .cghidEventTap)
        up.post(tap: .cghidEventTap)
    }

    private func installMonitors() {
        removeMonitors()
        outsideClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, let panel = self.panel, panel.isVisible,
                      !self.model.isWindowPinned, !self.model.isMinimized,
                      self.model.editingEntry == nil else { return }
                let loc = NSEvent.mouseLocation
                if !panel.frame.contains(loc) {
                    self.dismissTransientPanel()
                }
            }
        }
        localKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, let panel = self.panel, panel.isVisible,
                  event.window === panel, !self.model.isMinimized,
                  self.model.editingEntry == nil else {
                return event
            }
            if event.keyCode == 53 { // Esc
                self.dismissTransientPanel()
                return nil
            }
            if event.keyCode == 126 { // Up
                self.model.moveSelection(delta: -1)
                return nil
            }
            if event.keyCode == 125 { // Down
                self.model.moveSelection(delta: 1)
                return nil
            }
            if event.keyCode == 36 || event.keyCode == 76 { // Return
                self.model.pasteSelected()
                return nil
            }
            if event.modifierFlags.contains(.command),
               event.charactersIgnoringModifiers?.lowercased() == "c",
               !(panel.firstResponder is NSTextView) {
                self.model.copySelected()
                return nil
            }
            return event
        }
    }

    private func removeMonitors() {
        if let outsideClickMonitor { NSEvent.removeMonitor(outsideClickMonitor) }
        if let localKeyMonitor { NSEvent.removeMonitor(localKeyMonitor) }
        outsideClickMonitor = nil
        localKeyMonitor = nil
    }

    private static func anchoredRect(size: CGSize, near point: CGPoint, visible: CGRect) -> CGRect {
        let x = min(max(visible.minX + 16, point.x - size.width / 2), visible.maxX - size.width - 16)
        let y = min(max(visible.minY + 20, point.y - size.height + 40), visible.maxY - size.height - 20)
        return CGRect(x: x.rounded(), y: y.rounded(), width: size.width, height: size.height)
    }

    private static func clampedRect(origin: CGPoint, size: CGSize, visible: CGRect, margin: CGFloat) -> CGRect {
        let x = min(max(visible.minX + margin, origin.x), visible.maxX - size.width - margin)
        let y = min(max(visible.minY + margin, origin.y), visible.maxY - size.height - margin)
        return CGRect(x: x.rounded(), y: y.rounded(), width: size.width, height: size.height)
    }
}

// MARK: - SwiftUI Views

private struct ClipboardFloatingView: View {
    @Bindable var model: ClipboardFloatingModel
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        AirFloatingChrome(cornerRadius: 16, padding: 12) {
            VStack(spacing: 9) {
                headerRow
                searchAndFilterRow

                if !model.preferences.clipboardHistoryEnabled {
                    enablePromptBanner
                }

                if model.filteredEntries.isEmpty {
                    emptyState
                } else {
                    ScrollView {
                        LazyVStack(spacing: 6) {
                            ForEach(model.filteredEntries) { entry in
                                ClipboardFloatingRow(model: model, entry: entry)
                            }
                        }
                        .padding(.vertical, 2)
                    }
                }

                footerRow
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .sheet(item: $model.editingEntry) { entry in
            ClipboardTextEditSheet(initialText: entry.textContent ?? "") { updated in
                model.saveEditedText(for: entry, newText: updated)
            } onCancel: {
                model.editingEntry = nil
            }
        }
    }

    private var headerRow: some View {
        HStack(spacing: 7) {
            // Draggable title bar area (AppKit performDrag works reliably on borderless nonactivating panels)
            HStack(spacing: 7) {
                Image(systemName: "line.3.horizontal")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary.opacity(0.65))
                let dotColor: Color = !model.preferences.clipboardHistoryEnabled
                    ? .secondary
                    : model.monitor.isTemporarilyPaused ? AirTheme.adaptiveAmber : .green
                AirLiveDot(color: dotColor, pulsing: false)
                Text(L10n.t("剪贴板", "Clipboard"))
                    .font(AirType.panelTitle)
                if model.monitor.isTemporarilyPaused {
                    Text(L10n.t("已暂停记录", "Paused"))
                        .font(AirType.badge)
                        .foregroundStyle(AirTheme.adaptiveAmber)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(AirTheme.adaptiveAmber.opacity(0.16), in: Capsule())
                }
                Spacer(minLength: 4)
            }
            .frame(height: 26)
            .contentShape(Rectangle())
            .overlay(AirWindowDragArea(onDoubleClick: { model.onToggleMinimize?() }))
            .help(L10n.t("按住拖动移动悬浮窗 · 双击收起成图标", "Drag to move panel · Double-click to minimize to orb"))

            if model.preferences.clipboardHistoryEnabled {
                AirIconButton(
                    icon: model.monitor.isTemporarilyPaused ? "play.circle.fill" : "pause.circle",
                    title: model.monitor.isTemporarilyPaused ? L10n.t("恢复自动记录", "Resume Recording") : L10n.t("临时暂停记录（保护敏感内容）", "Pause Recording (Privacy)"),
                    isSelected: model.monitor.isTemporarilyPaused,
                    size: CGSize(width: 26, height: 26),
                    tint: AirTheme.adaptiveAmber
                ) {
                    model.monitor.toggleTemporaryPause()
                    model.flashStatus(model.monitor.isTemporarilyPaused ? L10n.t("已临时暂停记录", "Recording paused") : L10n.t("已恢复自动记录", "Recording resumed"))
                }
            }

            AirIconButton(
                icon: model.isWindowPinned ? "pin.fill" : "pin",
                title: model.isWindowPinned ? L10n.t("取消悬浮窗置顶", "Unpin Panel") : L10n.t("钉住悬浮窗（不自动收起）", "Pin Panel Open"),
                isSelected: model.isWindowPinned,
                size: CGSize(width: 26, height: 26)
            ) {
                model.isWindowPinned.toggle()
                model.flashStatus(model.isWindowPinned ? L10n.t("悬浮窗已钉住置顶", "Panel pinned open") : L10n.t("已取消钉住", "Panel unpinned"))
            }

            AirIconButton(
                icon: "minus",
                title: L10n.t("收起为悬浮图标（不遮挡屏幕）", "Minimize to Floating Orb"),
                size: CGSize(width: 26, height: 26)
            ) {
                model.onToggleMinimize?()
            }

            AirIconButton(icon: "xmark", title: L10n.t("关闭 (Esc)", "Close (Esc)"), size: CGSize(width: 26, height: 26)) {
                model.onClose?()
            }
        }
    }

    private var searchAndFilterRow: some View {
        HStack(spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                TextField(L10n.t("搜索复制过的文字…", "Search clipboard…"), text: $model.searchText)
                    .textFieldStyle(.plain)
                    .font(.system(size: 13))
                    .onChange(of: model.searchText) { _, _ in model.reload() }
                if !model.searchText.isEmpty {
                    Button {
                        model.searchText = ""
                        model.reload()
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 9)
            .frame(height: 29)
            .background(AirTheme.trayFill(scheme), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Color.primary.opacity(0.06), lineWidth: 0.6))

            AirSegmentedControl(
                options: ClipboardFilterKind.allCases,
                selection: model.filter,
                title: \.title,
                height: 24
            ) { kind in
                model.filter = kind
            }
        }
    }

    private var enablePromptBanner: some View {
        HStack(spacing: 8) {
            Image(systemName: "doc.on.clipboard")
                .foregroundStyle(AirTheme.glacialBlue)
            Text(L10n.t("剪贴板自动记录尚未开启", "Clipboard history is off"))
                .font(.caption)
                .foregroundStyle(.secondary)
            Spacer()
            Button(L10n.t("立即开启", "Enable")) {
                model.preferences.clipboardHistoryEnabled = true
                model.monitor.setEnabled(true)
                model.flashStatus(L10n.t("已开启剪贴板历史", "Clipboard history enabled"))
            }
            .controlSize(.small)
            .buttonStyle(.borderedProminent)
            .tint(AirTheme.glacialBlue)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(AirTheme.glacialBlue.opacity(0.10), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    private var emptyState: some View {
        VStack(spacing: 8) {
            Spacer()
            Image(systemName: "doc.on.clipboard")
                .font(.system(size: 28))
                .foregroundStyle(.secondary.opacity(0.65))
            Text(model.searchText.isEmpty ? L10n.t("暂无剪贴板记录", "No Clipboard History") : L10n.t("未找到匹配内容", "No Matches"))
                .font(.callout.weight(.medium))
                .foregroundStyle(.secondary)
            Text(L10n.t("复制文字或图片后会自动出现在这里", "Copied text and images appear here automatically"))
                .font(.caption)
                .foregroundStyle(.secondary.opacity(0.8))
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var footerRow: some View {
        VStack(spacing: 5) {
            if model.needsAccessibilityPrompt {
                HStack(spacing: 6) {
                    Image(systemName: "hand.raised.fill")
                        .font(.system(size: 11.5))
                        .foregroundStyle(AirTheme.adaptiveAmber)
                    Text(L10n.t("开启辅助功能权限后，双击可直接粘贴到光标处", "Grant Accessibility access to paste on double-click"))
                        .font(AirType.caption)
                        .foregroundStyle(AirTheme.adaptiveAmber)
                        .lineLimit(1)
                    Spacer()
                    Button(L10n.t("去开启", "Open Settings")) {
                        model.requestAccessibilityPermission()
                    }
                    .controlSize(.small)
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 6)
                .background(AirTheme.adaptiveAmber.opacity(0.14), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            }

            HStack {
                Text(model.statusMessage ?? L10n.t("单击复制 · 双击直粘 · 右键更多操作", "Click to copy · Double-click to paste · Right-click for more"))
                    .font(AirType.caption)
                    .foregroundStyle(model.statusMessage != nil ? AirTheme.glacialBlue : .secondary)
                    .lineLimit(1)
                Spacer()
                Text(L10n.t("\(model.filteredEntries.count) 条", "\(model.filteredEntries.count) \(model.filteredEntries.count == 1 ? "item" : "items")"))
                    .font(AirType.captionMedium.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            .frame(minHeight: 18)
            .contentShape(Rectangle())
            .overlay(AirWindowDragArea())
        }
    }
}

private struct ClipboardFloatingRow: View {
    let model: ClipboardFloatingModel
    let entry: ClipboardEntry

    @Environment(\.colorScheme) private var scheme
    @State private var hovered = false

    var body: some View {
        let isSelected = model.selectedID == entry.id
        HStack(spacing: 9) {
            if entry.kind == .image, let thumb = model.loadThumbnail(for: entry) {
                Image(nsImage: thumb)
                    .resizable()
                    .scaledToFill()
                    .frame(width: 48, height: 36)
                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.75))
            } else {
                Image(systemName: entry.kind == .image ? "photo" : "text.alignleft")
                    .font(.system(size: 13))
                    .foregroundStyle(entry.isPinned ? AirTheme.glacialBlue : .secondary)
                    .frame(width: 30, height: 30)
                    .background(
                        (entry.isPinned ? AirTheme.glacialBlue.opacity(0.14) : Color.primary.opacity(0.06)),
                        in: RoundedRectangle(cornerRadius: 7, style: .continuous)
                    )
            }

            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 5) {
                    if entry.isPinned {
                        Image(systemName: "pin.fill")
                            .font(.system(size: 10.5))
                            .foregroundStyle(AirTheme.glacialBlue)
                    }
                    if entry.kind == .text {
                        Text(entry.textContent ?? "")
                            .font(AirType.body)
                            .lineSpacing(2)
                            .foregroundStyle(.primary)
                            .lineLimit(2)
                    } else {
                        Text(L10n.t("图片 · \(ByteCountFormatter.string(fromByteCount: entry.byteSize, countStyle: .file))", "Image · \(ByteCountFormatter.string(fromByteCount: entry.byteSize, countStyle: .file))"))
                            .font(AirType.rowTitle)
                            .foregroundStyle(.primary)
                    }
                }
                HStack(spacing: 8) {
                    Text(AirTheme.compactTimestamp(entry.createdAt))
                        .font(AirType.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                    if entry.kind == .text, let txt = entry.textContent {
                        Text(L10n.t("\(txt.count) 字", "\(txt.count) chars"))
                            .font(AirType.caption.monospacedDigit())
                            .foregroundStyle(.secondary.opacity(0.85))
                    }
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8.5)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(rowBackground(isSelected: isSelected))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(
                    isSelected ? AirTheme.glacialBlue.opacity(scheme == .dark ? 0.58 : 0.44) : Color.primary.opacity(hovered ? 0.14 : 0.06),
                    lineWidth: isSelected ? 1.2 : 0.75
                )
        )
        .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .onHover { isIn in
            withAnimation(AirTheme.gentleEase) { hovered = isIn }
        }
        .onTapGesture(count: 2) {
            model.pasteEntry(entry)
        }
        .onTapGesture(count: 1) {
            model.copyEntry(entry)
        }
        .contextMenu {
            Button {
                model.pasteEntry(entry)
            } label: {
                Label(L10n.t("粘贴到光标处（双击）", "Paste at Cursor (Double-Click)"), systemImage: "doc.on.clipboard")
            }
            Button {
                model.copyEntry(entry)
            } label: {
                Label(L10n.t("复制", "Copy"), systemImage: "doc.on.doc")
            }

            Divider()

            if entry.kind == .text, let text = entry.textContent {
                Button {
                    model.editingEntry = entry
                } label: {
                    Label(L10n.t("编辑文本…", "Edit Text…"), systemImage: "pencil")
                }
                Button {
                    model.copyCollapsedLine(text)
                } label: {
                    Label(L10n.t("合并断行成一行并复制", "Join Lines & Copy"), systemImage: "text.line.first.and.arrowtriangle.forward")
                }
                if ClipboardTextTransform.prettyPrintedJSON(text) != nil {
                    Button {
                        model.copyPrettyJSON(text)
                    } label: {
                        Label(L10n.t("格式化 JSON 并复制", "Format JSON & Copy"), systemImage: "curlybraces")
                    }
                }
                if let url = ClipboardTextTransform.detectedWebURL(text) {
                    Button {
                        NSWorkspace.shared.open(url)
                    } label: {
                        Label(L10n.t("在浏览器打开链接", "Open Link in Browser"), systemImage: "safari")
                    }
                }
                Button {
                    model.stashEntry(entry)
                } label: {
                    Label(L10n.t("收藏到晾衣架", "Save to Stash"), systemImage: "tray.and.arrow.down")
                }
            } else if entry.kind == .image {
                Button {
                    if let img = model.loadCGImage(for: entry) {
                        model.onPinImage?(img, 2.0)
                    }
                } label: {
                    Label(L10n.t("置顶为贴图", "Pin to Screen"), systemImage: "pin")
                }
                Button {
                    if let img = model.loadCGImage(for: entry) {
                        model.onOpenEditor?(img, 2.0, L10n.t("剪贴板", "Clipboard"))
                    }
                } label: {
                    Label(L10n.t("在图片编辑器中打开", "Open in Editor"), systemImage: "slider.horizontal.3")
                }
                Button {
                    if let img = model.loadCGImage(for: entry) {
                        model.onRecognizeImage?(img)
                    }
                } label: {
                    Label(L10n.t("识别文字 / 二维码", "OCR / QR Code"), systemImage: "text.viewfinder")
                }
            }

            Divider()

            Button {
                model.togglePinEntry(entry)
            } label: {
                Label(entry.isPinned ? L10n.t("取消置顶", "Unpin") : L10n.t("置顶常用条目（永不过期）", "Pin Item (Never Expires)"), systemImage: entry.isPinned ? "pin.slash" : "pin.fill")
            }

            Button(role: .destructive) {
                model.deleteEntry(entry)
            } label: {
                Label(L10n.t("删除", "Delete"), systemImage: "trash")
            }
        }
    }

    private func rowBackground(isSelected: Bool) -> Color {
        if isSelected {
            return AirTheme.glacialBlue.opacity(scheme == .dark ? 0.20 : 0.11)
        }
        if hovered {
            return Color.primary.opacity(scheme == .dark ? 0.09 : 0.05)
        }
        return Color.primary.opacity(scheme == .dark ? 0.04 : 0.025)
    }
}

private struct ClipboardTextEditSheet: View {
    @State var text: String
    let onSave: (String) -> Void
    let onCancel: () -> Void

    init(initialText: String, onSave: @escaping (String) -> Void, onCancel: @escaping () -> Void) {
        _text = State(initialValue: initialText)
        self.onSave = onSave
        self.onCancel = onCancel
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(L10n.t("编辑剪贴板文本", "Edit Clipboard Text")).font(.headline)
            TextEditor(text: $text)
                .font(.body)
                .frame(minHeight: 160)
                .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(Color.primary.opacity(0.14)))
            HStack {
                Text(L10n.t("\(text.count) 字符", "\(text.count) chars"))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                Spacer()
                Button(L10n.t("取消", "Cancel"), action: onCancel)
                Button(L10n.t("保存修改", "Save")) { onSave(text) }
                    .buttonStyle(.borderedProminent)
                    .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(16)
        .frame(width: 400, height: 260)
    }
}

private struct ClipboardMinimizedOrbView: View {
    @Bindable var model: ClipboardFloatingModel
    @Environment(\.colorScheme) private var scheme
    @State private var isHovered = false

    private var dotColor: Color {
        if !model.preferences.clipboardHistoryEnabled { return .secondary }
        return model.monitor.isTemporarilyPaused ? AirTheme.adaptiveAmber : .green
    }

    var body: some View {
        AirFloatingChrome(cornerRadius: 14, padding: 0) {
            ZStack {
                if isHovered {
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(AirTheme.glacialBlue.opacity(scheme == .dark ? 0.22 : 0.12))
                }
                Image(systemName: "doc.on.clipboard.fill")
                    .font(.system(size: 18, weight: .medium))
                    .foregroundStyle(model.monitor.isTemporarilyPaused ? AirTheme.adaptiveAmber : AirTheme.glacialBlue)
                    .scaleEffect(isHovered ? 1.06 : 1.0)
                    .animation(AirTheme.gentleEase, value: isHovered)

                Circle()
                    .fill(dotColor)
                    .frame(width: 7, height: 7)
                    .overlay(Circle().strokeBorder(Color(nsColor: .windowBackgroundColor).opacity(0.85), lineWidth: 1))
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                    .padding(7)
            }
            .frame(width: 48, height: 48)
        }
        .frame(width: 48, height: 48)
        .overlay(
            OrbInteractiveOverlay(
                isHistoryEnabled: model.preferences.clipboardHistoryEnabled,
                isPaused: model.monitor.isTemporarilyPaused,
                hasEntries: !model.entries.isEmpty,
                onClick: { model.onToggleMinimize?() },
                onCopyLatest: {
                    if let first = model.entries.first {
                        model.copyEntry(first)
                    }
                },
                onTogglePause: { model.monitor.toggleTemporaryPause() },
                onClose: { model.onClose?() },
                onHoverChanged: { isHovered = $0 }
            )
        )
        .help(L10n.t("点击展开剪贴板悬浮窗 · 拖动可移到任意角落 · 右键更多操作", "Click to expand Clipboard · Drag to move · Right-click for menu"))
    }
}

private struct OrbInteractiveOverlay: NSViewRepresentable {
    let isHistoryEnabled: Bool
    let isPaused: Bool
    let hasEntries: Bool
    let onClick: () -> Void
    let onCopyLatest: () -> Void
    let onTogglePause: () -> Void
    let onClose: () -> Void
    let onHoverChanged: (Bool) -> Void

    func makeNSView(context: Context) -> OrbInteractiveNSView {
        let view = OrbInteractiveNSView()
        apply(to: view)
        return view
    }

    func updateNSView(_ nsView: OrbInteractiveNSView, context: Context) {
        apply(to: nsView)
    }

    private func apply(to view: OrbInteractiveNSView) {
        view.isHistoryEnabled = isHistoryEnabled
        view.isPaused = isPaused
        view.hasEntries = hasEntries
        view.onClick = onClick
        view.onCopyLatest = onCopyLatest
        view.onTogglePause = onTogglePause
        view.onClose = onClose
        view.onHoverChanged = onHoverChanged
    }

    final class OrbInteractiveNSView: NSView {
        var isHistoryEnabled = true
        var isPaused = false
        var hasEntries = false
        var onClick: (() -> Void)?
        var onCopyLatest: (() -> Void)?
        var onTogglePause: (() -> Void)?
        var onClose: (() -> Void)?
        var onHoverChanged: ((Bool) -> Void)?

        private var downScreenPoint: NSPoint = .zero
        private var initialWindowOrigin: NSPoint = .zero
        private var didDrag = false
        private var trackingArea: NSTrackingArea?

        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            if let trackingArea { removeTrackingArea(trackingArea) }
            let area = NSTrackingArea(
                rect: bounds,
                options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                owner: self,
                userInfo: nil
            )
            addTrackingArea(area)
            trackingArea = area
        }

        override func mouseEntered(with event: NSEvent) {
            onHoverChanged?(true)
        }

        override func mouseExited(with event: NSEvent) {
            onHoverChanged?(false)
        }

        override func mouseDown(with event: NSEvent) {
            guard let window else { return }
            downScreenPoint = NSEvent.mouseLocation
            initialWindowOrigin = window.frame.origin
            didDrag = false
        }

        override func mouseDragged(with event: NSEvent) {
            guard let window else { return }
            let current = NSEvent.mouseLocation
            let dx = current.x - downScreenPoint.x
            let dy = current.y - downScreenPoint.y
            if !didDrag && hypot(dx, dy) < 4 {
                return
            }
            didDrag = true
            window.setFrameOrigin(NSPoint(
                x: (initialWindowOrigin.x + dx).rounded(),
                y: (initialWindowOrigin.y + dy).rounded()
            ))
        }

        override func mouseUp(with event: NSEvent) {
            if !didDrag {
                onClick?()
            }
            didDrag = false
        }

        override func menu(for event: NSEvent) -> NSMenu? {
            let menu = NSMenu()
            let expand = NSMenuItem(title: L10n.t("展开剪贴板 (⌥⇧V)", "Expand Clipboard (⌥⇧V)"), action: #selector(handleExpand), keyEquivalent: "")
            expand.target = self
            menu.addItem(expand)

            if hasEntries {
                let copy = NSMenuItem(title: L10n.t("复制最近一条", "Copy Latest Item"), action: #selector(handleCopyLatest), keyEquivalent: "")
                copy.target = self
                menu.addItem(copy)
            }

            if isHistoryEnabled {
                let pauseTitle = isPaused ? L10n.t("恢复自动记录", "Resume Recording") : L10n.t("临时暂停记录", "Pause Recording")
                let pause = NSMenuItem(title: pauseTitle, action: #selector(handleTogglePause), keyEquivalent: "")
                pause.target = self
                menu.addItem(pause)
            }

            menu.addItem(.separator())

            let close = NSMenuItem(title: L10n.t("关闭悬浮窗", "Close Panel"), action: #selector(handleClose), keyEquivalent: "")
            close.target = self
            menu.addItem(close)
            return menu
        }

        @objc private func handleExpand() { onClick?() }
        @objc private func handleCopyLatest() { onCopyLatest?() }
        @objc private func handleTogglePause() { onTogglePause?() }
        @objc private func handleClose() { onClose?() }
    }
}
