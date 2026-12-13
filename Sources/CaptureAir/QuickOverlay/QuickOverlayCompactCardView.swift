import CaptureAirCore
import SwiftUI

struct QuickOverlayCompactCardView: View {
    let item: QuickOverlayItem
    let onPreview: () -> Void
    let onEdit: () -> Void
    let onPin: () -> Void
    let onReviewSave: () -> Void
    let onDragDelivered: () -> Void
    let onDragChanged: (Bool) -> Void
    let onClose: () -> Void

    @State private var hovered = false
    @State private var dragging = false
    @State private var thumbnailFocused = false
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        AirFloatingChrome(cornerRadius: 13, padding: 8, readable: true) {
            HStack(spacing: 10) {
                DraggableThumbnailView(image: item.image, dragFile: item.dragFile, onPreview: onPreview,
                                       onDragDelivered: onDragDelivered, onDragChanged: { active in
                    dragging = active
                    onDragChanged(active)
                }, onFocusChanged: { thumbnailFocused = $0 })
                    .frame(width: 82, height: 58)
                    .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                    .overlay { QuickOverlayThumbnailRim(radius: 7, hovered: hovered, dragging: dragging, focused: thumbnailFocused) }

                VStack(alignment: .leading, spacing: 5) {
                    Text(item.subtitle)
                        .font(.system(size: 11.5, weight: .semibold).monospacedDigit())
                        .minimumScaleFactor(0.8)
                        .lineLimit(1)
                    if item.pendingReceipt?.canRetry == true {
                        Button(action: onReviewSave) {
                            Label(L10n.t("待保存", "Pending"), systemImage: "exclamationmark.circle")
                                .font(.system(size: 10.5, weight: .semibold))
                                .foregroundStyle(AirTheme.adaptiveAmber)
                                .lineLimit(1)
                        }
                        .buttonStyle(.plain)
                        .help(L10n.t("查看保存失败", "Review Failed Save"))
                    } else {
                        Text(L10n.t("可拖出", "Drag to share"))
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(AirTheme.floatingInk(scheme).opacity(0.82))
                            .lineLimit(1)
                    }
                }

                Spacer(minLength: 2)

                HStack(spacing: 2) {
                    AirIconButton(icon: "eye", title: L10n.t("预览大图", "Preview Full Image"), size: CGSize(width: 24, height: 24), iconSize: 12, action: onPreview)
                    AirIconButton(icon: "slider.horizontal.3", title: L10n.t("编辑", "Edit"), size: CGSize(width: 24, height: 24), iconSize: 12, action: onEdit)
                    AirIconButton(icon: "pin", title: L10n.t("置顶", "Pin"), size: CGSize(width: 24, height: 24), iconSize: 12, action: onPin)
                    AirIconButton(icon: "xmark", title: L10n.t("关闭", "Close"), size: CGSize(width: 24, height: 24), iconSize: 11, action: onClose)
                }
            }
        }
        .frame(width: QuickOverlayLayout.cardWidth, height: QuickOverlayLayout.compactHeight)
        .onHover { flag in
            withAnimation(AirTheme.gentleEase) { hovered = flag }
        }
    }
}
