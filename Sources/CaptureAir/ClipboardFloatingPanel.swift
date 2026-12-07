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
        case .all: "全部"
        case .text: "文本"
        case .image: "图片"
        }
    }
}

@MainActor
private final class ClipboardHUDPanel: NSPanel {
    override var canBecomeKey: Bool { true }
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
        reload()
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
              let img = NSImage(contentsOf: url) else { return nil }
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
            if !silent { flashStatus("已复制文本") }
        } else if let img = loadCGImage(for: entry) {
            onCopyImage?(img)
            if !silent { flashStatus("已复制图片") }
        }
    }

    func pasteEntry(_ entry: ClipboardEntry) {
        copyEntry(entry, silent: true)
        if AXIsProcessTrusted() {
            needsAccessibilityPrompt = false
            flashStatus("已粘贴到光标处")
            onAutoPaste?()
        } else {
            needsAccessibilityPrompt = true
            flashStatus("已复制 · 授权辅助功能后双击即可直粘")
        }
    }

    func togglePinEntry(_ entry: ClipboardEntry) {
        do {
            try store.setClipboardPinned(id: entry.id, pinned: !entry.isPinned)
            reload()
            onDataChanged?()
            flashStatus(entry.isPinned ? "已取消置顶" : "已置顶为常用条目")
        } catch {
            flashStatus("更新失败：\(error.localizedDescription)")
        }
    }

    func saveEditedText(for entry: ClipboardEntry, newText: String) {
        do {
            try store.updateClipboardText(id: entry.id, text: newText)
            editingEntry = nil
            reload()
            onDataChanged?()
            flashStatus("已保存修改")
        } catch {
            flashStatus("保存失败：\(error.localizedDescription)")
        }
    }

    func deleteEntry(_ entry: ClipboardEntry) {
        thumbnailCache.removeObject(forKey: entry.id as NSUUID)
        try? store.deleteClipboardEntry(id: entry.id)
        reload()
        onDataChanged?()
        flashStatus("已删除")
    }

    func copyCollapsedLine(_ text: String) {
        let joined = ClipboardTextTransform.collapseLineBreaks(text)
        onCopyText?(joined)
        flashStatus("已合并断行并复制")
    }

    func copyPrettyJSON(_ text: String) {
        guard let pretty = ClipboardTextTransform.prettyPrintedJSON(text) else { return }
        onCopyText?(pretty)
        flashStatus("已格式化 JSON 并复制")
    }

    func stashEntry(_ entry: ClipboardEntry) {
        guard entry.kind == .text, let text = entry.textContent else { return }
        let title = String(text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(24))
        onStashNote?(title.isEmpty ? "剪贴板收藏" : title, text)
        flashStatus("已收藏到晾衣架")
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
    private var previousApp: NSRunningApplication?
    private var outsideClickMonitor: Any?
    private var localKeyMonitor: Any?

    var isVisible: Bool { panel?.isVisible == true }

    init(store: LibraryStore, preferences: AppPreferences, monitor: ClipboardMonitor) {
        self.model = ClipboardFloatingModel(store: store, preferences: preferences, monitor: monitor)
        self.model.onAutoPaste = { [weak self] in self?.performAutoPaste() }
        self.model.onClose = { [weak self] in self?.hide() }
    }

    func toggle() {
        if isVisible {
            hide()
        } else {
            show()
        }
    }

    func show() {
        let front = NSWorkspace.shared.frontmostApplication
        if front?.processIdentifier != ProcessInfo.processInfo.processIdentifier {
            previousApp = front
        }
        model.needsAccessibilityPrompt = false
        model.reload()

        let size = CGSize(width: 372, height: 496)
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first(where: { $0.frame.contains(mouse) }) ?? NSScreen.main
        let vis = screen?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1280, height: 800)

        let p: ClipboardHUDPanel
        if let existing = panel {
            p = existing
            if !model.isWindowPinned {
                let rect = Self.anchoredRect(size: size, near: mouse, visible: vis)
                p.setFrame(rect, display: true)
            }
        } else {
            let rect = Self.anchoredRect(size: size, near: mouse, visible: vis)
            let created = ClipboardHUDPanel(
                contentRect: rect,
                styleMask: [.borderless, .nonactivatingPanel],
                backing: .buffered, defer: false
            )
            created.backgroundColor = .clear
            created.isOpaque = false
            created.hasShadow = true
            created.isFloatingPanel = true
            created.isMovable = true
            created.isMovableByWindowBackground = true
            created.level = .floating
            created.isReleasedWhenClosed = false
            created.hidesOnDeactivate = false
            created.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]

            let host = NSHostingView(rootView: ClipboardFloatingView(model: model))
            host.sizingOptions = []
            host.frame = CGRect(origin: .zero, size: size)
            created.contentView = host
            created.setFrame(rect, display: true)
            panel = created
            p = created
        }

        p.orderFrontRegardless()
        installMonitors()
    }

    func hide() {
        removeMonitors()
        model.editingEntry = nil
        panel?.orderOut(nil)
    }

    private func performAutoPaste() {
        let targetApp = previousApp
        if !model.isWindowPinned {
            hide()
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
                      !self.model.isWindowPinned, self.model.editingEntry == nil else { return }
                let loc = NSEvent.mouseLocation
                if !panel.frame.contains(loc) {
                    self.hide()
                }
            }
        }
        localKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, let panel = self.panel, panel.isVisible,
                  event.window === panel, self.model.editingEntry == nil else {
                return event
            }
            if event.keyCode == 53 { // Esc
                self.hide()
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
            .frame(width: 348, height: 472)
        }
        .fixedSize()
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
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.secondary.opacity(0.65))
                let dotColor: Color = !model.preferences.clipboardHistoryEnabled
                    ? .secondary
                    : model.monitor.isTemporarilyPaused ? AirTheme.adaptiveAmber : .green
                AirLiveDot(color: dotColor, pulsing: false)
                Text("剪贴板")
                    .font(.system(size: 13.5, weight: .semibold))
                if model.monitor.isTemporarilyPaused {
                    Text("已暂停记录")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(AirTheme.adaptiveAmber)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(AirTheme.adaptiveAmber.opacity(0.16), in: Capsule())
                }
                Spacer(minLength: 4)
            }
            .frame(height: 26)
            .contentShape(Rectangle())
            .overlay(AirWindowDragArea())
            .help("按住拖动可移动悬浮窗位置")

            if model.preferences.clipboardHistoryEnabled {
                AirIconButton(
                    icon: model.monitor.isTemporarilyPaused ? "play.circle.fill" : "pause.circle",
                    title: model.monitor.isTemporarilyPaused ? "恢复自动记录" : "临时暂停记录（保护敏感内容）",
                    isSelected: model.monitor.isTemporarilyPaused,
                    size: CGSize(width: 26, height: 26),
                    tint: AirTheme.adaptiveAmber
                ) {
                    model.monitor.toggleTemporaryPause()
                    model.flashStatus(model.monitor.isTemporarilyPaused ? "已临时暂停记录" : "已恢复自动记录")
                }
            }

            AirIconButton(
                icon: model.isWindowPinned ? "pin.fill" : "pin",
                title: model.isWindowPinned ? "取消悬浮窗置顶" : "钉住悬浮窗（不自动收起）",
                isSelected: model.isWindowPinned,
                size: CGSize(width: 26, height: 26)
            ) {
                model.isWindowPinned.toggle()
                model.flashStatus(model.isWindowPinned ? "悬浮窗已钉住置顶" : "已取消钉住")
            }

            AirIconButton(icon: "xmark", title: "关闭 (Esc)", size: CGSize(width: 26, height: 26)) {
                model.onClose?()
            }
        }
    }

    private var searchAndFilterRow: some View {
        HStack(spacing: 6) {
            HStack(spacing: 5) {
                Image(systemName: "magnifyingglass")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                TextField("搜索复制过的文字…", text: $model.searchText)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12.5))
                    .onChange(of: model.searchText) { _, _ in model.reload() }
                if !model.searchText.isEmpty {
                    Button {
                        model.searchText = ""
                        model.reload()
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 8)
            .frame(height: 26)
            .background(Color.primary.opacity(scheme == .dark ? 0.10 : 0.06), in: RoundedRectangle(cornerRadius: 7, style: .continuous))

            HStack(spacing: 2) {
                ForEach(ClipboardFilterKind.allCases) { kind in
                    let active = model.filter == kind
                    Button {
                        model.filter = kind
                    } label: {
                        Text(kind.title)
                            .font(.system(size: 11, weight: active ? .semibold : .medium))
                            .foregroundStyle(active ? AirTheme.glacialBlue : .secondary)
                            .padding(.horizontal, 7)
                            .frame(height: 24)
                            .background(
                                active ? AirTheme.glacialBlue.opacity(scheme == .dark ? 0.24 : 0.14) : Color.clear,
                                in: RoundedRectangle(cornerRadius: 6, style: .continuous)
                            )
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(2)
            .background(Color.primary.opacity(scheme == .dark ? 0.08 : 0.05), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
        }
    }

    private var enablePromptBanner: some View {
        HStack(spacing: 8) {
            Image(systemName: "doc.on.clipboard")
                .foregroundStyle(AirTheme.glacialBlue)
            Text("剪贴板自动记录尚未开启")
                .font(.caption)
                .foregroundStyle(.secondary)
            Spacer()
            Button("立即开启") {
                model.preferences.clipboardHistoryEnabled = true
                model.monitor.setEnabled(true)
                model.flashStatus("已开启剪贴板历史")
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
            Text(model.searchText.isEmpty ? "暂无剪贴板记录" : "未找到匹配内容")
                .font(.callout.weight(.medium))
                .foregroundStyle(.secondary)
            Text("复制文字或图片后会自动出现在这里")
                .font(.caption)
                .foregroundStyle(.secondary.opacity(0.8))
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var footerRow: some View {
        VStack(spacing: 4) {
            if model.needsAccessibilityPrompt {
                HStack(spacing: 6) {
                    Image(systemName: "hand.raised.fill")
                        .font(.caption2)
                        .foregroundStyle(AirTheme.adaptiveAmber)
                    Text("开启辅助功能权限后，双击可直接粘贴到光标处")
                        .font(.caption2)
                        .foregroundStyle(AirTheme.adaptiveAmber)
                        .lineLimit(1)
                    Spacer()
                    Button("去开启") {
                        model.requestAccessibilityPermission()
                    }
                    .controlSize(.mini)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background(AirTheme.adaptiveAmber.opacity(0.14), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            }

            HStack {
                Text(model.statusMessage ?? "单击复制 · 双击直粘 · 右键更多操作")
                    .font(.caption2)
                    .foregroundStyle(model.statusMessage != nil ? AirTheme.glacialBlue : .secondary)
                    .lineLimit(1)
                Spacer()
                Text("\(model.filteredEntries.count) 条")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            .frame(minHeight: 16)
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

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 4) {
                    if entry.isPinned {
                        Image(systemName: "pin.fill")
                            .font(.system(size: 9.5))
                            .foregroundStyle(AirTheme.glacialBlue)
                    }
                    if entry.kind == .text {
                        Text(entry.textContent ?? "")
                            .font(.system(size: 12.5))
                            .foregroundStyle(.primary)
                            .lineLimit(2)
                    } else {
                        Text("图片 · \(ByteCountFormatter.string(fromByteCount: entry.byteSize, countStyle: .file))")
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(.primary)
                    }
                }
                HStack(spacing: 6) {
                    Text(AirTheme.compactTimestamp(entry.createdAt))
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                    if entry.kind == .text, let txt = entry.textContent {
                        Text("\(txt.count) 字")
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.secondary.opacity(0.8))
                    }
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 7)
        .background(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(rowBackground(isSelected: isSelected))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .strokeBorder(
                    isSelected ? AirTheme.glacialBlue.opacity(scheme == .dark ? 0.55 : 0.42) : Color.primary.opacity(hovered ? 0.12 : 0.05),
                    lineWidth: isSelected ? 1 : 0.75
                )
        )
        .contentShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
        .onHover { hovered = $0 }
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
                Label("粘贴到光标处（双击）", systemImage: "doc.on.clipboard")
            }
            Button {
                model.copyEntry(entry)
            } label: {
                Label("复制", systemImage: "doc.on.doc")
            }

            Divider()

            if entry.kind == .text, let text = entry.textContent {
                Button {
                    model.editingEntry = entry
                } label: {
                    Label("编辑文本…", systemImage: "pencil")
                }
                Button {
                    model.copyCollapsedLine(text)
                } label: {
                    Label("合并断行成一行并复制", systemImage: "text.line.first.and.arrowtriangle.forward")
                }
                if ClipboardTextTransform.prettyPrintedJSON(text) != nil {
                    Button {
                        model.copyPrettyJSON(text)
                    } label: {
                        Label("格式化 JSON 并复制", systemImage: "curlybraces")
                    }
                }
                if let url = ClipboardTextTransform.detectedWebURL(text) {
                    Button {
                        NSWorkspace.shared.open(url)
                    } label: {
                        Label("在浏览器打开链接", systemImage: "safari")
                    }
                }
                Button {
                    model.stashEntry(entry)
                } label: {
                    Label("收藏到晾衣架", systemImage: "tray.and.arrow.down")
                }
            } else if entry.kind == .image {
                Button {
                    if let img = model.loadCGImage(for: entry) {
                        model.onPinImage?(img, 2.0)
                    }
                } label: {
                    Label("置顶为贴图", systemImage: "pin")
                }
                Button {
                    if let img = model.loadCGImage(for: entry) {
                        model.onOpenEditor?(img, 2.0, "剪贴板")
                    }
                } label: {
                    Label("在图片编辑器中打开", systemImage: "slider.horizontal.3")
                }
                Button {
                    if let img = model.loadCGImage(for: entry) {
                        model.onRecognizeImage?(img)
                    }
                } label: {
                    Label("识别文字 / 二维码", systemImage: "text.viewfinder")
                }
            }

            Divider()

            Button {
                model.togglePinEntry(entry)
            } label: {
                Label(entry.isPinned ? "取消置顶" : "置顶常用条目（永不过期）", systemImage: entry.isPinned ? "pin.slash" : "pin.fill")
            }

            Button(role: .destructive) {
                model.deleteEntry(entry)
            } label: {
                Label("删除", systemImage: "trash")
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
            Text("编辑剪贴板文本").font(.headline)
            TextEditor(text: $text)
                .font(.body)
                .frame(minHeight: 160)
                .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(Color.primary.opacity(0.14)))
            HStack {
                Text("\(text.count) 字符")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                Spacer()
                Button("取消", action: onCancel)
                Button("保存修改") { onSave(text) }
                    .buttonStyle(.borderedProminent)
                    .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(16)
        .frame(width: 400, height: 260)
    }
}
