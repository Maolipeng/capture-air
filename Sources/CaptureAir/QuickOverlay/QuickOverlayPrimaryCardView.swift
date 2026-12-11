import CaptureAirCore
import SwiftUI

struct QuickOverlayPrimaryCardView: View {
    let item: QuickOverlayItem
    let onLabelEditingChanged: (Bool) -> Void
    let onLabelCommitted: () -> Void
    let onTogglePinOpen: () -> Void
    let onPreview: () -> Void
    let onDragDelivered: () -> Void
    let onEdit: () -> Void
    let onPin: () -> Void
    let onStash: () -> Void
    let onOCR: () -> Void
    let onEvidence: () -> Void
    let onCopy: () -> Void
    let onSave: () -> Void
    let onClose: () -> Void

    @Environment(\.colorScheme) private var scheme
    @State private var hovered = false
    @State private var labelDraft = ""
    @State private var savedPreview: String?
    @FocusState private var labelFocused: Bool

    var body: some View {
        let height: CGFloat = item.kitContext != nil ? QuickOverlayLayout.primaryKitHeight : QuickOverlayLayout.primaryHeight
        AirFloatingChrome(cornerRadius: 15, padding: 10) {
            VStack(spacing: 8) {
                ZStack(alignment: .topTrailing) {
                    ZStack(alignment: .bottomLeading) {
                        DraggableThumbnailView(image: item.image, dragFile: item.dragFile, onPreview: onPreview, onDragDelivered: onDragDelivered) { command in
                            switch command {
                            case .copy: onCopy()
                            case .save: onSave()
                            case .edit: onEdit()
                            case .close: onClose()
                            }
                        }
                            .frame(height: 116)
                            .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 9, style: .continuous)
                                    .strokeBorder(hovered ? AirTheme.glacialBlue.opacity(0.65) : Color.primary.opacity(0.12), lineWidth: 1)
                            )

                        if hovered {
                            Label(L10n.t("拖出即发（自动收起）", "Drag to send (auto-closes)"), systemImage: "arrow.up.forward.app")
                                .font(.system(size: 10.5, weight: .semibold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 3)
                                .background(Color.black.opacity(0.62), in: Capsule())
                                .padding(6)
                                .allowsHitTesting(false)
                                .transition(.opacity)
                        }
                    }

                    HStack(spacing: 4) {
                        AirIconButton(icon: "eye", title: L10n.t("预览大图", "Preview Full Image"), size: CGSize(width: 22, height: 22), iconSize: 12, action: onPreview)
                        Button(action: onTogglePinOpen) {
                            Image(systemName: item.isPinnedOpen ? "lock.circle.fill" : "lock.open.fill")
                                .font(.system(size: item.isPinnedOpen ? 17 : 12.5))
                                .foregroundStyle(item.isPinnedOpen ? AirTheme.glacialBlue : .white)
                                .frame(width: 22, height: 22)
                                .background(Color.black.opacity(item.isPinnedOpen ? 0.72 : 0.48), in: Circle())
                        }
                        .buttonStyle(AirPressButtonStyle())
                        .help(item.isPinnedOpen ? L10n.t("已常驻角落（点击取消锁定）", "Pinned open (click to unlock)") : L10n.t("常驻不自动消失", "Keep open"))

                        Button(action: onClose) {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 17))
                                .symbolRenderingMode(.palette)
                                .foregroundStyle(.white, .black.opacity(0.55))
                        }
                        .buttonStyle(AirPressButtonStyle())
                        .help(L10n.t("关闭", "Close"))
                    }
                    .padding(6)
                }

                HStack(spacing: 4) {
                    Text(item.subtitle)
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Spacer()
                    AirIconButton(icon: "doc.on.doc", title: L10n.t("复制 (⌘C)", "Copy (⌘C)"), size: CGSize(width: 24, height: 24), action: onCopy)
                    AirIconButton(icon: "square.and.arrow.down", title: L10n.t("保存 (⌘S)", "Save (⌘S)"), size: CGSize(width: 24, height: 24), action: onSave)
                    AirIconButton(icon: "slider.horizontal.3", title: L10n.t("编辑 (⌘E)", "Edit (⌘E)"), size: CGSize(width: 24, height: 24), action: onEdit)
                    AirIconButton(icon: "pin", title: L10n.t("置顶", "Pin"), size: CGSize(width: 24, height: 24), action: onPin)
                    AirIconButton(icon: "tray.and.arrow.down", title: L10n.t("收纳到晾衣架", "Save to Stash"), size: CGSize(width: 24, height: 24), action: onStash)
                    AirIconButton(icon: "text.viewfinder", title: L10n.t("识别文字", "OCR Text"), size: CGSize(width: 24, height: 24), action: onOCR)
                    AirIconButton(icon: "checkmark.shield", title: L10n.t("本地存证", "Archive as Evidence"), size: CGSize(width: 24, height: 24), action: onEvidence)
                }

                if let kitContext = item.kitContext {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 5) {
                            AirLiveDot(color: .green, size: 6, pulsing: false)
                            Text(L10n.t("已入「\(kitContext.kitName)」#\(String(format: "%02d", kitContext.position))", "In \"\(kitContext.kitName)\" #\(String(format: "%02d", kitContext.position))"))
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(AirTheme.floatingAdaptiveInk(scheme, emphasized: false))
                                .lineLimit(1)
                            Spacer()
                            if let savedPreview {
                                Text("✓ \(savedPreview)")
                                    .font(.system(size: 10.5, weight: .medium))
                                    .foregroundStyle(.green)
                                    .lineLimit(1)
                            }
                        }

                        HStack(spacing: 5) {
                            TextField(L10n.t("顺手记个备注，回车命名…", "Quick label, press Return…"), text: $labelDraft)
                                .textFieldStyle(.plain)
                                .font(.system(size: 12))
                                .focused($labelFocused)
                                .onSubmit {
                                    commitLabel(kitContext)
                                }
                                .padding(.horizontal, 7)
                                .padding(.vertical, 4)
                                .background(AirTheme.trayFill(scheme), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                                        .strokeBorder(labelFocused ? AirTheme.glacialBlue.opacity(0.65) : Color.primary.opacity(0.12), lineWidth: 0.9)
                                )
                            Button(L10n.t("命名", "Name")) {
                                commitLabel(kitContext)
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(AirTheme.glacialBlue)
                            .controlSize(.mini)
                            .disabled(labelDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        }
                    }
                    .padding(.top, 2)
                }
            }
        }
        .frame(width: QuickOverlayLayout.cardWidth, height: height)
        .onChange(of: item.id) { _, _ in
            labelDraft = ""
            savedPreview = nil
        }
        .onChange(of: labelFocused) { _, focused in
            onLabelEditingChanged(focused)
        }
        .onHover { flag in
            withAnimation(AirTheme.gentleEase) { hovered = flag }
        }
    }

    private func commitLabel(_ ctx: QuickOverlayKitContext) {
        let trimmed = labelDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        savedPreview = ctx.onSaveLabel(trimmed) ?? trimmed
        labelFocused = false
        onLabelCommitted()
    }
}
