import AppKit
import CaptureAirCore
import SwiftUI
import UniformTypeIdentifiers

struct ProjectKitWorkbenchView: View {
    @Bindable var vm: LibraryViewModel
    @Environment(\.colorScheme) private var scheme

    @State private var showArchived = false
    @State private var newKitName = ""
    @State private var showNewKitPopover = false
    @State private var renameDraft = ""
    @State private var customTemplateDraft = ""
    @State private var exportLayout: ProjectKitExportLayout = .flat
    @State private var includeMarkdown = true
    @State private var draggedItemID: UUID?
    @State private var dropTargetItemID: UUID?
    @State private var isFileDropTargeted = false

    private var visibleKits: [ProjectKit] {
        let base = showArchived ? vm.projectKits : vm.projectKits.filter { !$0.isArchived }
        let q = vm.searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return base }
        return base.filter { $0.name.lowercased().contains(q) }
    }

    private var selectedKit: ProjectKit? {
        if let id = vm.selectedProjectKitID, let match = vm.projectKits.first(where: { $0.id == id }) {
            return match
        }
        return visibleKits.first
    }

    var body: some View {
        HSplitView {
            kitListColumn
                .frame(minWidth: 224, idealWidth: 244, maxWidth: 280)
                .background(Color.primary.opacity(scheme == .dark ? 0.03 : 0.018))

            detailColumn
                .frame(minWidth: 500, maxWidth: .infinity, maxHeight: .infinity)
        }
        .onAppear {
            syncSelectedKitDrafts()
        }
        .onChange(of: vm.selectedProjectKitID) { _, _ in
            syncSelectedKitDrafts()
        }
    }

    // MARK: - Left Column: Kit List

    private var kitListColumn: some View {
        VStack(spacing: 0) {
            HStack {
                Text(L10n.t("全部物料集", "All Kits"))
                    .font(AirType.sectionTitle)
                    .foregroundStyle(.secondary)
                Spacer()
                Button {
                    let df = DateFormatter()
                    df.dateFormat = "MMdd"
                    newKitName = L10n.t("项目物料-\(df.string(from: .now))", "ProjectKit-\(df.string(from: .now))")
                    showNewKitPopover = true
                } label: {
                    Label(L10n.t("新建", "New"), systemImage: "plus")
                        .font(.system(size: 12, weight: .semibold))
                }
                .buttonStyle(.borderedProminent)
                .tint(AirTheme.glacialBlue)
                .controlSize(.small)
                .popover(isPresented: $showNewKitPopover, arrowEdge: .bottom) {
                    VStack(alignment: .leading, spacing: 10) {
                        Text(L10n.t("新建项目物料集", "New Project Kit"))
                            .font(AirType.panelTitle)
                        TextField(L10n.t("项目名（如：登录页改版）", "Project name (e.g. Login Redesign)"), text: $newKitName)
                            .textFieldStyle(.roundedBorder)
                            .frame(width: 240)
                            .onSubmit { createKitFromPopover() }
                        HStack {
                            Spacer()
                            Button(L10n.t("取消", "Cancel")) { showNewKitPopover = false }
                                .controlSize(.small)
                            Button(L10n.t("创建并开始采集", "Create & Collect")) { createKitFromPopover() }
                                .buttonStyle(.borderedProminent)
                                .tint(AirTheme.glacialBlue)
                                .controlSize(.small)
                                .disabled(newKitName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        }
                    }
                    .padding(14)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)

            Divider()

            if visibleKits.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: "shippingbox")
                        .font(.system(size: 30))
                        .foregroundStyle(.secondary.opacity(0.6))
                    Text(L10n.t("还没有项目物料集", "No Project Kits Yet"))
                        .font(AirType.rowTitle)
                    Text(L10n.t("点击上方「新建」开启采集，后续所有截图、标注成品、长截图与录屏会自动按序归集。", "Click \"New\" above to start collecting. Screenshots, edits, scrolling captures, and recordings will be organized automatically."))
                        .font(AirType.caption)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
                .padding(20)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 6) {
                        ForEach(visibleKits) { kit in
                            kitRow(kit)
                        }
                    }
                    .padding(8)
                }
            }

            Divider()

            HStack {
                Toggle(L10n.t("显示已归档", "Show Archived"), isOn: $showArchived)
                    .toggleStyle(.checkbox)
                    .font(AirType.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Text(L10n.t("\(visibleKits.count) 个", "\(visibleKits.count) \(visibleKits.count == 1 ? "kit" : "kits")"))
                    .font(AirType.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
        }
    }

    private func kitRow(_ kit: ProjectKit) -> some View {
        let isSelected = selectedKit?.id == kit.id
        let isCollecting = vm.isProjectKitActive(kit.id)
        return Button {
            vm.selectProjectKit(kit.id)
        } label: {
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 6) {
                    if isCollecting {
                        AirLiveDot(color: .green, size: 7, pulsing: true)
                    } else {
                        Image(systemName: kit.isArchived ? "archivebox" : "folder.fill")
                            .font(.system(size: 12))
                            .foregroundStyle(isSelected ? AirTheme.glacialBlue : .secondary)
                    }
                    Text(kit.name)
                        .font(.system(size: 13.5, weight: isSelected ? .semibold : .medium))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Spacer()
                    if isCollecting {
                        Text(L10n.t("采集中", "Live"))
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(.green)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1.5)
                            .background(Color.green.opacity(scheme == .dark ? 0.22 : 0.14), in: Capsule())
                    }
                }
                HStack(spacing: 6) {
                    Text(L10n.t("\(kit.itemCount) 项 · \(vm.formatBytes(kit.totalBytes))", "\(kit.itemCount) \(kit.itemCount == 1 ? "item" : "items") · \(vm.formatBytes(kit.totalBytes))"))
                    Spacer()
                    Text(AirTheme.compactTimestamp(kit.updatedAt))
                }
                .font(AirType.caption.monospacedDigit())
                .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(
                isSelected ? AirTheme.glacialBlue.opacity(scheme == .dark ? 0.20 : 0.12) : Color.clear,
                in: RoundedRectangle(cornerRadius: 9, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .strokeBorder(isSelected ? AirTheme.glacialBlue.opacity(0.42) : Color.clear, lineWidth: 1)
            )
            .contentShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
        }
        .buttonStyle(.plain)
        .contextMenu {
            if isCollecting {
                Button(L10n.t("暂停 / 结束采集", "Pause Collection")) { vm.setActiveProjectKit(nil) }
            } else if !kit.isArchived {
                Button(L10n.t("设为当前采集物料集", "Set as Active Kit")) { vm.setActiveProjectKit(kit.id) }
            }
            Divider()
            Button(kit.isArchived ? L10n.t("取消归档", "Unarchive") : L10n.t("归档物料集", "Archive Kit")) {
                vm.setProjectKitArchived(kit.id, archived: !kit.isArchived)
            }
            Button(L10n.t("删除物料集", "Delete Kit"), role: .destructive) {
                vm.deleteProjectKit(kit.id)
            }
        }
    }

    // MARK: - Right Column: Active Kit Workspace

    @ViewBuilder
    private var detailColumn: some View {
        if let kit = selectedKit {
            VStack(spacing: 0) {
                kitHeader(kit)
                Divider()
                kitItemsBody(kit)
            }
            .onDrop(of: [.fileURL], isTargeted: $isFileDropTargeted) { providers in
                handleDroppedFiles(providers, into: kit.id)
            }
            .overlay {
                if isFileDropTargeted {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(AirTheme.glacialBlue, style: StrokeStyle(lineWidth: 2, dash: [6, 4]))
                        .background(AirTheme.glacialBlue.opacity(0.08), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .padding(10)
                        .allowsHitTesting(false)
                }
            }
        } else {
            VStack(spacing: 14) {
                Image(systemName: "shippingbox.fill")
                    .font(.system(size: 40))
                    .foregroundStyle(AirTheme.glacialBlue.opacity(0.65))
                Text(L10n.t("开启一个项目物料集，自动整理全部截图与录屏", "Start a Project Kit to auto-organize captures"))
                    .font(AirType.windowTitle)
                Text(L10n.t("连续截图、标注美化成品、滚动长截图、MP4 录屏与 GIF 将自动归集、顺序编号，并支持一键导出整洁文件夹、ZIP 或图文 Markdown 清单。", "Screenshots, annotated exports, scrolling captures, MP4 recordings, and GIFs are collected and numbered in order — ready to export as a folder, ZIP, or Markdown manifest."))
                    .font(AirType.body)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 420)
                AirPrimaryCTA(title: L10n.t("新建并开始采集", "New Project Kit"), icon: "plus.circle.fill", height: 34) {
                    let df = DateFormatter()
                    df.dateFormat = "MMdd"
                    newKitName = L10n.t("项目物料-\(df.string(from: .now))", "ProjectKit-\(df.string(from: .now))")
                    showNewKitPopover = true
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(24)
        }
    }

    private func kitHeader(_ kit: ProjectKit) -> some View {
        let isCollecting = vm.isProjectKitActive(kit.id)
        return VStack(alignment: .leading, spacing: 11) {
            HStack(spacing: 10) {
                TextField(L10n.t("项目名称", "Project Name"), text: $renameDraft)
                    .textFieldStyle(.plain)
                    .font(.system(size: 17, weight: .semibold))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(AirTheme.trayFill(scheme), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                    .onSubmit {
                        vm.renameProjectKit(kit.id, to: renameDraft)
                    }

                Button {
                    vm.setActiveProjectKit(isCollecting ? nil : kit.id)
                } label: {
                    HStack(spacing: 6) {
                        AirLiveDot(color: isCollecting ? .green : .secondary, size: 7, pulsing: isCollecting)
                        Text(isCollecting ? L10n.t("采集中 · 点击暂停", "Collecting · Pause") : L10n.t("开始自动采集", "Auto-Collect"))
                            .font(.system(size: 12.5, weight: .semibold))
                    }
                    .foregroundStyle(isCollecting ? .green : AirTheme.floatingInk(scheme))
                    .padding(.horizontal, 11)
                    .frame(height: 30)
                    .background(
                        isCollecting ? Color.green.opacity(scheme == .dark ? 0.22 : 0.14) : AirTheme.trayFill(scheme),
                        in: Capsule()
                    )
                    .overlay(
                        Capsule().strokeBorder(isCollecting ? Color.green.opacity(0.45) : Color.primary.opacity(0.14), lineWidth: 1)
                    )
                }
                .buttonStyle(AirPressButtonStyle())
                .disabled(kit.isArchived)
            }

            // Smart naming configuration & live preview
            HStack(spacing: 10) {
                Text(L10n.t("命名规则", "Naming"))
                    .font(AirType.captionMedium)
                    .foregroundStyle(.secondary)
                Picker(L10n.t("命名规则", "Naming"), selection: Binding(
                    get: { kit.namingPreset },
                    set: { next in
                        vm.updateProjectKitNaming(kit.id, preset: next, customTemplate: customTemplateDraft)
                    }
                )) {
                    ForEach(ProjectKitNamingPreset.allCases) { preset in
                        Text(preset.title).tag(preset)
                    }
                }
                .labelsHidden()
                .frame(width: 174)

                if kit.namingPreset == .custom {
                    TextField("{index}_{project}_{label}", text: $customTemplateDraft)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 12, design: .monospaced))
                        .frame(width: 200)
                        .onSubmit {
                            vm.updateProjectKitNaming(kit.id, preset: .custom, customTemplate: customTemplateDraft)
                        }
                }

                Spacer()

                let sampleName = sampleFilenamePreview(for: kit)
                Text(L10n.t("预览：\(sampleName)", "Preview: \(sampleName)"))
                    .font(.system(size: 11.5, weight: .medium, design: .monospaced))
                    .foregroundStyle(AirTheme.glacialBlue)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(AirTheme.glacialBlue.opacity(scheme == .dark ? 0.16 : 0.10), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            }

            // Export & import toolbar
            HStack(spacing: 8) {
                Picker(L10n.t("目录结构", "Folder Layout"), selection: $exportLayout) {
                    ForEach(ProjectKitExportLayout.allCases) { layout in
                        Text(layout.title).tag(layout)
                    }
                }
                .labelsHidden()
                .frame(width: 166)

                Toggle(L10n.t("附带 Markdown 清单", "Include Markdown"), isOn: $includeMarkdown)
                    .toggleStyle(.checkbox)
                    .font(AirType.caption)

                Spacer()

                Button {
                    vm.importFilesIntoProjectKit(kit.id)
                } label: {
                    Label(L10n.t("导入文件", "Import"), systemImage: "plus.rectangle.on.folder")
                }
                .controlSize(.small)

                let imageIDs = vm.selectedKitItems.filter { $0.asset.kind != .recording && $0.isImageOrGIF }.prefix(4).map(\.asset.id)
                if imageIDs.count >= 2 {
                    Button {
                        vm.selectedAssetIDs = Set(imageIDs)
                        vm.showCollageSheet = true
                    } label: {
                        Label(L10n.t("拼图", "Collage"), systemImage: "rectangle.split.2x2")
                    }
                    .controlSize(.small)
                    .help(L10n.t("用当前物料集前 \(imageIDs.count) 张图一键生成对比拼图", "Create a collage from the first \(imageIDs.count) images in this kit"))
                }

                Button {
                    vm.exportProjectKitFolder(kit, layout: exportLayout, includeMarkdown: includeMarkdown)
                } label: {
                    Label(L10n.t("导出文件夹", "Folder"), systemImage: "folder")
                }
                .controlSize(.small)
                .help(L10n.t("导出项目物料文件夹", "Export Project Kit to Folder"))
                .disabled(vm.selectedKitItems.isEmpty)

                AirPrimaryCTA(title: L10n.t("打包 ZIP", "ZIP"), icon: "archivebox.fill", height: 28, compact: true) {
                    vm.exportProjectKitZip(kit, layout: exportLayout, includeMarkdown: includeMarkdown)
                }
                .help(L10n.t("打包导出项目物料 ZIP", "Export Project Kit as ZIP"))
                .disabled(vm.selectedKitItems.isEmpty)
                .opacity(vm.selectedKitItems.isEmpty ? 0.45 : 1)
            }
        }
        .padding(14)
        .background(Color.primary.opacity(scheme == .dark ? 0.03 : 0.02))
    }

    private func kitItemsBody(_ kit: ProjectKit) -> some View {
        Group {
            if vm.selectedKitItems.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: "tray.and.arrow.down")
                        .font(.system(size: 32))
                        .foregroundStyle(.secondary.opacity(0.6))
                    Text(L10n.t("物料集「\(kit.name)」暂为空", "\"\(kit.name)\" is Empty"))
                        .font(AirType.panelTitle)
                    Text(vm.isProjectKitActive(kit.id)
                         ? L10n.t("现在直接按 ⌥⇧A 截图、标注、长截图或录屏，成品会自动按序归入这里；也可直接把 Finder 文件拖进来。", "Press ⌥⇧A to capture, annotate, scroll-capture, or record — exports are added here in order. You can also drop Finder files here.")
                         : L10n.t("点击上方「开始自动采集」后直接截图/录屏，或者把本地文件拖进此区域。", "Click \"Auto-Collect\" above to capture directly into this kit, or drop local files here."))
                        .font(AirType.caption)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 400)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(24)
            } else {
                ScrollView {
                    LazyVStack(spacing: 8) {
                        ForEach(Array(vm.selectedKitItems.enumerated()), id: \.element.id) { index, item in
                            ProjectKitItemRow(
                                vm: vm,
                                kit: kit,
                                item: item,
                                position: index + 1,
                                totalCount: vm.selectedKitItems.count,
                                isDropTargeted: dropTargetItemID == item.id && draggedItemID != item.id,
                                onMoveUp: index > 0 ? { vm.moveProjectKitItem(in: kit.id, from: index, to: index - 1) } : nil,
                                onMoveDown: index + 1 < vm.selectedKitItems.count ? { vm.moveProjectKitItem(in: kit.id, from: index, to: index + 1) } : nil
                            )
                            .onDrag {
                                draggedItemID = item.id
                                return NSItemProvider(object: item.id.uuidString as NSString)
                            }
                            .onDrop(
                                of: [.plainText],
                                delegate: KitItemReorderDropDelegate(
                                    targetItemID: item.id,
                                    draggedItemID: $draggedItemID,
                                    dropTargetItemID: $dropTargetItemID,
                                    onMove: { fromID, toID in
                                        vm.moveProjectKitItem(in: kit.id, draggedID: fromID, targetID: toID)
                                    }
                                )
                            )
                        }
                    }
                    .padding(14)
                }
            }
        }
    }

    private func createKitFromPopover() {
        let name = newKitName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        vm.createAndActivateProjectKit(name: name)
        showNewKitPopover = false
    }

    private func syncSelectedKitDrafts() {
        if let kit = selectedKit {
            renameDraft = kit.name
            customTemplateDraft = kit.customTemplate
            if vm.selectedProjectKitID != kit.id {
                vm.selectProjectKit(kit.id)
            }
        }
    }

    private func sampleFilenamePreview(for kit: ProjectKit) -> String {
        if let first = vm.selectedKitItems.first {
            return ProjectKitExporter.formatFilename(kit: kit, item: first, position: 1, totalCount: vm.selectedKitItems.count)
        }
        let dummyAsset = LibraryAsset(kind: .screenshot, title: L10n.t("示例", "Sample"), fileName: "sample.png", width: 1200, height: 800, byteSize: 0, sourceApp: "Safari")
        let dummyItem = ProjectKitItem(kitID: kit.id, assetID: dummyAsset.id, sortOrder: 1, label: L10n.t("首页导航", "Navbar"), asset: dummyAsset)
        return ProjectKitExporter.formatFilename(kit: kit, item: dummyItem, position: 1)
    }

    private func handleDroppedFiles(_ providers: [NSItemProvider], into kitID: UUID) -> Bool {
        var accepted = false
        for provider in providers where provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
            accepted = true
            provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { data, _ in
                let url: URL?
                if let d = data as? Data {
                    url = URL(dataRepresentation: d, relativeTo: nil)
                } else {
                    url = data as? URL
                }
                guard let url else { return }
                Task { @MainActor in
                    vm.importExternalURLs([url], into: kitID)
                }
            }
        }
        return accepted
    }
}

private struct ProjectKitItemRow: View {
    @Bindable var vm: LibraryViewModel
    let kit: ProjectKit
    let item: ProjectKitItem
    let position: Int
    let totalCount: Int
    let isDropTargeted: Bool
    let onMoveUp: (() -> Void)?
    let onMoveDown: (() -> Void)?

    @Environment(\.colorScheme) private var scheme
    @State private var labelDraft: String
    @State private var noteDraft: String
    @State private var hovered = false

    init(
        vm: LibraryViewModel,
        kit: ProjectKit,
        item: ProjectKitItem,
        position: Int,
        totalCount: Int,
        isDropTargeted: Bool,
        onMoveUp: (() -> Void)?,
        onMoveDown: (() -> Void)?
    ) {
        self.vm = vm
        self.kit = kit
        self.item = item
        self.position = position
        self.totalCount = totalCount
        self.isDropTargeted = isDropTargeted
        self.onMoveUp = onMoveUp
        self.onMoveDown = onMoveDown
        _labelDraft = State(initialValue: item.label)
        _noteDraft = State(initialValue: item.note)
    }

    private var liveFilename: String {
        var previewItem = item
        previewItem.label = labelDraft
        return ProjectKitExporter.formatFilename(kit: kit, item: previewItem, position: position, totalCount: totalCount)
    }

    var body: some View {
        HStack(spacing: 12) {
            // Drag handle + sequential index badge
            VStack(spacing: 4) {
                Text(String(format: "%02d", position))
                    .font(.system(size: 13, weight: .bold, design: .rounded).monospacedDigit())
                    .foregroundStyle(AirTheme.selectedPillInk(scheme))
                    .frame(width: 28, height: 24)
                    .background(AirTheme.selectedPillFill(scheme), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                Image(systemName: "line.3.horizontal")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.secondary.opacity(0.65))
            }
            .frame(width: 30)

            // Thumbnail
            ZStack(alignment: .bottomTrailing) {
                if let nsImg = vm.loadThumbnail(for: item.asset) {
                    Image(nsImage: nsImg)
                        .resizable()
                        .scaledToFill()
                } else {
                    Rectangle()
                        .fill(Color.primary.opacity(0.06))
                        .overlay {
                            Image(systemName: item.isVideo ? "video.fill" : "doc.fill")
                                .font(.title3)
                                .foregroundStyle(.secondary)
                        }
                }
                if item.isVideo {
                    Text(MediaExporter.formatShortTime(item.asset.durationSeconds))
                        .font(.system(size: 9.5, weight: .semibold).monospacedDigit())
                        .foregroundStyle(.white)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1.5)
                        .background(Color.black.opacity(0.68), in: Capsule())
                        .padding(4)
                }
            }
            .frame(width: 90, height: 62)
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.8))

            // Naming + editable label & note
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 6) {
                    Text(liveFilename)
                        .font(.system(size: 12.5, weight: .semibold, design: .monospaced))
                        .foregroundStyle(AirTheme.glacialBlue)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer()
                    Text("\(item.asset.kind.title) · \(vm.formatBytes(item.asset.byteSize))")
                        .font(AirType.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }

                HStack(spacing: 8) {
                    TextField(L10n.t("备注简称（影响导出文件名，如：首页导航）", "Short label (used in filename, e.g. Navbar)"), text: $labelDraft)
                        .textFieldStyle(.plain)
                        .font(.system(size: 12.5))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 4)
                        .background(AirTheme.trayFill(scheme), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                        .onSubmit { commitEdits() }

                    TextField(L10n.t("说明（写入 Markdown 清单，可选）", "Note (included in Markdown manifest, optional)"), text: $noteDraft)
                        .textFieldStyle(.plain)
                        .font(.system(size: 12))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 4)
                        .background(AirTheme.trayFill(scheme), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                        .onSubmit { commitEdits() }

                    if labelDraft != item.label || noteDraft != item.note {
                        Button(L10n.t("保存", "Save")) { commitEdits() }
                            .buttonStyle(.borderedProminent)
                            .tint(AirTheme.glacialBlue)
                            .controlSize(.mini)
                    }
                }
            }

            // Reorder & item actions
            HStack(spacing: 4) {
                VStack(spacing: 2) {
                    AirIconButton(icon: "chevron.up", title: L10n.t("上移一位", "Move Up"), isDisabled: onMoveUp == nil, size: CGSize(width: 24, height: 22), iconSize: 10.5) {
                        onMoveUp?()
                    }
                    AirIconButton(icon: "chevron.down", title: L10n.t("下移一位", "Move Down"), isDisabled: onMoveDown == nil, size: CGSize(width: 24, height: 22), iconSize: 10.5) {
                        onMoveDown?()
                    }
                }

                if item.isVideo {
                    AirIconButton(icon: "play.fill", title: L10n.t("播放视频", "Play Video"), size: CGSize(width: 28, height: 28), iconSize: 12.5) {
                        NSWorkspace.shared.open(vm.store.assetURL(for: item.asset))
                    }
                } else if item.isImageOrGIF {
                    AirIconButton(icon: "slider.horizontal.3", title: L10n.t("在编辑器中标注", "Open in Editor"), size: CGSize(width: 28, height: 28), iconSize: 12.5) {
                        if let img = vm.loadImage(for: item.asset) {
                            vm.onOpenEditor?(img, 2.0, item.asset.sourceApp)
                        }
                    }
                }

                AirIconButton(icon: "doc.on.doc", title: L10n.t("复制文件", "Copy File"), size: CGSize(width: 28, height: 28), iconSize: 12.5) {
                    let url = vm.store.assetURL(for: item.asset)
                    let pb = NSPasteboard.general
                    pb.clearContents()
                    pb.writeObjects([url as NSURL])
                    pb.setData(Data([1]), forType: ClipboardMonitor.internalMarkerType)
                    vm.statusMessage = L10n.t("已复制「\(liveFilename)」", "Copied \"\(liveFilename)\"")
                }

                AirIconButton(icon: "trash", title: L10n.t("从物料集移除", "Remove from Kit"), size: CGSize(width: 28, height: 28), iconSize: 12.5) {
                    vm.removeProjectKitItem(item.id, from: kit.id)
                }
            }
        }
        .padding(10)
        .background(AirTheme.cardFill(scheme), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .strokeBorder(
                    isDropTargeted ? AirTheme.glacialBlue : (hovered ? Color.primary.opacity(0.18) : AirTheme.cardBorder(scheme)),
                    lineWidth: isDropTargeted ? 2 : 1
                )
        )
        .onHover { hovering in hovered = hovering }
        .onChange(of: item.label) { _, v in labelDraft = v }
        .onChange(of: item.note) { _, v in noteDraft = v }
    }

    private func commitEdits() {
        vm.updateProjectKitItem(item.id, kitID: kit.id, label: labelDraft, note: noteDraft)
    }
}

private struct KitItemReorderDropDelegate: DropDelegate {
    let targetItemID: UUID
    @Binding var draggedItemID: UUID?
    @Binding var dropTargetItemID: UUID?
    let onMove: (UUID, UUID) -> Void

    func dropEntered(info: DropInfo) {
        dropTargetItemID = targetItemID
    }

    func dropExited(info: DropInfo) {
        if dropTargetItemID == targetItemID {
            dropTargetItemID = nil
        }
    }

    func performDrop(info: DropInfo) -> Bool {
        defer {
            draggedItemID = nil
            dropTargetItemID = nil
        }
        guard let fromID = draggedItemID, fromID != targetItemID else { return false }
        onMove(fromID, targetItemID)
        return true
    }
}
