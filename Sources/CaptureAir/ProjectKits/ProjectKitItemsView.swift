import AppKit
import CaptureAirCore
import SwiftUI
import UniformTypeIdentifiers

struct ProjectKitItemsView: View {
    let vm: LibraryViewModel
    let kit: ProjectKit
    @State private var draggedItemID: UUID?
    @State private var dropTargetItemID: UUID?

    var body: some View {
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
