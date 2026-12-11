import AppKit
import CaptureAirCore
import EvidenceCore
import SwiftUI

struct EvidenceAnchorSheet: View {
    let model: EvidenceLibraryModel
    let attaching: Bool
    var mainlandPortal = false
    var titleOverride: String? = nil
    var confirmLabelOverride: String? = nil
    let onConfirm: (EvidenceTrustAnchor, URL?, URL?) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var anchor: EvidenceTrustAnchor?
    @State private var response: URL?
    @State private var request: URL?
    @State private var error: String?
    @State private var isLoading = false
    @State private var loadTask: Task<Void, Never>?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(titleOverride ?? (attaching ? L10n.t("关联外部时间戳", "Attach External Timestamp") : L10n.t("指定信任锚", "Choose a Trust Anchor")))
                .font(.title3.weight(.semibold))
            if mainlandPortal {
                Text(L10n.t(
                    "选择机构对导出的 manifest.json 签发的 DER 格式 .tsa 回执，并提供独立取得的信任锚。官网签发通常没有 .tsq，原请求可留空。当前支持 RSA / ECDSA（SHA-256/384/512），暂不支持 SM2/SM3 国密算法。",
                    "Choose the DER-encoded .tsa receipt issued for the exported manifest.json and provide an independently obtained trust anchor. Leave the original request blank if the portal did not use a .tsq file. RSA and ECDSA (SHA-256/384/512) are supported; SM2/SM3 is not yet supported."
                ))
                .font(.callout)
                .foregroundStyle(.secondary)
            }
            if attaching {
                selectionRow(L10n.t("时间戳响应或令牌", "Timestamp Response or Token"), selection: response) {
                    chooseFile(L10n.t("选择 .tsr、.tst 或 DER 格式的 .tsa", "Choose a .tsr, .tst, or DER-encoded .tsa")) {
                        response = $0
                    }
                }
                selectionRow(L10n.t("原请求（可选）", "Original Request (Optional)"), selection: request) {
                    chooseFile(L10n.t("选择签发时的 .tsq 请求", "Choose the .tsq Used for Issuance")) { request = $0 }
                }
                if request != nil {
                    Button(L10n.t("移除原请求", "Remove Original Request")) { request = nil }
                        .buttonStyle(.link)
                }
            }

            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text(anchor?.subject ?? L10n.t("信任锚证书（PEM 或 DER）", "Trust Anchor Certificate (PEM or DER)"))
                        .lineLimit(2)
                    Spacer()
                    Button(L10n.t("选择证书…", "Choose Certificate…")) { chooseAnchor() }
                        .disabled(isLoading)
                }
                if let anchor {
                    Text("SHA-256  \(anchor.sha256)")
                        .font(.caption.monospaced())
                        .textSelection(.enabled)
                }
                Text(L10n.t(
                    "请从签发机构或权威可信名单独立取得证书，并核对指纹。此次选择仅在当前会话使用。",
                    "Obtain the certificate independently from the issuer or an authoritative trusted list and compare the fingerprint. This choice is used for the current session."
                ))
                .font(.caption)
                .foregroundStyle(.secondary)
            }

            if let error {
                Text(error).font(.caption).foregroundStyle(.red)
            }

            Divider()
            HStack {
                Spacer()
                Button(L10n.t("取消", "Cancel")) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(confirmLabelOverride ?? (attaching ? L10n.t("核验并关联", "Verify and Attach") : L10n.t("开始核验", "Verify"))) {
                    guard let anchor else { return }
                    onConfirm(anchor, response, request)
                    dismiss()
                }
                .disabled(anchor == nil || isLoading || (attaching && response == nil))
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 520)
        .airWorkspace()
        .onDisappear {
            loadTask?.cancel()
            loadTask = nil
        }
    }

    private func selectionRow(_ label: String, selection: URL?, select: @escaping () -> Void) -> some View {
        LabeledContent(label) {
            HStack {
                if let selection { Text(selection.lastPathComponent).lineLimit(1).foregroundStyle(.secondary) }
                Button(L10n.t("选择文件…", "Choose File…"), action: select)
                    .accessibilityLabel(label)
            }
        }
    }

    private func chooseAnchor() {
        chooseFile(L10n.t("选择独立取得的信任锚证书", "Choose an Independently Obtained Trust Anchor")) { url in
            anchor = nil
            error = nil
            isLoading = true
            loadTask?.cancel()
            loadTask = Task { @MainActor in
                defer {
                    isLoading = false
                    loadTask = nil
                }
                do {
                    let loaded = try await model.readTrustAnchor(url)
                    guard !Task.isCancelled else { return }
                    anchor = loaded
                } catch is CancellationError {
                    return
                } catch {
                    self.error = L10n.t("无法读取信任锚。请选择单个 PEM 或 DER 格式的 CA 证书。", "Could not load the trust anchor. Choose one CA certificate in PEM or DER format.")
                }
            }
        }
    }

    private func chooseFile(_ title: String, selection: @escaping @MainActor (URL) -> Void) {
        let panel = NSOpenPanel()
        panel.title = title
        panel.resolvesAliases = false
        AirTheme.presentDialog(panel) { reply in
            if reply == .OK, let url = panel.url { selection(url) }
        }
    }
}
