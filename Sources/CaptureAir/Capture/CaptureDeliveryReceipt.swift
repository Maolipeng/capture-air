import AppKit
import CaptureAirCore
import Observation
import SwiftUI

@MainActor
@Observable
final class CaptureDeliveryReceipt {
    let dimensions: String
    let copied: Bool
    let archived: Bool
    let archiveError: String?
    let warning: String?
    private(set) var savedURL: URL?
    private(set) var saveError: String?
    private(set) var isRetrying = false
    private let format: ExportFormat
    private let filename: String
    @ObservationIgnored private var retry: (@MainActor (URL?) async throws -> URL)?

    init(
        dimensions: String, copied: Bool, archived: Bool, savedURL: URL? = nil, saveError: String? = nil,
        archiveError: String? = nil, warning: String? = nil, format: ExportFormat = .png, filename: String = "",
        retry: (@MainActor (URL?) async throws -> URL)? = nil
    ) {
        self.dimensions = dimensions
        self.copied = copied
        self.archived = archived
        self.savedURL = savedURL
        self.saveError = saveError
        self.archiveError = archiveError
        self.warning = warning
        self.format = format
        self.filename = filename
        self.retry = retry
    }

    var canRetry: Bool { retry != nil && saveError != nil }
    var hasWarning: Bool { saveError != nil || archiveError != nil || warning != nil }

    func retrySave(to url: URL? = nil) {
        guard !isRetrying, let retry else { return }
        isRetrying = true
        Task {
            defer { self.isRetrying = false }
            do {
                self.savedURL = try await retry(url)
                self.saveError = nil
                self.retry = nil
            } catch {
                self.saveError = error.localizedDescription
            }
        }
    }

    func chooseSaveDestination() {
        guard canRetry, !isRetrying else { return }
        let panel = NSSavePanel()
        panel.title = L10n.t("重新保存截图", "Save Screenshot")
        panel.nameFieldStringValue = filename + "." + format.fileExtension
        panel.allowedContentTypes = [format.contentType]
        panel.canCreateDirectories = true
        AirTheme.presentDialog(panel) { [weak self] response in
            if response == .OK, let url = panel.url { self?.retrySave(to: url) }
        }
    }
}

struct CaptureDeliveryReceiptView: View {
    let receipt: CaptureDeliveryReceipt
    let close: () -> Void
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        AirFloatingChrome(cornerRadius: 16, padding: 10, readable: true) {
            VStack(alignment: .leading, spacing: 7) {
                HStack(spacing: 7) {
                    Text(L10n.t("截图交付", "Screenshot Delivery"))
                        .font(AirType.panelTitle)
                    Spacer()
                    Text(receipt.dimensions)
                        .font(AirType.caption.monospacedDigit())
                        .foregroundStyle(AirTheme.floatingAdaptiveInk(scheme, emphasized: false))
                    AirIconButton(icon: "xmark", title: L10n.t("关闭", "Close"),
                                  size: CGSize(width: 23, height: 23), action: close)
                }
                if receipt.copied {
                    statusRow(L10n.t("已复制到剪贴板", "Copied to Clipboard"), icon: "doc.on.doc")
                }
                if let url = receipt.savedURL {
                    HStack {
                        statusRow(L10n.t("已保存文件", "File Saved"), icon: "checkmark.circle")
                            .help(url.lastPathComponent)
                        Spacer(minLength: 3)
                        Button(L10n.t("在 Finder 中显示", "Show in Finder")) {
                            NSWorkspace.shared.activateFileViewerSelecting([url])
                        }
                        .controlSize(.small)
                    }
                } else if let error = receipt.saveError {
                    HStack {
                        if receipt.isRetrying {
                            ProgressView().controlSize(.mini)
                            Text(L10n.t("正在保存", "Saving")).font(AirType.control)
                        } else {
                            statusRow(L10n.t("保存失败", "Save Failed"), icon: "exclamationmark.circle", issue: error)
                        }
                        Spacer(minLength: 3)
                        if receipt.canRetry {
                            Button(L10n.t("重试", "Retry")) { receipt.retrySave() }
                                .disabled(receipt.isRetrying)
                            Button(L10n.t("另存为…", "Save As…")) { receipt.chooseSaveDestination() }
                                .disabled(receipt.isRetrying)
                        }
                    }
                    .controlSize(.small)
                }
                if receipt.archived {
                    statusRow(L10n.t("已存入资料库", "Saved to Library"), icon: "tray.full")
                } else if let error = receipt.archiveError {
                    statusRow(L10n.t("未能存入资料库", "Couldn't Save to Library"), icon: "exclamationmark.circle", issue: error)
                }
                if let warning = receipt.warning {
                    Text(warning)
                        .font(AirType.caption)
                        .foregroundStyle(AirTheme.adaptiveAmber)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .foregroundStyle(AirTheme.floatingInk(scheme))
            .frame(width: 318)
        }
    }

    private func statusRow(_ title: String, icon: String, issue: String? = nil) -> some View {
        Label(title, systemImage: icon)
            .font(AirType.control)
            .foregroundStyle(issue == nil ? AirTheme.floatingInk(scheme) : AirTheme.adaptiveAmber)
            .help(issue ?? title)
    }
}
