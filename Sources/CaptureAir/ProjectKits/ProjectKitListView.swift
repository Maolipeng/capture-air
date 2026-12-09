import CaptureAirCore
import SwiftUI

struct ProjectKitListView: View {
    let vm: LibraryViewModel
    @Bindable var state: ProjectKitWorkbenchState
    let kits: [ProjectKit]
    let selectedID: UUID?
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(L10n.t("全部物料集", "All Kits"))
                    .font(AirType.sectionTitle)
                    .foregroundStyle(.secondary)
                Spacer()
                Button {
                    state.beginCreatingKit()
                } label: {
                    Label(L10n.t("新建", "New"), systemImage: "plus")
                        .font(.system(size: 12, weight: .semibold))
                }
                .buttonStyle(.borderedProminent)
                .tint(AirTheme.glacialBlue)
                .controlSize(.small)
                .popover(isPresented: $state.showNewKitPopover, arrowEdge: .bottom) {
                    VStack(alignment: .leading, spacing: 10) {
                        Text(L10n.t("新建项目物料集", "New Project Kit"))
                            .font(AirType.panelTitle)
                        TextField(L10n.t("项目名（如：登录页改版）", "Project name (e.g. Login Redesign)"), text: $state.newKitName)
                            .textFieldStyle(.roundedBorder)
                            .frame(width: 240)
                            .onSubmit { state.createKit(in: vm) }
                        HStack {
                            Spacer()
                            Button(L10n.t("取消", "Cancel")) { state.showNewKitPopover = false }
                                .controlSize(.small)
                            Button(L10n.t("创建并开始采集", "Create & Collect")) { state.createKit(in: vm) }
                                .buttonStyle(.borderedProminent)
                                .tint(AirTheme.glacialBlue)
                                .controlSize(.small)
                                .disabled(state.newKitName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        }
                    }
                    .padding(14)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)

            Divider()

            if kits.isEmpty {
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
                        ForEach(kits) { kit in
                            kitRow(kit)
                        }
                    }
                    .padding(8)
                }
            }

            Divider()

            HStack {
                Toggle(L10n.t("显示已归档", "Show Archived"), isOn: $state.showArchived)
                    .toggleStyle(.checkbox)
                    .font(AirType.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Text(L10n.t("\(kits.count) 个", "\(kits.count) \(kits.count == 1 ? "kit" : "kits")"))
                    .font(AirType.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
        }
    }

    private func kitRow(_ kit: ProjectKit) -> some View {
        let isSelected = selectedID == kit.id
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
}
