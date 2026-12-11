import AppKit
import CaptureAirCore
import SwiftUI

struct LibraryRootView: View {
    @Bindable var vm: LibraryViewModel
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var tabSelection

    var body: some View {
        HSplitView {
            sidebar
                .frame(minWidth: 204, idealWidth: 218, maxWidth: 250, maxHeight: .infinity)
                .airGlassBar(fallback: .regularMaterial)

            VStack(spacing: 0) {
                if vm.activeTab != .evidence {
                    topBar
                    Divider()
                }
                switch vm.activeTab {
                case .projectKits: ProjectKitWorkbenchView(vm: vm)
                case .history: LibraryHistoryView(vm: vm)
                case .clipboard: LibraryClipboardView(vm: vm)
                case .stash: LibraryStashView(vm: vm)
                case .evidence: EvidenceLibraryView(model: vm.evidence)
                }
            }
            .frame(minWidth: 640, maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(Color(nsColor: AirTheme.workspaceBackground))
        }
        .frame(minWidth: 860, maxWidth: .infinity, minHeight: 560, maxHeight: .infinity)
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
        case .evidence: vm.evidence.records.count
        }
        return Button {
            withAnimation(reduceMotion ? nil : AirTheme.quickSpring) {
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
            .airSelectionLens(
                active: active, in: RoundedRectangle(cornerRadius: 8, style: .continuous),
                scheme: scheme, fallback: AirTheme.glacialBlue.opacity(0.14), namespace: tabSelection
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
        .airGlassBar(fallback: .bar)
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
