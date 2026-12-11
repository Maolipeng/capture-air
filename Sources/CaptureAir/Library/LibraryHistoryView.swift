import AppKit
import CaptureAirCore
import SwiftUI
import UniformTypeIdentifiers

struct LibraryHistoryView: View {
    @Bindable var vm: LibraryViewModel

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

            if vm.assets.isEmpty {
                ContentUnavailableView(
                    L10n.t("暂无历史记录", "No History Yet"),
                    systemImage: "photo.on.rectangle.angled",
                    description: Text(vm.preferences.historyEnabled
                        ? L10n.t("完成复制、保存或置顶截图后将自动出现在这里。", "Screenshots appear here automatically after copying, saving, or pinning.")
                        : L10n.t("启用上方开关后，截图成品将按 30 天 / 1 GB 上限本地留存。", "Turn on Auto-Save above to keep captures locally (up to 30 days / 1 GB)."))
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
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
            Button(L10n.t("存证当前文件", "Archive Current File as Evidence")) { vm.archiveAssetAsEvidence(asset) }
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
