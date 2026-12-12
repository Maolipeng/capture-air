import CaptureAirCore
import SwiftUI

struct QuickOverlayCompactCardView: View {
    let item: QuickOverlayItem
    let onPreview: () -> Void
    let onEdit: () -> Void
    let onPin: () -> Void
    let onDragDelivered: () -> Void
    let onDragChanged: (Bool) -> Void
    let onClose: () -> Void

    @State private var hovered = false
    @State private var dragging = false

    var body: some View {
        AirFloatingChrome(cornerRadius: 13, padding: 8) {
            HStack(spacing: 10) {
                DraggableThumbnailView(image: item.image, dragFile: item.dragFile, onPreview: onPreview,
                                       onDragDelivered: onDragDelivered, onDragChanged: { active in
                    dragging = active
                    onDragChanged(active)
                })
                    .frame(width: 82, height: 58)
                    .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                    .overlay { QuickOverlayThumbnailRim(radius: 7, hovered: hovered, dragging: dragging) }

                VStack(alignment: .leading, spacing: 5) {
                    Text(item.subtitle)
                        .font(.system(size: 11.5, weight: .semibold))
                        .lineLimit(1)
                    Text(L10n.t("\(item.image.width) × \(item.image.height) · 可拖出", "\(item.image.width) × \(item.image.height) · Drag"))
                        .font(.system(size: 10.5, weight: .medium).monospacedDigit())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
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
