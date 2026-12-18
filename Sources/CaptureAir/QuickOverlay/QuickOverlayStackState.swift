import AppKit
import CaptureAirCore
import Observation

struct QuickOverlayKitContext {
    let kitName: String
    let position: Int
    let onSaveLabel: (String) -> String?
}

enum QuickOverlayMediaKind {
    case image
    case video
    case gif

    var dragPrompt: String {
        switch self {
        case .image: L10n.t("拖动截图到其他应用", "Drag to another app")
        case .video: L10n.t("拖动视频到其他应用", "Drag video to another app")
        case .gif: L10n.t("拖动 GIF 到其他应用", "Drag GIF to another app")
        }
    }

    var droppedToast: String {
        switch self {
        case .image: L10n.t("已拖放截图", "Screenshot dropped")
        case .video: L10n.t("已拖放视频", "Video dropped")
        case .gif: L10n.t("已拖放 GIF", "GIF dropped")
        }
    }

    var previewHelp: String {
        switch self {
        case .image: L10n.t("预览大图", "Preview Full Image")
        case .video: L10n.t("播放预览", "Preview Video")
        case .gif: L10n.t("预览动图", "Preview GIF")
        }
    }
}

@MainActor
@Observable
final class QuickOverlayItem: Identifiable {
    let id = UUID()
    let mediaKind: QuickOverlayMediaKind
    let image: CGImage
    let dragFile: QuickOverlayDragFile
    let subtitle: String
    let kitContext: QuickOverlayKitContext?
    let pendingReceipt: CaptureDeliveryReceipt?
    var isPinnedOpen = false
    let onEdit: () -> Void
    let onPin: (() -> Void)?
    let onStash: (() -> Bool)?
    let onOCR: (() -> Void)?
    let onEvidence: (() -> Void)?
    let onCopy: () -> Bool
    let onSave: () -> Void

    var hasMoreActions: Bool {
        onPin != nil || onStash != nil || onOCR != nil || onEvidence != nil
    }

    init(
        mediaKind: QuickOverlayMediaKind = .image,
        image: CGImage,
        dragFile: QuickOverlayDragFile,
        subtitle: String,
        kitContext: QuickOverlayKitContext?,
        pendingReceipt: CaptureDeliveryReceipt? = nil,
        onEdit: @escaping () -> Void,
        onPin: (() -> Void)?,
        onStash: (() -> Bool)?,
        onOCR: (() -> Void)?,
        onEvidence: (() -> Void)? = nil,
        onCopy: @escaping () -> Bool,
        onSave: @escaping () -> Void = {}
    ) {
        self.mediaKind = mediaKind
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
