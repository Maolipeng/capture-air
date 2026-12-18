import CaptureAirCore
import SwiftUI

struct QuickOverlayStackView: View {
    let state: QuickOverlayStackState
    let onHoverChanged: (Bool) -> Void
    let onLabelEditingChanged: (Bool) -> Void
    let onLabelCommitted: () -> Void
    let onDismissItem: (UUID) -> Void
    let onPreview: (UUID) -> Void
    let onDragDelivered: (UUID) -> Void
    let onDragChanged: (UUID, Bool) -> Void
    let onMenuChanged: (UUID, Bool) -> Void
    let onTogglePinOpen: (UUID) -> Void
    let onReviewSave: (CaptureDeliveryReceipt) -> Void
    let onStashAll: () -> Void
    let onDismissAll: () -> Void

    @Environment(\.colorScheme) private var scheme
    @Namespace private var glassNS

    var body: some View {
        AirGlassContainer(spacing: QuickOverlayLayout.stackSpacing) {
            VStack(spacing: QuickOverlayLayout.stackSpacing) {
            if state.items.count > 1 {
                AirFloatingChrome(cornerRadius: 11, padding: 6) {
                    HStack(spacing: 6) {
                        Text(state.items.allSatisfy { $0.mediaKind == .image }
                             ? L10n.t("最近 \(state.items.count) 张截图", "\(state.items.count) Recent Captures")
                             : L10n.t("最近 \(state.items.count) 项内容", "\(state.items.count) Recent Items"))
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(AirTheme.floatingAdaptiveInk(scheme))
                            .lineLimit(1)
                        Spacer()
                        if state.items.contains(where: { $0.onStash != nil }) {
                            AirIconButton(
                                icon: "tray.and.arrow.down",
                                title: L10n.t("全部入晾衣架", "Stash All"),
                                size: CGSize(width: 22, height: 22),
                                iconSize: 11.5,
                                tint: AirTheme.glacialBlue,
                                action: onStashAll
                            )
                        }
                        AirIconButton(
                            icon: "xmark",
                            title: L10n.t("全部关闭", "Close All"),
                            size: CGSize(width: 22, height: 22),
                            iconSize: 10.5,
                            action: onDismissAll
                        )
                    }
                    .padding(.horizontal, 4)
                }
                .frame(width: QuickOverlayLayout.cardWidth, height: QuickOverlayLayout.batchHeaderHeight)
                .airGlassID("QuickOverlayBatchHeader", in: glassNS)
            }

            // Older cards sit compactly above the newest primary card so everything stays reachable.
            ForEach(state.items.dropFirst().reversed()) { item in
                QuickOverlayCompactCardView(
                    item: item,
                    onPreview: { onPreview(item.id) },
                    onEdit: { onDismissItem(item.id); item.onEdit() },
                    onPin: item.onPin.map { pin in { onDismissItem(item.id); pin() } },
                    onReviewSave: { if let receipt = item.pendingReceipt { onReviewSave(receipt) } },
                    onDragDelivered: { onDragDelivered(item.id) },
                    onDragChanged: { onDragChanged(item.id, $0) },
                    onClose: { onDismissItem(item.id) }
                )
                .airGlassID(item.id, in: glassNS)
            }

            if let newest = state.items.first {
                QuickOverlayPrimaryCardView(
                    item: newest,
                    onLabelEditingChanged: onLabelEditingChanged,
                    onLabelCommitted: onLabelCommitted,
                    onTogglePinOpen: { onTogglePinOpen(newest.id) },
                    onPreview: { onPreview(newest.id) },
                    onDragDelivered: { onDragDelivered(newest.id) },
                    onDragChanged: { onDragChanged(newest.id, $0) },
                    onMenuChanged: { onMenuChanged(newest.id, $0) },
                    onEdit: { onDismissItem(newest.id); newest.onEdit() },
                    onPin: newest.onPin.map { pin in { onDismissItem(newest.id); pin() } },
                    onStash: newest.onStash.map { stash in
                        { if stash() { onDismissItem(newest.id) } else { newest.isPinnedOpen = true } }
                    },
                    onOCR: newest.onOCR.map { ocr in { onDismissItem(newest.id); ocr() } },
                    onEvidence: newest.onEvidence.map { evidence in { onDismissItem(newest.id); evidence() } },
                    onCopy: { if newest.onCopy() { onDismissItem(newest.id) } else { newest.isPinnedOpen = true } },
                    onSave: {
                        if let receipt = newest.pendingReceipt, receipt.canRetry {
                            onReviewSave(receipt)
                        } else {
                            newest.onSave()
                            onDismissItem(newest.id)
                        }
                    },
                    onReviewSave: { if let receipt = newest.pendingReceipt { onReviewSave(receipt) } },
                    onClose: { onDismissItem(newest.id) }
                )
                .id(newest.id)
                .airGlassID(newest.id, in: glassNS)
            }
            }
        }
        .onHover(perform: onHoverChanged)
    }
}
