import AppKit
import CaptureAirCore
import Observation
import SwiftUI

private final class CaptureReceiptPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { !styleMask.contains(.nonactivatingPanel) }
    var onEscape: (() -> Void)?
    var routeKey: ((NSEvent) -> Bool)?

    override func cancelOperation(_ sender: Any?) { onEscape?() }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, routeKey?(event) == true { return }
        super.sendEvent(event)
    }
}

@MainActor
@Observable
final class CaptureFeedback {
    enum CountdownKind {
        case capture
        case recording

        func message(seconds: Int) -> String {
            switch self {
            case .capture: L10n.t("\(seconds) 秒后截图…", "Capturing in \(seconds)s…")
            case .recording: L10n.t("\(seconds) 秒后开始录屏…", "Recording in \(seconds)s…")
            }
        }
    }

    private(set) var countdownSeconds: Int?
    private(set) var countdownKind: CountdownKind = .capture
    private(set) var activeReceipt: CaptureDeliveryReceipt?
    private(set) var pendingReceipts: [CaptureDeliveryReceipt] = []
    private var expandedPendingReceipts = false
    private var keyboardPendingID: UUID?
    private var routesPendingReturn = false
    @ObservationIgnored private var countdownTask: Task<Void, Never>?
    @ObservationIgnored private var countdownPanel: NSPanel?
    @ObservationIgnored private var countdownGeneration = 0
    @ObservationIgnored private var toastTask: Task<Void, Never>?
    @ObservationIgnored private var toastPanel: NSPanel?
    @ObservationIgnored private var toastGeneration = 0
    @ObservationIgnored private var passiveReceiptPanel: CaptureReceiptPanel?
    @ObservationIgnored private var keyboardReceiptPanel: CaptureReceiptPanel?
    @ObservationIgnored private var receiptScreenID: CGDirectDisplayID?
    @ObservationIgnored private weak var receiptReturnWindow: NSWindow?
    @ObservationIgnored private weak var receiptReturnResponder: NSResponder?
    @ObservationIgnored private var receiptReturnApp: NSRunningApplication?
    @ObservationIgnored private var receiptDismissTask: Task<Void, Never>?
    private var keyboardReceipt = false
    private var receiptPanel: CaptureReceiptPanel? { keyboardReceipt ? keyboardReceiptPanel : passiveReceiptPanel }

    func startCountdown(
        seconds: Int,
        kind: CountdownKind = .capture,
        on visibleFrame: CGRect? = nil,
        onElapsed: @escaping @MainActor () -> Void
    ) {
        cancelCountdown()
        guard seconds > 0 else {
            onElapsed()
            return
        }

        countdownKind = kind
        countdownSeconds = seconds
        showCountdownHUD(on: visibleFrame)
        countdownTask = Task { @MainActor [weak self] in
            for remaining in stride(from: seconds, through: 1, by: -1) {
                guard let self, !Task.isCancelled else { return }
                self.countdownSeconds = remaining
                try? await Task.sleep(for: .seconds(1))
            }
            guard let self, !Task.isCancelled else { return }
            self.dismissCountdownHUD()
            self.countdownSeconds = nil
            self.countdownTask = nil
            onElapsed()
        }
    }

    func cancelCountdown() {
        countdownTask?.cancel()
        countdownTask = nil
        countdownSeconds = nil
        dismissCountdownHUD()
    }

    private func showCountdownHUD(on visibleFrame: CGRect?) {
        let visible = visibleFrame
            ?? (NSScreen.captureMouseScreen ?? NSScreen.main)?.visibleFrame
            ?? CGRect(x: 0, y: 0, width: 1280, height: 800)
        let size = CGSize(width: 224, height: 56)
        let rect = CGRect(x: visible.midX - size.width / 2, y: visible.maxY - size.height - 44, width: size.width, height: size.height)

        let panel = countdownPanel ?? {
            let p = NSPanel(contentRect: rect, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            p.backgroundColor = .clear
            p.isOpaque = false
            p.hasShadow = true
            p.ignoresMouseEvents = true
            p.hidesOnDeactivate = false
            p.level = AirTheme.WindowPriority.hud
            p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
            let host = NSHostingView(rootView: CountdownHUDView(feedback: self))
            host.sizingOptions = []
            host.frame = CGRect(origin: .zero, size: size)
            p.contentView = host
            countdownPanel = p
            return p
        }()
        panel.contentView?.frame = CGRect(origin: .zero, size: size)
        panel.setFrame(rect, display: true)
        countdownGeneration += 1
        Self.presentFading(panel)
    }

    private func dismissCountdownHUD() {
        guard let panel = countdownPanel, panel.isVisible else { return }
        countdownGeneration += 1
        let gen = countdownGeneration
        Self.dismissFading(panel) { [weak self] in
            self?.countdownGeneration == gen
        }
    }

    func showToast(_ message: String, revealURL: URL? = nil) {
        toastTask?.cancel()
        toastGeneration += 1
        let screen = NSScreen.captureMouseScreen ?? NSScreen.main
        let visible = screen?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1280, height: 800)
        let view = NSHostingView(rootView:
            AirFloatingChrome(cornerRadius: 22, padding: 9, readable: true) {
                HStack(spacing: 7) {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(AirTheme.glacialBlue)
                        .font(.system(size: 13))
                    Text(message)
                        .font(.system(size: 12.5, weight: .medium))
                        .lineLimit(1)
                    if let revealURL {
                        Button { [weak self] in
                            NSWorkspace.shared.activateFileViewerSelecting([revealURL])
                            self?.dismissToast()
                        } label: {
                            Label(L10n.t("在 Finder 中显示", "Show in Finder"), systemImage: "folder")
                        }
                        .controlSize(.small)
                    }
                }
                .padding(.horizontal, 8)
            }
        )
        view.sizingOptions = []
        let size = view.fittingSize
        view.frame = CGRect(origin: .zero, size: size)
        let rect = CGRect(x: visible.midX - size.width / 2, y: visible.minY + 64, width: size.width, height: size.height)
        let panel = toastPanel ?? {
            let p = NSPanel(contentRect: rect, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            p.backgroundColor = .clear
            p.isOpaque = false
            p.hasShadow = true
            p.hidesOnDeactivate = false
            p.level = AirTheme.WindowPriority.hud
            p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
            toastPanel = p
            return p
        }()
        let wasVisible = panel.isVisible
        panel.ignoresMouseEvents = revealURL == nil
        panel.setFrame(rect, display: true)
        panel.contentView = view
        if wasVisible {
            panel.alphaValue = 1
            panel.orderFrontRegardless()
        } else {
            Self.presentFading(panel)
        }

        toastTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(revealURL == nil ? 1.8 : 6))
            guard let self, !Task.isCancelled else { return }
            self.dismissToast()
        }
    }

    private func dismissToast() {
        toastTask?.cancel()
        toastTask = nil
        guard let panel = toastPanel, panel.isVisible else { return }
        toastGeneration += 1
        let gen = toastGeneration
        Self.dismissFading(panel) { [weak self] in
            self?.toastGeneration == gen
        }
    }

    private static var reduceMotion: Bool {
        NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    }

    private static func presentFading(_ panel: NSPanel) {
        guard !reduceMotion else {
            panel.alphaValue = 1
            panel.orderFrontRegardless()
            return
        }
        panel.alphaValue = 0
        panel.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.16
            ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
            panel.animator().alphaValue = 1
        }
    }

    private static func dismissFading(_ panel: NSPanel, shouldOrderOut: @escaping @MainActor () -> Bool) {
        guard !reduceMotion else {
            panel.orderOut(nil)
            panel.alphaValue = 1
            return
        }
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.16
            ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
            panel.animator().alphaValue = 0
        }, completionHandler: {
            Task { @MainActor in
                guard shouldOrderOut() else { return }
                panel.orderOut(nil)
                panel.alphaValue = 1
            }
        })
    }

    func showCaptureReceipt(_ receipt: CaptureDeliveryReceipt, focus: Bool = false) {
        receiptDismissTask?.cancel()
        trackPendingReceipt(receipt, newest: true)
        activeReceipt = receipt
        expandedPendingReceipts = false
        if focus { prepareReceiptFocus() }
        renderReceiptPanel(reposition: true, requestFocus: focus)
        if !receipt.hasWarning {
            receiptDismissTask = Task { [weak self] in
                try? await Task.sleep(for: .seconds(5))
                guard !Task.isCancelled else { return }
                self?.dismissReceipt()
            }
        }
    }

    func screenParametersDidChange() {
        guard let panel = receiptPanel, panel.isVisible else { return }
        panel.setFrameOrigin(receiptFrame(for: panel.frame.size, reposition: false).origin)
    }

    func restorePendingReceipts(_ receipts: [CaptureDeliveryReceipt]) {
        for receipt in receipts { trackPendingReceipt(receipt, newest: false) }
        if activeReceipt == nil, !pendingReceipts.isEmpty { renderReceiptPanel() }
    }

    private func trackPendingReceipt(_ receipt: CaptureDeliveryReceipt, newest: Bool) {
        guard receipt.canRetry, !pendingReceipts.contains(where: { $0.id == receipt.id }) else { return }
        pendingReceipts.insert(receipt, at: newest ? 0 : pendingReceipts.endIndex)
        receipt.onSaveRecovered = { [weak self, id = receipt.id] in
            self?.pendingReceipts.removeAll { $0.id == id }
            self?.renderReceiptPanel()
        }
    }

    private func receiptFrame(for size: CGSize, reposition: Bool) -> CGRect {
        let screen = NSScreen.captureScreen(preferred: reposition ? nil : receiptScreenID)
        receiptScreenID = screen.flatMap { ScreenCapture.displayID(for: $0) }
        let visible = screen?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1280, height: 800)
        return CapturePanelPlacement.clamped(
            CGRect(x: visible.midX - size.width / 2, y: visible.minY + 68, width: size.width, height: size.height), to: visible
        )
    }

    private func renderReceiptPanel(reposition: Bool = false, requestFocus: Bool = false) {
        guard activeReceipt != nil || !pendingReceipts.isEmpty else {
            receiptPanel?.orderOut(nil)
            receiptPanel?.contentView = nil
            expandedPendingReceipts = false
            releaseReceiptFocus()
            return
        }
        let host = NSHostingView(rootView: receiptPanelContent)
        host.sizingOptions = []
        let rect = receiptFrame(for: host.fittingSize, reposition: reposition)
        host.frame = CGRect(origin: .zero, size: rect.size)
        let panel = receiptPanel ?? {
            let mask: NSWindow.StyleMask = keyboardReceipt ? [.borderless] : [.borderless, .nonactivatingPanel]
            let panel = CaptureReceiptPanel(contentRect: rect, styleMask: mask, backing: .buffered, defer: false)
            panel.backgroundColor = .clear
            panel.isOpaque = false
            panel.hasShadow = true
            panel.hidesOnDeactivate = false
            panel.level = AirTheme.WindowPriority.hud
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
            panel.becomesKeyOnlyIfNeeded = true
            panel.onEscape = { [weak self] in self?.dismissReceipt() }
            panel.routeKey = { [weak self] in self?.handlePendingKey($0) == true }
            if keyboardReceipt { keyboardReceiptPanel = panel }
            else { passiveReceiptPanel = panel }
            return panel
        }()
        let wasVisible = panel.isVisible
        panel.setFrame(rect, display: true)
        panel.contentView = host
        if keyboardReceipt, requestFocus || panel.isKeyWindow {
            panel.alphaValue = 1
            panel.becomesKeyOnlyIfNeeded = false
            AirTheme.presentWindow(panel, level: AirTheme.WindowPriority.hud, joinAllSpaces: true)
        } else if wasVisible {
            panel.alphaValue = 1
            panel.orderFrontRegardless()
        } else {
            Self.presentFading(panel)
        }
    }

    @ViewBuilder
    private var receiptPanelContent: some View {
        if let activeReceipt {
            CaptureDeliveryReceiptView(
                receipt: activeReceipt,
                keyboardNavigation: keyboardReceipt,
                showPending: pendingReceipts.contains { $0.id != activeReceipt.id } ? { [weak self] in
                    self?.showPendingReceipts()
                } : nil,
                close: { [weak self] in self?.dismissReceipt() }
            )
        } else {
            PendingCaptureReceiptsView(
                receipts: pendingReceipts, expanded: expandedPendingReceipts,
                keyboardNavigation: keyboardReceipt,
                keyboardSelection: Binding(get: { [weak self] in self?.keyboardPendingID }, set: { [weak self] in
                    self?.keyboardPendingID = $0
                }),
                toggle: { [weak self] in
                    guard let self else { return }
                    if expandedPendingReceipts { dismissReceipt() }
                    else { showPendingReceipts() }
                },
                open: { [weak self] in self?.showCaptureReceipt($0, focus: true) },
                remove: { [weak self] receipt in
                    guard let self, !receipt.isRetrying else { return }
                    Task {
                        do {
                            try await receipt.discardRetry()
                            pendingReceipts.removeAll { $0.id == receipt.id }
                            renderReceiptPanel()
                        } catch is CancellationError {
                        } catch {
                            Self.showAlert(L10n.t("无法移出待保存截图", "Couldn’t Remove Pending Screenshot"),
                                           MediaExportFile.failureMessage(error))
                        }
                    }
                }
            )
        }
    }

    private func dismissReceipt() {
        receiptDismissTask?.cancel()
        activeReceipt = nil
        expandedPendingReceipts = false
        releaseReceiptFocus()
        renderReceiptPanel()
    }

    private func releaseReceiptFocus() {
        guard keyboardReceipt else { return }
        let shouldRestoreFocus = NSApp.isActive && (NSApp.keyWindow == nil || NSApp.keyWindow === keyboardReceiptPanel)
        keyboardReceiptPanel?.orderOut(nil)
        keyboardReceiptPanel?.contentView = nil
        keyboardReceipt = false
        if shouldRestoreFocus {
            if let window = receiptReturnWindow, window.isVisible {
                window.makeKey()
                window.makeFirstResponder(receiptReturnResponder)
            } else {
                receiptReturnApp?.activate()
            }
        }
        receiptReturnWindow = nil
        receiptReturnResponder = nil
        receiptReturnApp = nil
    }

    func showPendingReceipts() {
        guard !pendingReceipts.isEmpty else { return }
        receiptDismissTask?.cancel()
        prepareReceiptFocus()
        activeReceipt = nil
        expandedPendingReceipts = true
        keyboardPendingID = pendingReceipts.first?.id
        routesPendingReturn = true
        renderReceiptPanel(requestFocus: true)
    }

    private func handlePendingKey(_ event: NSEvent) -> Bool {
        guard expandedPendingReceipts, keyboardReceipt, !pendingReceipts.isEmpty,
              event.modifierFlags.intersection([.command, .option, .control]).isEmpty else { return false }
        let index = pendingReceipts.firstIndex(where: { $0.id == keyboardPendingID }) ?? 0
        switch event.keyCode {
        case 48:
            routesPendingReturn = false
            keyboardPendingID = nil
            return false
        case 125, 126:
            routesPendingReturn = true
            let next = index + (event.keyCode == 125 ? 1 : -1)
            keyboardPendingID = pendingReceipts[min(max(0, next), pendingReceipts.count - 1)].id
            return true
        case 36, 76:
            guard routesPendingReturn else { return false }
            let selected = pendingReceipts[index]
            DispatchQueue.main.async { [weak self] in self?.showCaptureReceipt(selected, focus: true) }
            return true
        default:
            return false
        }
    }

    private func prepareReceiptFocus() {
        if !keyboardReceipt {
            receiptReturnWindow = NSApp.keyWindow
            receiptReturnResponder = NSApp.keyWindow?.firstResponder
            let front = NSWorkspace.shared.frontmostApplication
            if front?.isEqual(NSRunningApplication.current) == false { receiptReturnApp = front }
            passiveReceiptPanel?.orderOut(nil)
            passiveReceiptPanel?.contentView = nil
        }
        keyboardReceipt = true
    }

    static func showAlert(_ title: String, _ message: String) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = title
        alert.informativeText = message
        alert.addButton(withTitle: L10n.t("好", "OK"))
        AirTheme.runAlert(alert)
    }
}

private struct CountdownHUDView: View {
    let feedback: CaptureFeedback

    var body: some View {
        let seconds = feedback.countdownSeconds ?? 0
        AirFloatingChrome(cornerRadius: 24, padding: 10, readable: true) {
            HStack(spacing: 10) {
                AirLiveDot(color: feedback.countdownKind == .recording ? .red : AirTheme.glacialBlue, pulsing: true)
                Text(feedback.countdownKind.message(seconds: seconds))
                    .font(.system(size: 14, weight: .semibold, design: .rounded).monospacedDigit())
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(width: 224, height: 56)
    }
}
