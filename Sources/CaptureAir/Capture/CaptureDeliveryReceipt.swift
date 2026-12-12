import AppKit
import CaptureAirCore
import Observation
import SwiftUI

@MainActor
@Observable
final class CaptureDeliveryReceipt: Identifiable {
    let id: UUID
    let dimensions: String
    let copied: Bool
    let archived: Bool
    let archiveError: String?
    let warning: String?
    private(set) var preview: CGImage?
    private(set) var savedURL: URL?
    private(set) var saveError: String?
    private(set) var isRetrying = false
    private let format: ExportFormat
    let filename: String
    @ObservationIgnored var onSaveRecovered: (() -> Void)?
    @ObservationIgnored private var retry: (@MainActor (URL?) async throws -> URL)?
    @ObservationIgnored private let discard: (@MainActor () async throws -> Void)?

    init(
        id: UUID = UUID(), dimensions: String, copied: Bool, archived: Bool, savedURL: URL? = nil, saveError: String? = nil,
        archiveError: String? = nil, warning: String? = nil, format: ExportFormat = .png, filename: String = "",
        preview: CGImage? = nil,
        discard: (@MainActor () async throws -> Void)? = nil,
        retry: (@MainActor (URL?) async throws -> URL)? = nil
    ) {
        self.id = id
        self.dimensions = dimensions
        self.copied = copied
        self.archived = archived
        self.savedURL = savedURL
        self.saveError = saveError
        self.archiveError = archiveError
        self.warning = warning
        self.preview = preview
        self.format = format
        self.filename = filename
        self.retry = retry
        self.discard = discard
    }

    var canRetry: Bool { retry != nil && saveError != nil }
    var hasWarning: Bool { saveError != nil || archiveError != nil || warning != nil }

    func discardRetry() async throws {
        guard !isRetrying else { throw CancellationError() }
        isRetrying = true
        defer { isRetrying = false }
        try await discard?()
        retry = nil
        preview = nil
        saveError = nil
    }

    func retrySave(to url: URL? = nil) {
        guard !isRetrying, let retry else { return }
        isRetrying = true
        Task {
            defer { self.isRetrying = false }
            do {
                self.savedURL = try await retry(url)
                self.saveError = nil
                self.retry = nil
                self.preview = nil
                self.onSaveRecovered?()
            } catch {
                self.saveError = MediaExportFile.failureMessage(error)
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

struct PendingCaptureReceiptsView: View {
    let receipts: [CaptureDeliveryReceipt]
    let expanded: Bool
    var keyboardNavigation = false
    @Binding var keyboardSelection: UUID?
    let toggle: () -> Void
    let open: (CaptureDeliveryReceipt) -> Void
    let remove: (CaptureDeliveryReceipt) -> Void
    @FocusState private var focusedReceipt: UUID?

    var body: some View {
        AirFloatingChrome(cornerRadius: expanded ? 16 : 18, padding: expanded ? 10 : 5, readable: true) {
            if expanded {
                VStack(alignment: .leading, spacing: 7) {
                    HStack {
                        Label(L10n.t("待保存截图", "Pending Screenshot Saves"), systemImage: "exclamationmark.circle")
                            .font(AirType.panelTitle)
                        Spacer()
                        AirIconButton(icon: "chevron.down", title: L10n.t("收起", "Collapse"),
                                      size: CGSize(width: 23, height: 23), action: toggle)
                    }
                    ScrollViewReader { scroll in
                        ScrollView {
                            LazyVStack(spacing: 5) {
                                ForEach(receipts) { receipt in
                                    HStack(spacing: 5) {
                                        Button { open(receipt) } label: {
                                            HStack(spacing: 7) {
                                                if let preview = receipt.preview {
                                                    Image(decorative: preview, scale: 1)
                                                        .resizable().scaledToFill()
                                                        .frame(width: 43, height: 30)
                                                        .clipShape(RoundedRectangle(cornerRadius: 4))
                                                }
                                                VStack(alignment: .leading, spacing: 2) {
                                                    Text(receipt.filename.isEmpty ? L10n.t("截图", "Screenshot") : receipt.filename)
                                                        .font(AirType.control)
                                                        .lineLimit(1)
                                                    Text(receipt.dimensions).font(AirType.caption).foregroundStyle(.secondary)
                                                }
                                            }
                                            .frame(maxWidth: .infinity, alignment: .leading)
                                            .padding(6)
                                            .contentShape(Rectangle())
                                        }
                                        .buttonStyle(AirPressButtonStyle())
                                        .focusable()
                                        .focused($focusedReceipt, equals: receipt.id)
                                        .onKeyPress(.return) { open(receipt); return .handled }
                                        if receipt.isRetrying {
                                            ProgressView().controlSize(.mini).padding(.trailing, 5)
                                        } else {
                                            AirIconButton(icon: "xmark", title: L10n.t("移出待保存列表", "Remove from Pending Saves"),
                                                          size: CGSize(width: 22, height: 22)) { remove(receipt) }
                                        }
                                    }
                                    .airWorkspaceWell()
                                    .overlay {
                                        RoundedRectangle(cornerRadius: 8)
                                            .strokeBorder(keyboardSelection == receipt.id ? AirTheme.glacialBlue : .clear, lineWidth: 1.5)
                                            .allowsHitTesting(false)
                                    }
                                    .id(receipt.id)
                                }
                            }
                        }
                        .frame(height: min(CGFloat(receipts.count) * 48, 188))
                        .onChange(of: keyboardSelection) { _, target in
                            guard let id = target else { return }
                            scroll.scrollTo(id, anchor: .center)
                            DispatchQueue.main.async { focusedReceipt = id }
                        }
                    }
                }
                .frame(width: 318)
                .defaultFocus($focusedReceipt, keyboardNavigation ? receipts.first?.id : nil)
                .onAppear {
                    if keyboardNavigation { DispatchQueue.main.async { focusedReceipt = receipts.first?.id } }
                }
                .onExitCommand(perform: toggle)
            } else {
                Button(action: toggle) {
                    Label(L10n.t("\(receipts.count) 张截图待保存", "\(receipts.count) Pending Saves"), systemImage: "exclamationmark.circle")
                        .font(AirType.control)
                        .foregroundStyle(AirTheme.adaptiveAmber)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 4)
                }
                .buttonStyle(AirPressButtonStyle())
            }
        }
    }
}

struct CaptureDeliveryReceiptView: View {
    let receipt: CaptureDeliveryReceipt
    var keyboardNavigation = false
    var showPending: (() -> Void)?
    let close: () -> Void
    @Environment(\.colorScheme) private var scheme
    @FocusState private var focus: FocusTarget?

    private enum FocusTarget: Hashable { case pending, close, retry, choose, reveal }

    private var focusOrder: [FocusTarget] {
        var order: [FocusTarget] = showPending == nil ? [] : [.pending]
        order.append(.close)
        if receipt.savedURL != nil { order.append(.reveal) }
        if receipt.canRetry && !receipt.isRetrying { order.append(contentsOf: [.retry, .choose]) }
        return order
    }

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
                    if let showPending {
                        AirIconButton(icon: "tray.full", title: L10n.t("待保存截图", "Pending Screenshot Saves"),
                                      size: CGSize(width: 23, height: 23), action: showPending)
                            .focusable().focused($focus, equals: .pending)
                    }
                    AirIconButton(icon: "xmark", title: L10n.t("关闭", "Close"),
                                  size: CGSize(width: 23, height: 23), action: close)
                        .focusable().focused($focus, equals: .close)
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
                        .focusable().focused($focus, equals: .reveal)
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
                                .focusable().focused($focus, equals: .retry)
                            Button(L10n.t("另存为…", "Save As…")) { receipt.chooseSaveDestination() }
                                .disabled(receipt.isRetrying)
                                .focusable().focused($focus, equals: .choose)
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
        .defaultFocus($focus, keyboardNavigation ? (receipt.canRetry ? .retry : .close) : nil)
        .onAppear {
            if keyboardNavigation { DispatchQueue.main.async { focus = receipt.canRetry ? .retry : .close } }
        }
        .onExitCommand(perform: close)
        .onKeyPress(keys: [.tab, .upArrow, .downArrow, .return]) { key in
            if key.key == .return {
                switch focus {
                case .pending: showPending?()
                case .close: close()
                case .retry: receipt.retrySave()
                case .choose: receipt.chooseSaveDestination()
                case .reveal:
                    if let url = receipt.savedURL { NSWorkspace.shared.activateFileViewerSelecting([url]) }
                case nil: return .ignored
                }
            } else {
                let order = focusOrder
                let backwards = key.key == .upArrow || key.modifiers.contains(.shift)
                let step = backwards ? -1 : 1
                let index = focus.flatMap { order.firstIndex(of: $0) } ?? (backwards ? 0 : -1)
                focus = order[(index + step + order.count) % order.count]
            }
            return .handled
        }
    }

    private func statusRow(_ title: String, icon: String, issue: String? = nil) -> some View {
        Label(title, systemImage: icon)
            .font(AirType.control)
            .foregroundStyle(issue == nil ? AirTheme.floatingInk(scheme) : AirTheme.adaptiveAmber)
            .help(issue ?? title)
    }
}
