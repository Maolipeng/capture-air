import AppKit
import CaptureAirCore
import QuickLook
import SwiftUI
import UniformTypeIdentifiers

struct LibraryHistoryView: View {
    @Bindable var vm: LibraryViewModel
    @Environment(\.colorScheme) private var scheme
    @State private var previewURL: URL?
    @FocusState private var focusedID: UUID?
    @State private var selectionAnchor: UUID?
    @State private var requestedFocus: UUID?
    @State private var availableWidth: CGFloat = 640

    private let gridSpacing: CGFloat = 16
    private let minimumCardWidth: CGFloat = 224

    private var columnCount: Int {
        let contentWidth = max(0, availableWidth - gridSpacing * 2)
        return max(1, Int((contentWidth + gridSpacing) / (minimumCardWidth + gridSpacing)))
    }

    var body: some View {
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

            if vm.canUndoHistoryDeletion {
                HStack(spacing: 8) {
                    Label(L10n.t("已移出历史", "Removed from History"), systemImage: "trash")
                        .font(AirType.captionMedium)
                    Spacer()
                    Button(L10n.t("撤销删除", "Undo Removal")) { vm.undoHistoryDeletion() }
                        .controlSize(.small)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 7)
                .airGlassBar()
            }

            if vm.assets.isEmpty && (vm.isLoading || vm.readError != nil) {
                Spacer()
            } else if vm.assets.isEmpty && (!vm.searchText.isEmpty || vm.kindFilter != nil) {
                ContentUnavailableView(L10n.t("没有符合条件的截图", "No Matching Captures"), systemImage: "magnifyingglass")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if vm.assets.isEmpty {
                ContentUnavailableView(
                    L10n.t("暂无历史记录", "No History Yet"),
                    systemImage: "photo.on.rectangle.angled",
                    description: Text(vm.preferences.historyEnabled
                        ? L10n.t("完成复制、保存或置顶截图后将自动出现在这里。", "Screenshots appear here automatically after copying, saving, or pinning.")
                        : L10n.t("启用上方开关后，截图成品将按 30 天 / 1 GB 上限本地留存。", "Turn on Auto-Save above to keep captures locally (up to 30 days / 1 GB)."))
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                historyGrid

                let selected = vm.assets.filter { vm.selectedAssetIDs.contains($0.id) }
                if selected.count > 1 {
                    Divider()
                    batchBar(selected)
                }
            }
        }
        .quickLookPreview($previewURL)
        .onChange(of: vm.assets.map(\.id)) { _, ids in
            if let selectionAnchor, !ids.contains(selectionAnchor) { self.selectionAnchor = nil }
            if let requestedFocus, !ids.contains(requestedFocus) { self.requestedFocus = nil }
        }
    }

    private var historyGrid: some View {
        ScrollViewReader { proxy in
            ScrollView {
                let columns = Array(repeating: GridItem(.flexible(maximum: 280), spacing: gridSpacing), count: columnCount)
                LazyVGrid(columns: columns, spacing: gridSpacing) {
                    ForEach(vm.assets) { asset in
                        HistoryAssetCard(
                            vm: vm, asset: asset, focusedID: $focusedID, needsFocus: requestedFocus == asset.id,
                            onSelect: { select(asset.id, shift: $0.contains(.shift), command: $0.contains(.command)) },
                            onClearSelection: clearSelection,
                            onFocusReady: {
                                guard requestedFocus == asset.id else { return }
                                focusedID = asset.id
                                requestedFocus = nil
                            },
                            onArrow: { press in move(from: asset.id, press: press, proxy: proxy) },
                            onPreview: { previewURL = vm.store.assetURL(for: asset) }
                        )
                        .id(asset.id)
                    }
                }
                .padding(gridSpacing)
                if vm.hasMoreHistory {
                    Button(L10n.t("加载更多", "Load More")) { vm.loadMoreHistory() }
                        .disabled(vm.isLoading)
                        .padding(.bottom, 16)
                }
            }
            .onGeometryChange(for: CGFloat.self, of: { $0.size.width }) { availableWidth = $0 }
        }
    }

    private func move(from id: UUID, press: KeyPress, proxy: ScrollViewProxy) -> KeyPress.Result {
        guard press.modifiers.intersection([.command, .option, .control]).isEmpty else { return .ignored }
        let ids = vm.assets.map(\.id)
        guard let start = ids.firstIndex(of: requestedFocus ?? id) else { return .ignored }
        let target: Int
        switch press.key {
        case .leftArrow: target = start - 1
        case .rightArrow: target = start + 1
        case .upArrow: target = start - columnCount
        case .downArrow:
            let nextRow = (start / columnCount + 1) * columnCount
            guard nextRow < ids.count else { return .handled }
            target = min(start + columnCount, ids.count - 1)
        default: return .ignored
        }
        guard ids.indices.contains(target) else { return .handled }
        let next = ids[target]
        if press.modifiers.contains(.shift), selectionAnchor == nil { selectionAnchor = ids[start] }
        updateSelection(next, shift: press.modifiers.contains(.shift), command: false)
        requestedFocus = next
        proxy.scrollTo(next, anchor: .center)
        return .handled
    }

    private func select(_ id: UUID, shift: Bool, command: Bool) {
        requestedFocus = nil
        updateSelection(id, shift: shift, command: command)
        focusedID = id
    }

    private func updateSelection(_ id: UUID, shift: Bool, command: Bool) {
        let ids = vm.assets.map(\.id)
        if shift, let anchor = selectionAnchor ?? focusedID,
           let a = ids.firstIndex(of: anchor), let b = ids.firstIndex(of: id) {
            let range = Set(ids[min(a, b)...max(a, b)])
            vm.selectedAssetIDs = command ? vm.selectedAssetIDs.union(range) : range
            selectionAnchor = anchor
        } else if command {
            if vm.selectedAssetIDs.contains(id) {
                vm.selectedAssetIDs.remove(id)
            } else {
                vm.selectedAssetIDs.insert(id)
            }
            selectionAnchor = id
        } else {
            vm.selectedAssetIDs = [id]
            selectionAnchor = id
        }
    }

    private func clearSelection() {
        vm.selectedAssetIDs.removeAll()
        selectionAnchor = nil
    }

    private func batchBar(_ selected: [LibraryAsset]) -> some View {
        let count = selected.count
        return HStack(spacing: 8) {
            Label(L10n.t("已选 \(count) 项", "\(count) Selected"), systemImage: "checkmark.circle")
                .font(AirType.control)
                .foregroundStyle(AirTheme.glacialBlue)
            Spacer()
            Button {
                vm.stash(assets: selected)
            } label: {
                Label(L10n.t("收纳到晾衣架", "Save to Stash"), systemImage: "tray.and.arrow.down")
            }
            if count <= 4 && selected.allSatisfy({ $0.kind != .recording }) {
                AirPrimaryCTA(title: L10n.t("多图拼图", "Collage"), icon: "rectangle.split.2x2",
                              height: 28, compact: true) {
                    vm.selectedAssetIDs = Set(selected.map(\.id))
                    vm.showCollageSheet = true
                }
            }
            Button(L10n.t("取消选择", "Clear Selection"), action: clearSelection)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .airGlassBar()
    }

    private func filterPill(_ title: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 12.5, weight: active ? .semibold : .medium))
                .foregroundStyle(active ? AirTheme.glacialBlue : .secondary)
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
                .background(active ? .clear : AirTheme.trayFill(scheme), in: Capsule())
                .airSelectionLens(active: active, in: Capsule(), scheme: scheme, fallback: AirTheme.trayFill(scheme))
        }
        .buttonStyle(AirPressButtonStyle())
        .accessibilityAddTraits(active ? .isSelected : [])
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
    @FocusState.Binding var focusedID: UUID?
    let needsFocus: Bool
    let onSelect: (NSEvent.ModifierFlags) -> Void
    let onClearSelection: () -> Void
    let onFocusReady: () -> Void
    let onArrow: (KeyPress) -> KeyPress.Result
    let onPreview: () -> Void
    @State private var hovered = false
    private var focused: Bool { focusedID == asset.id }
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let selected = vm.selectedAssetIDs.contains(asset.id)
        VStack(alignment: .leading, spacing: 8) {
            ZStack {
                Button(action: selectCard) {
                    LibraryThumbnail(id: asset.id, placeholder: asset.kind == .recording ? "film" : "photo") {
                        await vm.loadThumbnail(for: asset)
                    }
                    .frame(maxWidth: .infinity)
                    .frame(height: 142)
                    .clipped()
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .focusable()
                .focused($focusedID, equals: asset.id)
                .accessibilityLabel(asset.title)
                .accessibilityAddTraits(selected ? .isSelected : [])
                .onKeyPress(.space) { onPreview(); return .handled }
                .onKeyPress(.return) { openAsset(); return .handled }
                .onKeyPress(keys: [.leftArrow, .rightArrow, .upArrow, .downArrow],
                            phases: [.down, .repeat], action: onArrow)
                .onKeyPress(.escape) {
                    guard !vm.selectedAssetIDs.isEmpty else { return .ignored }
                    onClearSelection()
                    return .handled
                }

                VStack {
                    HStack {
                        if selected || hovered || focused {
                            Button { onSelect(.command) } label: {
                                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                                    .font(.system(size: 18))
                                    .symbolRenderingMode(.palette)
                                    .foregroundStyle(.white, selected ? AirTheme.controlTint : .black.opacity(0.48))
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(selected ? L10n.t("取消选择", "Deselect") : L10n.t("加入选择", "Add to Selection"))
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
                            .allowsHitTesting(false)
                        }
                        Text(asset.kind.title)
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2.5)
                            .background(Color.black.opacity(0.55), in: Capsule())
                            .allowsHitTesting(false)
                    }
                    Spacer()

                    if hovered || focused {
                        HStack(spacing: 4) {
                            overlayIcon("eye", help: L10n.t("空格预览", "Preview (Space)"), action: onPreview)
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
                        .airGlassSurface(in: RoundedRectangle(cornerRadius: 8, style: .continuous), variant: .regular, interactive: false, includeBehindWindowBacking: false, shadowRadius: 6, shadowY: 2)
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
            .contentShape(Rectangle())
            .onTapGesture(perform: selectCard)
        }
        .padding(10)
        .airWorkspaceCard()
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(
                    selected || focused ? AirTheme.glacialBlue : (hovered ? Color.primary.opacity(0.20) : .clear),
                    lineWidth: focused ? 2.25 : (selected ? 1.5 : 1)
                )
                .allowsHitTesting(false)
        )
        .scaleEffect(hovered && !reduceMotion ? 1.008 : 1.0)
        .onHover { flag in
            withAnimation(reduceMotion ? nil : AirTheme.quickSpring) { hovered = flag }
        }
        .onChange(of: needsFocus, initial: true) { _, pending in
            if pending { DispatchQueue.main.async { onFocusReady() } }
        }
        .contextMenu {
            Button(L10n.t("预览", "Preview"), action: onPreview)
            Divider()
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
            Button(L10n.t("存证当前文件", "Archive Current File as Evidence")) { vm.archiveAssetAsEvidence(asset) }
            Button(L10n.t("收纳到晾衣架", "Save to Stash")) { vm.stash(asset: asset) }
            Button(L10n.t("删除", "Delete"), role: .destructive) { vm.deleteAsset(asset) }
        }
    }

    private func selectCard() {
        onSelect(NSApp.currentEvent?.modifierFlags ?? NSEvent.modifierFlags)
    }

    private func openAsset() {
        if asset.kind == .recording {
            NSWorkspace.shared.open(vm.store.assetURL(for: asset))
        } else {
            vm.openAssetInEditor(asset)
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
