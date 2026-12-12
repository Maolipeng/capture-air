import AppKit
import CaptureAirCore
import Observation

struct QuickOverlayKitContext {
    let kitName: String
    let position: Int
    let onSaveLabel: (String) -> String?
}

@MainActor
@Observable
final class QuickOverlayItem: Identifiable {
    let id = UUID()
    let image: CGImage
    let dragFile: QuickOverlayDragFile
    let subtitle: String
    let kitContext: QuickOverlayKitContext?
    let pendingReceipt: CaptureDeliveryReceipt?
    var isPinnedOpen = false
    let onEdit: () -> Void
    let onPin: () -> Void
    let onStash: () -> Void
    let onOCR: () -> Void
    let onEvidence: () -> Void
    let onCopy: () -> Void
    let onSave: () -> Void

    init(
        image: CGImage,
        dragFile: QuickOverlayDragFile,
        subtitle: String,
        kitContext: QuickOverlayKitContext?,
        pendingReceipt: CaptureDeliveryReceipt? = nil,
        onEdit: @escaping () -> Void,
        onPin: @escaping () -> Void,
        onStash: @escaping () -> Void,
        onOCR: @escaping () -> Void,
        onEvidence: @escaping () -> Void = {},
        onCopy: @escaping () -> Void = {},
        onSave: @escaping () -> Void = {}
    ) {
        self.image = image
        self.dragFile = dragFile
        self.subtitle = subtitle
        self.kitContext = kitContext
        self.pendingReceipt = pendingReceipt
        self.onEdit = onEdit
        self.onPin = onPin
        self.onStash = onStash
        self.onOCR = onOCR
        self.onEvidence = onEvidence
        self.onCopy = onCopy
        self.onSave = onSave
    }
}

@MainActor
@Observable
final class QuickOverlayStackState {
    private(set) var items: [QuickOverlayItem] = []
    @ObservationIgnored private var policy = QuickOverlayStackPolicy<UUID>(maxCount: 4)
    @ObservationIgnored private var itemsByID: [UUID: QuickOverlayItem] = [:]

    func item(id: UUID) -> QuickOverlayItem? { itemsByID[id] }

    func push(_ item: QuickOverlayItem) {
        itemsByID[item.id] = item
        for id in policy.push(item.id) {
            itemsByID.removeValue(forKey: id)
        }
        refresh()
    }

    func remove(_ id: UUID) {
        policy.remove(id)
        itemsByID.removeValue(forKey: id)
        refresh()
    }

    func removeAll() {
        policy.removeAll()
        itemsByID.removeAll()
        items = []
    }

    private func refresh() {
        // The first item is the newest. Cards display in reverse order above the primary card.
        items = policy.ids.compactMap { itemsByID[$0] }
    }
}
