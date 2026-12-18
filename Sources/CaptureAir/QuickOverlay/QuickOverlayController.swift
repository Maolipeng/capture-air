import AppKit
import CaptureAirCore
import Observation
import SwiftUI

@MainActor
private final class QuickOverlayPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

@MainActor
final class QuickOverlayController {
    private var panel: QuickOverlayPanel?
    private var visibilityGeneration = 0
    private let previewWindow = QuickOverlayPreviewWindow()
    private var dismissTask: Task<Void, Never>?
    private var isHovering = false
    private var isEditingLabel = false
    private var draggingItems: Set<UUID> = []
    private var menuItemID: UUID?
    private let stackState = QuickOverlayStackState()
    private let preferences: AppPreferences
    private let feedback: CaptureFeedback
    private var currentScreenID: CGDirectDisplayID?
    private var currentScreenVisibleFrame: CGRect = CGRect(x: 0, y: 0, width: 1280, height: 800)

    init(preferences: AppPreferences, feedback: CaptureFeedback) {
        self.preferences = preferences
        self.feedback = feedback
        observeDismissDuration()
    }

    func present(
        mediaKind: QuickOverlayMediaKind = .image,
        image: CGImage,
        dragFile: QuickOverlayDragFile,
        subtitle: String,
        kitContext: QuickOverlayKitContext? = nil,
        pendingReceipt: CaptureDeliveryReceipt? = nil,
        onEdit: @escaping () -> Void,
        onPin: (() -> Void)? = nil,
        onStash: (() -> Bool)? = nil,
        onCopy: @escaping () -> Bool,
        onSave: @escaping () -> Void = {},
        onOCR: (() -> Void)? = nil,
        onEvidence: (() -> Void)? = nil
    ) {
        dismissTask?.cancel()
        isEditingLabel = false

        let screen = NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main
        currentScreenID = screen.flatMap { ScreenCapture.displayID(for: $0) }
        currentScreenVisibleFrame = screen?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1280, height: 800)

        let item = QuickOverlayItem(
            mediaKind: mediaKind,
            image: image,
            dragFile: dragFile,
            subtitle: subtitle,
            kitContext: kitContext,
            pendingReceipt: pendingReceipt,
            onEdit: onEdit,
            onPin: onPin,
            onStash: onStash,
            onOCR: onOCR,
            onEvidence: onEvidence,
            onCopy: onCopy,
            onSave: onSave
        )
        stackState.push(item)
        resizePanel()
        scheduleDismiss(for: .present)
    }

    func screenParametersDidChange() {
        guard !stackState.items.isEmpty, let screen = NSScreen.captureScreen(preferred: currentScreenID) else { return }
        currentScreenID = ScreenCapture.displayID(for: screen)
        currentScreenVisibleFrame = screen.visibleFrame
        previewWindow.reposition(on: currentScreenVisibleFrame)
        resizePanel()
    }

    func dismissItem(id: UUID) {
        stackState.remove(id)
        if stackState.items.isEmpty {
            dismiss()
        } else {
            resizePanel()
            if !isHovering && !isEditingLabel {
                scheduleDismiss(for: .resume)
            }
        }
    }

    func stashAll() {
        let currentItems = stackState.items
        var failed = 0
        for item in currentItems {
            guard let onStash = item.onStash else { continue }
            if onStash() { stackState.remove(item.id) }
            else {
                item.isPinnedOpen = true
                failed += 1
            }
        }
        if stackState.items.isEmpty { dismiss() }
        else {
            resizePanel()
            if failed > 0 {
                feedback.showToast(L10n.t("有 \(failed) 项收纳失败，已保留，可重试", "Kept \(failed) failed items for retry"))
            }
        }
    }

    func dismiss() {
        previewWindow.close()
        dismissTask?.cancel()
        dismissTask = nil
        isEditingLabel = false
        isHovering = false
        draggingItems.removeAll()
        menuItemID = nil
        visibilityGeneration += 1
        let gen = visibilityGeneration
        guard let panel, panel.isVisible else {
            stackState.removeAll()
            panel?.orderOut(nil)
            return
        }
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            stackState.removeAll()
            panel.orderOut(nil)
            panel.alphaValue = 1
            return
        }
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.16
            ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
            panel.animator().alphaValue = 0
        }, completionHandler: { [weak self] in
            Task { @MainActor in
                guard let self, self.visibilityGeneration == gen else { return }
                self.stackState.removeAll()
                panel.orderOut(nil)
                panel.alphaValue = 1
            }
        })
    }

    private func resizePanel() {
        visibilityGeneration += 1
        let size = CGSize(width: QuickOverlayLayout.cardWidth, height: QuickOverlayLayout.panelHeight(for: stackState.items))
        let rect = CapturePanelPlacement.clamped(CGRect(
            x: currentScreenVisibleFrame.maxX - size.width - 18,
            y: currentScreenVisibleFrame.minY + 18,
            width: size.width,
            height: size.height
        ), to: currentScreenVisibleFrame)

        let p = ensurePanel(initialRect: rect)
        let wasVisible = p.isVisible && p.alphaValue > 0.05
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        if let host = p.contentView {
            host.frame = CGRect(origin: .zero, size: size)
        }
        if reduceMotion {
            p.alphaValue = 1
            p.setFrame(rect, display: true)
            p.orderFrontRegardless()
        } else if !wasVisible {
            let startRect = rect.offsetBy(dx: 14, dy: 0)
            p.setFrame(startRect, display: true)
            p.alphaValue = 0
            p.orderFrontRegardless()
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.20
                ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
                p.animator().setFrame(rect, display: true)
                p.animator().alphaValue = 1
            }
        } else {
            p.alphaValue = 1
            p.orderFrontRegardless()
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.18
                ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
                p.animator().setFrame(rect, display: true)
            }
        }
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
            onHoverChanged: { [weak self] hovering in
                guard let self else { return }
                self.isHovering = hovering
                if !hovering && !self.isEditingLabel {
                    self.scheduleDismiss(for: .resume)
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
            onDragDelivered: { [weak self] id in self?.finishDrag(id: id) },
            onDragChanged: { [weak self] id, dragging in
                guard let self else { return }
                if dragging {
                    draggingItems.insert(id)
                } else {
                    draggingItems.remove(id)
                }
                scheduleDismiss(for: .resume)
            },
            onMenuChanged: { [weak self] id, showing in
                guard let self else { return }
                if showing {
                    menuItemID = id
                } else if menuItemID == id {
                    menuItemID = nil
                }
                scheduleDismiss(for: .resume)
            },
            onTogglePinOpen: { [weak self] id in
                guard let self, let item = self.stackState.item(id: id) else { return }
                item.isPinnedOpen.toggle()
                if item.isPinnedOpen {
                    self.dismissTask?.cancel()
                } else if !self.isHovering && !self.isEditingLabel && !self.hasAnyPinnedOpenItem {
                    self.scheduleDismiss(for: .resume)
                }
            },
            onReviewSave: { [weak self] receipt in self?.feedback.showCaptureReceipt(receipt, focus: true) },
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

    private func finishDrag(id: UUID) {
        let item = stackState.item(id: id)
        feedback.showToast(item?.mediaKind.droppedToast ?? L10n.t("已拖放截图", "Screenshot dropped"))
        guard let item, !item.isPinnedOpen else { return }
        dismissItem(id: id)
    }

    private func previewItem(id: UUID) {
        guard let item = stackState.item(id: id) else { return }
        dismissTask?.cancel()
        previewWindow.onClose = { [weak self] in self?.scheduleDismiss(for: .resume) }
        switch item.mediaKind {
        case .video:
            previewWindow.present(videoURL: item.dragFile.url, subtitle: item.subtitle, on: currentScreenVisibleFrame)
        case .image, .gif:
            previewWindow.present(image: item.image, on: currentScreenVisibleFrame)
        }
    }

    private enum DismissTrigger {
        case present
        case resume
    }

    private func observeDismissDuration() {
        withObservationTracking {
            _ = preferences.quickOverlayDuration
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                self.observeDismissDuration()
                self.scheduleDismiss(for: .present)
            }
        }
    }

    private func scheduleDismiss(for trigger: DismissTrigger) {
        let base = preferences.quickOverlayDuration.rawValue
        let delay: Double = switch trigger {
        case .present:
            stackState.items.count > 1 ? base + 3.0 : base
        case .resume:
            max(4.5, stackState.items.count > 1 ? base * 0.75 : base * 0.6)
        }
        scheduleDismiss(delay: delay)
    }

    private func scheduleDismiss(delay: Double) {
        dismissTask?.cancel()
        dismissTask = nil
        let duration = preferences.quickOverlayDuration
        guard duration != .manual, !stackState.items.isEmpty, !isHovering, !isEditingLabel,
              draggingItems.isEmpty, menuItemID == nil,
              !hasAnyPinnedOpenItem, !previewWindow.isVisible else { return }
        dismissTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard let self, !Task.isCancelled, self.preferences.quickOverlayDuration == duration,
                  !self.isHovering, !self.isEditingLabel, self.draggingItems.isEmpty, self.menuItemID == nil,
                  !self.hasAnyPinnedOpenItem, !self.previewWindow.isVisible else { return }
            self.dismiss()
        }
    }
}
