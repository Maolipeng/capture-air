import AppKit
import CaptureAirCore
import Observation
import SwiftUI

@MainActor
private final class QuickOverlayPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

struct QuickOverlayKitContext {
    let kitName: String
    let position: Int
    let onSaveLabel: (String) -> String?
}

@MainActor
@Observable
private final class QuickOverlayItem: Identifiable {
    let id = UUID()
    let image: CGImage
    let fileURL: URL
    let subtitle: String
    let kitContext: QuickOverlayKitContext?
    var isPinnedOpen = false
    let onEdit: () -> Void
    let onPin: () -> Void
    let onStash: () -> Void
    let onOCR: () -> Void

    init(
        image: CGImage,
        fileURL: URL,
        subtitle: String,
        kitContext: QuickOverlayKitContext?,
        onEdit: @escaping () -> Void,
        onPin: @escaping () -> Void,
        onStash: @escaping () -> Void,
        onOCR: @escaping () -> Void
    ) {
        self.image = image
        self.fileURL = fileURL
        self.subtitle = subtitle
        self.kitContext = kitContext
        self.onEdit = onEdit
        self.onPin = onPin
        self.onStash = onStash
        self.onOCR = onOCR
    }
}

@MainActor
@Observable
private final class QuickOverlayStackState {
    var items: [QuickOverlayItem] = []
}

@MainActor
final class QuickOverlayController {
    private var panel: QuickOverlayPanel?
    private let previewWindow = QuickOverlayPreviewWindow()
    private var dismissTask: Task<Void, Never>?
    private var isHovering = false
    private var isEditingLabel = false
    private var stackPolicy = QuickOverlayStackPolicy<UUID>(maxCount: 4)
    private var itemsByID: [UUID: QuickOverlayItem] = [:]
    private let stackState = QuickOverlayStackState()
    private var currentScreenVisibleFrame: CGRect = CGRect(x: 0, y: 0, width: 1280, height: 800)

    private static let cardWidth: CGFloat = 296
    private static let primaryHeight: CGFloat = 194
    private static let primaryKitHeight: CGFloat = 248
    private static let compactHeight: CGFloat = 76
    private static let batchHeaderHeight: CGFloat = 34
    private static let stackSpacing: CGFloat = 8

    func present(
        image: CGImage,
        fileURL: URL,
        subtitle: String,
        kitContext: QuickOverlayKitContext? = nil,
        onEdit: @escaping () -> Void,
        onPin: @escaping () -> Void,
        onStash: @escaping () -> Void,
        onOCR: @escaping () -> Void
    ) {
        dismissTask?.cancel()
        isEditingLabel = false

        let screen = NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main
        currentScreenVisibleFrame = screen?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1280, height: 800)

        let item = QuickOverlayItem(
            image: image,
            fileURL: fileURL,
            subtitle: subtitle,
            kitContext: kitContext,
            onEdit: onEdit,
            onPin: onPin,
            onStash: onStash,
            onOCR: onOCR
        )
        itemsByID[item.id] = item
        let evicted = stackPolicy.push(item.id)
        for oldID in evicted {
            itemsByID.removeValue(forKey: oldID)
        }
        syncStackStateAndResize()
        scheduleDismiss(delay: stackState.items.count > 1 ? 8.5 : 5.5)
    }

    func dismissItem(id: UUID) {
        stackPolicy.remove(id)
        itemsByID.removeValue(forKey: id)
        if stackPolicy.ids.isEmpty {
            dismiss()
        } else {
            syncStackStateAndResize()
            if !isHovering && !isEditingLabel {
                scheduleDismiss(delay: 5.0)
            }
        }
    }

    func stashAll() {
        let currentItems = stackState.items
        for item in currentItems {
            item.onStash()
        }
        dismiss()
    }

    func dismiss() {
        previewWindow.close()
        dismissTask?.cancel()
        dismissTask = nil
        isEditingLabel = false
        isHovering = false
        stackPolicy.removeAll()
        itemsByID.removeAll()
        stackState.items = []
        panel?.orderOut(nil)
    }

    private func syncStackStateAndResize() {
        // Policy keeps newest at index 0; render oldest-on-top, newest-at-bottom nearest the corner.
        let orderedNewestFirst = stackPolicy.ids.compactMap { itemsByID[$0] }
        stackState.items = orderedNewestFirst

        let totalHeight = computedPanelHeight(for: orderedNewestFirst)
        let size = CGSize(width: Self.cardWidth, height: totalHeight)
        let rect = CGRect(
            x: currentScreenVisibleFrame.maxX - size.width - 18,
            y: currentScreenVisibleFrame.minY + 18,
            width: size.width,
            height: size.height
        )

        let p = ensurePanel(initialRect: rect)
        if let host = p.contentView {
            host.frame = CGRect(origin: .zero, size: size)
        }
        p.setFrame(rect, display: true)
        p.orderFrontRegardless()
    }

    private func computedPanelHeight(for newestFirst: [QuickOverlayItem]) -> CGFloat {
        guard let newest = newestFirst.first else { return Self.primaryHeight }
        var total = newest.kitContext != nil ? Self.primaryKitHeight : Self.primaryHeight
        let olderCount = max(0, newestFirst.count - 1)
        if olderCount > 0 {
            total += Self.batchHeaderHeight + Self.stackSpacing
            total += CGFloat(olderCount) * (Self.compactHeight + Self.stackSpacing)
        }
        return total
    }

    private func ensurePanel(initialRect: CGRect) -> QuickOverlayPanel {
        if let existing = panel { return existing }
        let created = QuickOverlayPanel(
            contentRect: initialRect,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        created.backgroundColor = .clear
        created.isOpaque = false
        created.hasShadow = true
        created.level = AirTheme.WindowPriority.hud
        created.isReleasedWhenClosed = false
        created.hidesOnDeactivate = false
        created.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]

        let root = QuickOverlayStackView(
            state: stackState,
            cardWidth: Self.cardWidth,
            onHoverChanged: { [weak self] hovering in
                guard let self else { return }
                self.isHovering = hovering
                if !hovering && !self.isEditingLabel {
                    self.scheduleDismiss(delay: self.stackState.items.count > 1 ? 6.5 : 4.5)
                } else {
                    self.dismissTask?.cancel()
                }
            },
            onLabelEditingChanged: { [weak self] editing in
                guard let self else { return }
                self.isEditingLabel = editing
                if editing {
                    self.dismissTask?.cancel()
                    NSApp.activate()
                    self.panel?.makeKeyAndOrderFront(nil)
                } else if !self.isHovering {
                    self.scheduleDismiss(delay: 1.8)
                }
            },
            onLabelCommitted: { [weak self] in
                self?.isEditingLabel = false
                if self?.isHovering != true {
                    self?.scheduleDismiss(delay: 1.8)
                }
            },
            onDismissItem: { [weak self] id in self?.dismissItem(id: id) },
            onPreview: { [weak self] id in self?.previewItem(id: id) },
            onTogglePinOpen: { [weak self] id in
                guard let self, let item = self.itemsByID[id] else { return }
                item.isPinnedOpen.toggle()
                if item.isPinnedOpen {
                    self.dismissTask?.cancel()
                } else if !self.isHovering && !self.isEditingLabel && !self.hasAnyPinnedOpenItem {
                    self.scheduleDismiss(delay: 4.5)
                }
            },
            onStashAll: { [weak self] in self?.stashAll() },
            onDismissAll: { [weak self] in self?.dismiss() }
        )
        let host = NSHostingView(rootView: root)
        host.sizingOptions = []
        host.frame = CGRect(origin: .zero, size: initialRect.size)
        created.contentView = host
        panel = created
        return created
    }

    private var hasAnyPinnedOpenItem: Bool {
        stackState.items.contains(where: \.isPinnedOpen)
    }

    private func previewItem(id: UUID) {
        guard let item = itemsByID[id] else { return }
        dismissTask?.cancel()
        previewWindow.onClose = { [weak self] in self?.scheduleDismiss() }
        previewWindow.present(image: item.image, on: currentScreenVisibleFrame)
    }

    private func scheduleDismiss(delay: Double = 5.5) {
        dismissTask?.cancel()
        guard !hasAnyPinnedOpenItem, !previewWindow.isVisible else { return }
        dismissTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard let self, !Task.isCancelled, !self.isHovering, !self.isEditingLabel, !self.hasAnyPinnedOpenItem, !self.previewWindow.isVisible else { return }
            self.dismiss()
        }
    }
}

private struct QuickOverlayStackView: View {
    let state: QuickOverlayStackState
    let cardWidth: CGFloat
    let onHoverChanged: (Bool) -> Void
    let onLabelEditingChanged: (Bool) -> Void
    let onLabelCommitted: () -> Void
    let onDismissItem: (UUID) -> Void
    let onPreview: (UUID) -> Void
    let onTogglePinOpen: (UUID) -> Void
    let onStashAll: () -> Void
    let onDismissAll: () -> Void

    @Environment(\.colorScheme) private var scheme

    var body: some View {
        VStack(spacing: 8) {
            if state.items.count > 1 {
                AirFloatingChrome(cornerRadius: 11, padding: 6) {
                    HStack(spacing: 6) {
                        Text(L10n.t("最近 \(state.items.count) 张截图", "\(state.items.count) Recent Captures"))
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(AirTheme.floatingInk(scheme))
                            .lineLimit(1)
                        Spacer()
                        AirIconButton(
                            icon: "tray.and.arrow.down",
                            title: L10n.t("全部入晾衣架", "Stash All"),
                            size: CGSize(width: 22, height: 22),
                            iconSize: 11.5,
                            tint: AirTheme.glacialBlue,
                            action: onStashAll
                        )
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
                .frame(width: cardWidth, height: 34)
            }

            // Older cards sit compactly above the newest primary card so everything stays reachable.
            ForEach(state.items.dropFirst().reversed()) { item in
                QuickOverlayCompactCardView(
                    item: item,
                    cardWidth: cardWidth,
                    onPreview: { onPreview(item.id) },
                    onEdit: { onDismissItem(item.id); item.onEdit() },
                    onPin: { onDismissItem(item.id); item.onPin() },
                    onDragDelivered: { if !item.isPinnedOpen { onDismissItem(item.id) } },
                    onClose: { onDismissItem(item.id) }
                )
            }

            if let newest = state.items.first {
                QuickOverlayPrimaryCardView(
                    item: newest,
                    cardWidth: cardWidth,
                    onLabelEditingChanged: onLabelEditingChanged,
                    onLabelCommitted: onLabelCommitted,
                    onTogglePinOpen: { onTogglePinOpen(newest.id) },
                    onPreview: { onPreview(newest.id) },
                    onDragDelivered: {
                        if !newest.isPinnedOpen { onDismissItem(newest.id) }
                    },
                    onEdit: { onDismissItem(newest.id); newest.onEdit() },
                    onPin: { onDismissItem(newest.id); newest.onPin() },
                    onStash: { newest.onStash(); onDismissItem(newest.id) },
                    onOCR: { onDismissItem(newest.id); newest.onOCR() },
                    onClose: { onDismissItem(newest.id) }
                )
            }
        }
        .onHover(perform: onHoverChanged)
    }
}

private struct QuickOverlayCompactCardView: View {
    let item: QuickOverlayItem
    let cardWidth: CGFloat
    let onPreview: () -> Void
    let onEdit: () -> Void
    let onPin: () -> Void
    let onDragDelivered: () -> Void
    let onClose: () -> Void

    @State private var hovered = false

    var body: some View {
        AirFloatingChrome(cornerRadius: 13, padding: 8) {
            HStack(spacing: 10) {
                DraggableThumbnailView(image: item.image, fileURL: item.fileURL, onPreview: onPreview, onDragDelivered: onDragDelivered)
                    .frame(width: 82, height: 58)
                    .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .strokeBorder(hovered ? AirTheme.glacialBlue.opacity(0.65) : Color.primary.opacity(0.12), lineWidth: 1)
                    )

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
        .frame(width: cardWidth, height: 76)
        .onHover { flag in
            withAnimation(AirTheme.gentleEase) { hovered = flag }
        }
    }
}

private struct QuickOverlayPrimaryCardView: View {
    let item: QuickOverlayItem
    let cardWidth: CGFloat
    let onLabelEditingChanged: (Bool) -> Void
    let onLabelCommitted: () -> Void
    let onTogglePinOpen: () -> Void
    let onPreview: () -> Void
    let onDragDelivered: () -> Void
    let onEdit: () -> Void
    let onPin: () -> Void
    let onStash: () -> Void
    let onOCR: () -> Void
    let onClose: () -> Void

    @Environment(\.colorScheme) private var scheme
    @State private var hovered = false
    @State private var labelDraft = ""
    @State private var savedPreview: String?
    @FocusState private var labelFocused: Bool

    var body: some View {
        let height: CGFloat = item.kitContext != nil ? 248 : 194
        AirFloatingChrome(cornerRadius: 15, padding: 10) {
            VStack(spacing: 8) {
                ZStack(alignment: .topTrailing) {
                    ZStack(alignment: .bottomLeading) {
                        DraggableThumbnailView(image: item.image, fileURL: item.fileURL, onPreview: onPreview, onDragDelivered: onDragDelivered)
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
                    AirIconButton(icon: "slider.horizontal.3", title: L10n.t("编辑", "Edit"), size: CGSize(width: 26, height: 26), action: onEdit)
                    AirIconButton(icon: "pin", title: L10n.t("置顶", "Pin"), size: CGSize(width: 26, height: 26), action: onPin)
                    AirIconButton(icon: "tray.and.arrow.down", title: L10n.t("收纳到晾衣架", "Save to Stash"), size: CGSize(width: 26, height: 26), action: onStash)
                    AirIconButton(icon: "text.viewfinder", title: L10n.t("识别文字", "OCR Text"), size: CGSize(width: 26, height: 26), action: onOCR)
                }

                if let kitContext = item.kitContext {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 5) {
                            AirLiveDot(color: .green, size: 6, pulsing: false)
                            Text(L10n.t("已入「\(kitContext.kitName)」#\(String(format: "%02d", kitContext.position))", "In \"\(kitContext.kitName)\" #\(String(format: "%02d", kitContext.position))"))
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(AirTheme.floatingInk(scheme).opacity(0.85))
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
        .frame(width: cardWidth, height: height)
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

/// AppKit NSDraggingSource thumbnail enabling direct file drag into browsers, IM, Finder, or Terminal.
private struct DraggableThumbnailView: NSViewRepresentable {
    let image: CGImage
    let fileURL: URL
    let onPreview: () -> Void
    let onDragDelivered: () -> Void

    func makeNSView(context: Context) -> DraggableImageNSView {
        DraggableImageNSView(image: image, fileURL: fileURL, onPreview: onPreview, onDragDelivered: onDragDelivered)
    }

    func updateNSView(_ nsView: DraggableImageNSView, context: Context) {
        nsView.update(image: image, fileURL: fileURL, onPreview: onPreview, onDragDelivered: onDragDelivered)
    }
}

@MainActor
private final class DraggableImageNSView: NSView, NSDraggingSource {
    private var cgImage: CGImage
    private var fileURL: URL
    private var onPreview: () -> Void
    private var onDragDelivered: () -> Void
    private var dragStart: CGPoint?

    init(image: CGImage, fileURL: URL, onPreview: @escaping () -> Void, onDragDelivered: @escaping () -> Void) {
        self.cgImage = image
        self.fileURL = fileURL
        self.onPreview = onPreview
        self.onDragDelivered = onDragDelivered
        super.init(frame: .zero)
        toolTip = L10n.t("拖动发送，点选后按空格预览", "Drag to send, or click and press Space to preview")
    }

    required init?(coder: NSCoder) { nil }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var acceptsFirstResponder: Bool { true }

    func update(image: CGImage, fileURL: URL, onPreview: @escaping () -> Void, onDragDelivered: @escaping () -> Void) {
        self.cgImage = image
        self.fileURL = fileURL
        self.onPreview = onPreview
        self.onDragDelivered = onDragDelivered
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.black.withAlphaComponent(0.14).setFill()
        bounds.fill()
        let imgW = CGFloat(cgImage.width)
        let imgH = CGFloat(cgImage.height)
        let fit = min(bounds.width / max(1, imgW), bounds.height / max(1, imgH))
        let drawW = imgW * fit
        let drawH = imgH * fit
        let rect = CGRect(x: bounds.midX - drawW / 2, y: bounds.midY - drawH / 2, width: drawW, height: drawH)
        NSImage(cgImage: cgImage, size: rect.size).draw(in: rect)
    }

    override func mouseDown(with event: NSEvent) {
        dragStart = convert(event.locationInWindow, from: nil)
    }

    override func mouseUp(with event: NSEvent) {
        guard dragStart != nil else { return }
        dragStart = nil
        window?.makeKey()
        window?.makeFirstResponder(self)
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 49, event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty {
            onPreview()
        } else {
            super.keyDown(with: event)
        }
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start = dragStart else { return }
        let current = convert(event.locationInWindow, from: nil)
        guard hypot(current.x - start.x, current.y - start.y) >= 4 else { return }
        dragStart = nil

        let draggingItem = NSDraggingItem(pasteboardWriter: fileURL as NSURL)
        let preview = NSImage(cgImage: cgImage, size: bounds.size)
        draggingItem.setDraggingFrame(bounds, contents: preview)
        beginDraggingSession(with: [draggingItem], event: event, source: self)
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        .copy
    }

    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        if operation != [] {
            onDragDelivered()
        }
    }
}
