import AppKit
import CaptureAirCore
import Observation
import SwiftUI

@MainActor
@Observable
final class CaptureFeedback {
    private(set) var countdownSeconds: Int?
    private(set) var activeReceipt: CaptureDeliveryReceipt?
    private(set) var pendingReceipts: [CaptureDeliveryReceipt] = []
    private var expandedPendingReceipts = false
    @ObservationIgnored private var countdownTask: Task<Void, Never>?
    @ObservationIgnored private var countdownPanel: NSPanel?
    @ObservationIgnored private var toastTask: Task<Void, Never>?
    @ObservationIgnored private var toastPanel: NSPanel?
    @ObservationIgnored private var receiptPanel: NSPanel?
    @ObservationIgnored private var receiptDismissTask: Task<Void, Never>?

    func startCountdown(seconds: Int, onElapsed: @escaping @MainActor () -> Void) {
        cancelCountdown()
        guard seconds > 0 else {
            onElapsed()
            return
        }

        countdownSeconds = seconds
        showCountdownHUD(seconds: seconds)
        countdownTask = Task { @MainActor [weak self] in
            for remaining in stride(from: seconds, through: 1, by: -1) {
                guard let self, !Task.isCancelled else { return }
                if self.countdownSeconds != remaining {
                    self.countdownSeconds = remaining
                    self.showCountdownHUD(seconds: remaining)
                }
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

    private func showCountdownHUD(seconds: Int) {
        let screen = NSScreen.captureMouseScreen ?? NSScreen.main
        let visible = screen?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1280, height: 800)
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
            countdownPanel = p
            return p
        }()
        panel.setFrame(rect, display: true)
        panel.contentView = NSHostingView(rootView:
            AirFloatingChrome(cornerRadius: 24, padding: 10) {
                HStack(spacing: 10) {
                    AirLiveDot(color: AirTheme.glacialBlue, pulsing: true)
                    Text(L10n.t("\(seconds) 秒后截图…", "Capturing in \(seconds)s…"))
                        .font(.system(size: 14, weight: .semibold, design: .rounded).monospacedDigit())
                }
                .padding(.horizontal, 8)
            }
        )
        panel.orderFrontRegardless()
    }

    private func dismissCountdownHUD() {
        countdownPanel?.orderOut(nil)
    }

    func showToast(_ message: String, revealURL: URL? = nil) {
        toastTask?.cancel()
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
                            self?.toastPanel?.orderOut(nil)
                        } label: {
                            Label(L10n.t("在 Finder 中显示", "Show in Finder"), systemImage: "folder")
                        }
                        .controlSize(.small)
                    }
                }
                .padding(.horizontal, 8)
            }
        )
        let size = view.fittingSize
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
        panel.ignoresMouseEvents = revealURL == nil
        panel.setFrame(rect, display: true)
        panel.contentView = view
        panel.orderFrontRegardless()

        toastTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(revealURL == nil ? 1.8 : 6))
            guard let self, !Task.isCancelled else { return }
            self.toastPanel?.orderOut(nil)
        }
    }

    func showCaptureReceipt(_ receipt: CaptureDeliveryReceipt) {
        receiptDismissTask?.cancel()
        if receipt.canRetry, !pendingReceipts.contains(where: { $0.id == receipt.id }) {
            pendingReceipts.insert(receipt, at: 0)
            receipt.onSaveRecovered = { [weak self, id = receipt.id] in
                self?.pendingReceipts.removeAll { $0.id == id }
                self?.renderReceiptPanel()
            }
        }
        activeReceipt = receipt
        expandedPendingReceipts = false
        renderReceiptPanel(reposition: true)
        if !receipt.hasWarning {
            receiptDismissTask = Task { [weak self] in
                try? await Task.sleep(for: .seconds(5))
                guard !Task.isCancelled else { return }
                self?.dismissReceipt()
            }
        }
    }

    private func renderReceiptPanel(reposition: Bool = false) {
        guard activeReceipt != nil || !pendingReceipts.isEmpty else {
            receiptPanel?.orderOut(nil)
            receiptPanel?.contentView = nil
            expandedPendingReceipts = false
            return
        }
        let currentScreen = reposition ? nil : receiptPanel?.screen
        let visible = (currentScreen ?? NSScreen.captureMouseScreen ?? NSScreen.main)?.visibleFrame
            ?? CGRect(x: 0, y: 0, width: 1280, height: 800)
        let host = NSHostingView(rootView: receiptPanelContent)
        let size = host.fittingSize
        let rect = CGRect(x: visible.midX - size.width / 2, y: visible.minY + 68, width: size.width, height: size.height)
        let panel = receiptPanel ?? {
            let panel = NSPanel(contentRect: rect, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            panel.backgroundColor = .clear
            panel.isOpaque = false
            panel.hasShadow = true
            panel.hidesOnDeactivate = false
            panel.level = AirTheme.WindowPriority.hud
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
            receiptPanel = panel
            return panel
        }()
        panel.setFrame(rect, display: true)
        panel.contentView = host
        panel.orderFrontRegardless()
    }

    @ViewBuilder
    private var receiptPanelContent: some View {
        if let activeReceipt {
            CaptureDeliveryReceiptView(
                receipt: activeReceipt,
                showPending: pendingReceipts.contains { $0.id != activeReceipt.id } ? { [weak self] in
                    self?.showPendingReceipts()
                } : nil,
                close: { [weak self] in self?.dismissReceipt() }
            )
        } else {
            PendingCaptureReceiptsView(
                receipts: pendingReceipts, expanded: expandedPendingReceipts,
                toggle: { [weak self] in
                    guard let self else { return }
                    expandedPendingReceipts.toggle()
                    renderReceiptPanel()
                },
                open: { [weak self] in self?.showCaptureReceipt($0) },
                remove: { [weak self] receipt in
                    guard let self, !receipt.isRetrying else { return }
                    receipt.discardRetry()
                    pendingReceipts.removeAll { $0.id == receipt.id }
                    renderReceiptPanel()
                }
            )
        }
    }

    private func dismissReceipt() {
        receiptDismissTask?.cancel()
        activeReceipt = nil
        expandedPendingReceipts = false
        renderReceiptPanel()
    }

    private func showPendingReceipts() {
        receiptDismissTask?.cancel()
        activeReceipt = nil
        expandedPendingReceipts = true
        renderReceiptPanel()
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
