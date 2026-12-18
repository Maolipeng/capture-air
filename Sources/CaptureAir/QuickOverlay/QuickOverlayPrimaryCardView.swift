import CaptureAirCore
import SwiftUI

struct QuickOverlayPrimaryCardView: View {
    let item: QuickOverlayItem
    let onLabelEditingChanged: (Bool) -> Void
    let onLabelCommitted: () -> Void
    let onTogglePinOpen: () -> Void
    let onPreview: () -> Void
    let onDragDelivered: () -> Void
    let onDragChanged: (Bool) -> Void
    let onMenuChanged: (Bool) -> Void
    let onEdit: () -> Void
    let onPin: (() -> Void)?
    let onStash: (() -> Void)?
    let onOCR: (() -> Void)?
    let onEvidence: (() -> Void)?
    let onCopy: () -> Void
    let onSave: () -> Void
    let onReviewSave: () -> Void
    let onClose: () -> Void

    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovered = false
    @State private var dragging = false
    @State private var thumbnailFocused = false
    @State private var showMore = false
    @State private var labelDraft = ""
    @State private var savedPreview: String?
    @FocusState private var labelFocused: Bool

    var body: some View {
        let height: CGFloat = item.kitContext != nil ? QuickOverlayLayout.primaryKitHeight : QuickOverlayLayout.primaryHeight
        AirFloatingChrome(cornerRadius: 15, padding: 10, readable: true) {
            VStack(spacing: 8) {
                ZStack(alignment: .topTrailing) {
                    ZStack(alignment: .bottomLeading) {
                        DraggableThumbnailView(
                            image: item.image, dragFile: item.dragFile, onPreview: onPreview,
                            onDragDelivered: onDragDelivered, onDragChanged: { active in
                                dragging = active
                                onDragChanged(active)
                            },
                            onFocusChanged: { thumbnailFocused = $0 },
                            onCommand: { command in
                                switch command {
                                case .copy: onCopy()
                                case .save: onSave()
                                case .edit: onEdit()
                                case .close: onClose()
                                }
                            }
                        )
                        .frame(height: 116)
                        .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                        .overlay {
                            if item.mediaKind == .video {
                                Image(systemName: "play.fill")
                                    .font(.system(size: 13, weight: .semibold))
                                    .foregroundStyle(.white)
                                    .offset(x: 1)
                                    .frame(width: 30, height: 30)
                                    .background(.black.opacity(0.58), in: Circle())
                                    .overlay(Circle().strokeBorder(.white.opacity(0.28), lineWidth: 0.9))
                                    .allowsHitTesting(false)
                            } else if item.mediaKind == .gif {
                                Text("GIF")
                                    .font(.system(size: 9.5, weight: .bold, design: .rounded))
                                    .foregroundStyle(.white)
                                    .padding(.horizontal, 5.5)
                                    .padding(.vertical, 2)
                                    .background(.black.opacity(0.65), in: Capsule())
                                    .overlay(Capsule().strokeBorder(.white.opacity(0.22), lineWidth: 0.75))
                                    .padding(6)
                                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                                    .allowsHitTesting(false)
                            }
                        }
                        .overlay { QuickOverlayThumbnailRim(radius: 9, hovered: hovered, dragging: dragging, focused: thumbnailFocused) }

                        Group {
                            if hovered || dragging {
                                Label(dragging ? L10n.t("拖到目标窗口后松开", "Drop into the target window")
                                      : item.mediaKind.dragPrompt, systemImage: "arrow.up.forward.app")
                            } else if item.mediaKind == .video {
                                Label(item.subtitle, systemImage: "play.fill").monospacedDigit()
                            } else {
                                Text(item.subtitle).monospacedDigit()
                            }
                        }
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(Color.black.opacity(0.70), in: Capsule())
                        .padding(6)
                        .allowsHitTesting(false)
                    }

                    HStack(spacing: 4) {
                        if item.pendingReceipt?.canRetry == true {
                            AirIconButton(icon: "exclamationmark.circle", title: L10n.t("查看保存失败", "Review Failed Save"),
                                          size: CGSize(width: 22, height: 22), iconSize: 12,
                                          foregroundInk: .white, action: onReviewSave)
                        }
                        AirIconButton(icon: item.mediaKind == .video ? "play.fill" : "eye", title: item.mediaKind.previewHelp, size: CGSize(width: 22, height: 22),
                                      iconSize: 12, foregroundInk: .white, action: onPreview)
                        Button(action: onTogglePinOpen) {
                            Image(systemName: item.isPinnedOpen ? "lock.circle.fill" : "lock.open.fill")
                                .font(.system(size: item.isPinnedOpen ? 17 : 12.5))
                                .foregroundStyle(item.isPinnedOpen ? AirTheme.iceAction : .white)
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
                    .padding(3)
                    .background(.black.opacity(0.74), in: Capsule())
                    .padding(6)
                }

                HStack(spacing: 4) {
                    Spacer(minLength: 0)
                    HStack(spacing: 2) {
                        quickAction("doc.on.doc", L10n.t("复制", "Copy"), shortcut: "⌘C", action: onCopy)
                        quickAction("slider.horizontal.3", L10n.t("编辑", "Edit"), shortcut: "⌘E", action: onEdit)
                        quickAction("square.and.arrow.down", L10n.t("保存", "Save"), shortcut: "⌘S", action: onSave)
                    }
                    .padding(2)
                    .airWorkspaceWell()

                    if AppEdition.isLite {
                        if let onOCR {
                            AirIconButton(icon: "text.viewfinder", title: L10n.t("识别文字 / 翻译", "Recognize Text / Translate"),
                                          size: CGSize(width: 26, height: 26), action: onOCR)
                        }
                    } else if item.hasMoreActions {
                        AirIconButton(icon: "ellipsis", title: L10n.t("更多操作", "More Actions"), isSelected: showMore,
                                      size: CGSize(width: 26, height: 26)) { showMore.toggle() }
                            .popover(isPresented: $showMore, arrowEdge: .bottom) { moreActions }
                    }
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
                            .tint(AirTheme.controlTint)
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
            withAnimation(reduceMotion ? nil : AirTheme.gentleEase) { hovered = flag }
        }
        .onChange(of: showMore) { _, showing in onMenuChanged(showing) }
        .onDisappear { if showMore { onMenuChanged(false) } }
    }

    private func quickAction(_ icon: String, _ title: String, shortcut: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: icon)
                .font(.system(size: 11, weight: .medium))
                .padding(.horizontal, 5)
                .frame(height: 24)
                .fixedSize()
        }
        .buttonStyle(AirPressButtonStyle())
        .help("\(title) (\(shortcut))")
    }

    private var moreActions: some View {
        VStack(alignment: .leading, spacing: 3) {
            if let onPin { moreAction("pin", L10n.t("置顶贴图", "Pin to Screen"), action: onPin) }
            if let onStash { moreAction("tray.and.arrow.down", L10n.t("收纳到晾衣架", "Save to Stash"), action: onStash) }
            if let onOCR { moreAction("text.viewfinder", L10n.t("识别文字", "Recognize Text"), action: onOCR) }
            if let onEvidence { moreAction("checkmark.shield", L10n.t("本地存证", "Archive as Evidence"), action: onEvidence) }
        }
        .padding(7)
        .frame(width: 184)
    }

    private func moreAction(_ icon: String, _ title: String, action: @escaping () -> Void) -> some View {
        Button {
            showMore = false
            action()
        } label: {
            Label(title, systemImage: icon)
                .font(AirType.control)
                .labelStyle(.titleAndIcon)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(7)
                .contentShape(Rectangle())
        }
        .buttonStyle(AirPressButtonStyle())
    }

    private func commitLabel(_ ctx: QuickOverlayKitContext) {
        let trimmed = labelDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        savedPreview = ctx.onSaveLabel(trimmed) ?? trimmed
        labelFocused = false
        onLabelCommitted()
    }
}

struct QuickOverlayThumbnailRim: View {
    let radius: CGFloat
    let hovered: Bool
    let dragging: Bool
    let focused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        return shape
            .strokeBorder(
                LinearGradient(colors: dragging ? [.white.opacity(0.9), AirTheme.glacialBlue, .white.opacity(0.7)]
                               : [Color.primary.opacity(hovered ? 0.3 : 0.14), .clear, Color.primary.opacity(0.16)],
                               startPoint: .topLeading, endPoint: .bottomTrailing),
                lineWidth: dragging ? 1.75 : 1
            )
            .overlay {
                if focused && !dragging {
                    shape.strokeBorder(.black.opacity(0.84), lineWidth: 4)
                    shape.strokeBorder(AirTheme.iceAction, lineWidth: 1.8)
                }
            }
            .shadow(color: dragging ? AirTheme.glacialBlue.opacity(0.6) : .clear, radius: 3)
            .allowsHitTesting(false)
            .animation(reduceMotion ? nil : AirTheme.gentleEase, value: dragging)
    }
}
