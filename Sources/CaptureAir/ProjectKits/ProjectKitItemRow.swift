import AppKit
import CaptureAirCore
import SwiftUI

struct ProjectKitItemRow: View {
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
                LibraryThumbnail(id: item.asset.id, placeholder: item.isVideo ? "video.fill" : "doc.fill") {
                    await vm.loadThumbnail(for: item.asset)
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
