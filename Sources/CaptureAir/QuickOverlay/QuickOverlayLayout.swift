import AppKit

@MainActor
enum QuickOverlayLayout {
    static let cardWidth: CGFloat = 296
    static let primaryHeight: CGFloat = 194
    static let primaryKitHeight: CGFloat = 248
    static let compactHeight: CGFloat = 76
    static let batchHeaderHeight: CGFloat = 34
    static let stackSpacing: CGFloat = 8

    static func panelHeight(for items: [QuickOverlayItem]) -> CGFloat {
        let primary = items.first?.kitContext == nil ? primaryHeight : primaryKitHeight
        let olderCount = max(0, items.count - 1)
        guard olderCount > 0 else { return primary }
        return primary + batchHeaderHeight + stackSpacing + CGFloat(olderCount) * (compactHeight + stackSpacing)
    }
}
