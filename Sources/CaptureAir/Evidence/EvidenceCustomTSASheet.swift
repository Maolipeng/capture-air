import AppKit
import CaptureAirCore
import EvidenceCore
import SwiftUI

struct EvidenceCustomTSASheet: View {
    enum Configuration: Hashable, Identifiable {
        case custom(EvidenceCustomTSA.Region)
        case uniTrust

        var id: Self { self }
    }

    let model: EvidenceLibraryModel
    let configuration: Configuration
    @Environment(\.dismiss) private var dismiss

    @State private var name = ""
    @State private var endpoint = "https://"
    @State private var policyOID = ""
    @State private var authMode: EvidenceCustomTSA.AuthMode = .none
    @State private var username = ""
    @State private var secret = ""
    @State private var timeoutSeconds = 20
    @State private var region: EvidenceCustomTSA.Region
    @State private var anchor: EvidenceTrustAnchor?
    @State private var statusMessage: String?
    @State private var isError = false
    @State private var isBusy = false
    @State private var activeTask: Task<Void, Never>?

    init(model: EvidenceLibraryModel, configuration: Configuration) {
        self.model = model
        self.configuration = configuration
        switch configuration {
        case .custom(let region):
            _region = State(initialValue: region)
        case .uniTrust:
            _region = State(initialValue: .mainlandChina)
            _name = State(initialValue: L10n.t("联合信任", "UniTrust"))
            _endpoint = State(initialValue: "https://timestamp.tsa.cn/tsa")
            _authMode = State(initialValue: .basic)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text(configuration == .uniTrust
                    ? L10n.t("配置联合信任直连", "Set Up UniTrust")
                    : L10n.t("自定义 RFC 3161 时间戳服务", "Custom RFC 3161 Timestamp Services"))
                    .font(.title3.weight(.semibold))
                Spacer()
                Button(L10n.t("完成", "Done")) { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }

            if configuration == .uniTrust {
                Text(L10n.t(
                    "预填的是联合信任公布的 PDF 时间戳接口。请使用已开通证据清单签发的账户或联合信任提供的专用 HTTPS 地址，并选用该服务的根证书。",
                    "The prefilled address is UniTrust’s PDF timestamp endpoint. Use an account approved for evidence manifest timestamping or a dedicated HTTPS endpoint supplied by UniTrust, along with the service’s root certificate."
                ))
                .font(.callout)
                .foregroundStyle(.secondary)
                Link(L10n.t("联合信任 API 接入说明", "UniTrust API Onboarding"), destination: URL(string: "https://www.tsa.cn/hangye/235.html")!)
            } else if !model.customProviders.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text(L10n.t("已保存服务（\(model.customProviders.count)）", "Saved Services (\(model.customProviders.count))"))
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    ScrollView {
                        VStack(alignment: .leading, spacing: 6) {
                            ForEach(model.customProviders) { provider in
                                HStack(spacing: 10) {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(provider.name).font(.callout.weight(.medium))
                                        Text(provider.region.title)
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                        Text(provider.endpointURL.absoluteString)
                                            .font(.caption.monospaced())
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                        Text("CA SHA-256  \(provider.rootAnchorSHA256.prefix(24))…")
                                            .font(.caption2.monospaced())
                                            .foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    Button(role: .destructive) {
                                        model.removeCustomProvider(provider)
                                    } label: {
                                        Image(systemName: "trash")
                                    }
                                    .buttonStyle(.borderless)
                                    .help(L10n.t("删除服务及钥匙串凭据", "Delete service and Keychain credential"))
                                }
                                .padding(8)
                                .background(.quaternary.opacity(0.25), in: RoundedRectangle(cornerRadius: 7))
                            }
                        }
                    }
                    .frame(maxHeight: 168)
                }
                Divider()
            }

            Text(L10n.t("新增服务（仅允许 HTTPS 且必须配置独立信任锚）", "Add Service (HTTPS Only · Independent Trust Anchor Required)"))
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)

            Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 8) {
                GridRow {
                    Text(L10n.t("服务地区", "Service Region")).foregroundStyle(.secondary)
                    Picker(L10n.t("服务地区", "Service Region"), selection: $region) {
                        ForEach(EvidenceCustomTSA.Region.allCases) { region in
                            Text(region.title).tag(region)
                        }
                    }
                    .labelsHidden()
                    .help(L10n.t("仅用于在菜单中分组。", "Used to group providers in the menu."))
                }
                GridRow {
                    Text(L10n.t("名称", "Name")).foregroundStyle(.secondary)
                    TextField(L10n.t("例如：企业内部 TSA / 商业机构", "e.g. Corporate TSA"), text: $name)
                        .textFieldStyle(.roundedBorder)
                }
                GridRow {
                    Text(L10n.t("HTTPS 地址", "HTTPS URL")).foregroundStyle(.secondary)
                    TextField("https://tsa.example.com/tsr", text: $endpoint)
                        .textFieldStyle(.roundedBorder)
                        .font(.callout.monospaced())
                }
                GridRow {
                    Text(L10n.t("策略 OID（可选）", "Policy OID")).foregroundStyle(.secondary)
                    TextField(L10n.t("留空使用服务端默认策略", "Leave blank for server default"), text: $policyOID)
                        .textFieldStyle(.roundedBorder)
                        .font(.callout.monospaced())
                }
                GridRow {
                    Text(L10n.t("身份认证", "Auth")).foregroundStyle(.secondary)
                    HStack(spacing: 8) {
                        Picker("", selection: $authMode) {
                            Text(L10n.t("无", "None")).tag(EvidenceCustomTSA.AuthMode.none)
                            Text("Bearer Token").tag(EvidenceCustomTSA.AuthMode.bearer)
                            Text("HTTP Basic").tag(EvidenceCustomTSA.AuthMode.basic)
                        }
                        .labelsHidden()
                        .frame(width: 150)

                        Spacer()
                        Stepper(
                            L10n.t("超时 \(timeoutSeconds)s", "Timeout \(timeoutSeconds)s"),
                            value: $timeoutSeconds, in: 5...60, step: 5
                        )
                        .controlSize(.small)
                    }
                }
                if authMode == .basic {
                    GridRow {
                        Text(L10n.t("用户名", "Username")).foregroundStyle(.secondary)
                        TextField(L10n.t("认证用户名", "Username"), text: $username)
                            .textFieldStyle(.roundedBorder)
                    }
                }
                if authMode != .none {
                    GridRow {
                        Text(authMode == .bearer ? "Token" : L10n.t("密码", "Password")).foregroundStyle(.secondary)
                        SecureField(L10n.t("仅加密存入系统钥匙串", "Stored only in macOS Keychain"), text: $secret)
                            .textFieldStyle(.roundedBorder)
                    }
                }
            }
            .font(.callout)

            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text(anchor?.subject ?? L10n.t("信任锚根证书（PEM 或 DER）", "Trust Anchor CA Certificate (PEM or DER)"))
                        .font(.callout)
                        .lineLimit(1)
                    Spacer()
                    Button(L10n.t("选择根证书…", "Choose Root CA…")) { chooseAnchor() }
                        .disabled(isBusy)
                }
                if let anchor {
                    Text("SHA-256  \(anchor.sha256)")
                        .font(.caption2.monospaced())
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                }
            }

            if let statusMessage {
                Text(statusMessage)
                    .font(.caption)
                    .foregroundStyle(isError ? .red : AirTheme.glacialBlue)
                    .textSelection(.enabled)
            }

            Divider()
            HStack(spacing: 8) {
                Button(L10n.t("测试连通性与验签", "Test & Verify")) { testConfiguration() }
                    .disabled(!canSubmit || isBusy)
                if isBusy { ProgressView().controlSize(.small) }
                Spacer()
                Button(L10n.t("保存服务", "Save Service")) { saveConfiguration() }
                    .buttonStyle(.borderedProminent)
                    .disabled(!canSubmit || isBusy)
            }
        }
        .padding(20)
        .frame(width: 560)
        .airWorkspace()
        .onDisappear {
            activeTask?.cancel()
            activeTask = nil
        }
    }

    private var canSubmit: Bool {
        !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && URL(string: endpoint.trimmingCharacters(in: .whitespacesAndNewlines))?.scheme?.lowercased() == "https"
            && anchor != nil
            && (authMode != .basic || !username.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            && (authMode == .none || !secret.isEmpty)
    }

    private func buildProvider() throws -> EvidenceCustomTSA {
        guard let url = URL(string: endpoint.trimmingCharacters(in: .whitespacesAndNewlines)),
              let anchor else {
            throw EvidenceError.invalidService
        }
        return try EvidenceCustomTSA(
            name: name,
            endpointURL: url,
            policyOID: policyOID,
            anchor: anchor,
            authMode: authMode,
            username: username,
            timeoutSeconds: timeoutSeconds,
            region: region
        )
    }

    private func testConfiguration() {
        statusMessage = nil
        isError = false
        let provider: EvidenceCustomTSA
        do {
            provider = try buildProvider()
        } catch {
            isError = true
            statusMessage = EvidenceLibraryModel.message(for: error)
            return
        }
        let currentSecret = authMode == .none ? nil : secret
        isBusy = true
        activeTask?.cancel()
        activeTask = Task { @MainActor in
            defer {
                isBusy = false
                activeTask = nil
            }
            do {
                let ts = try await model.testCustomProvider(provider, secret: currentSecret)
                guard !Task.isCancelled else { return }
                isError = false
                let formatted = ts.signedAt.formatted(date: .numeric, time: .standard)
                statusMessage = L10n.t(
                    "验签通过：\(ts.signer)（签发时间 \(formatted)）",
                    "Verified: \(ts.signer) (issued \(formatted))"
                )
            } catch is CancellationError {
                return
            } catch {
                isError = true
                statusMessage = EvidenceLibraryModel.message(for: error)
            }
        }
    }

    private func saveConfiguration() {
        do {
            let provider = try buildProvider()
            try model.addCustomProvider(provider, secret: authMode == .none ? nil : secret)
            if configuration == .uniTrust {
                dismiss()
                return
            }
            name = ""
            endpoint = "https://"
            policyOID = ""
            username = ""
            secret = ""
            anchor = nil
            isError = false
            statusMessage = L10n.t("已保存自定义 TSA 服务。", "Custom TSA service saved.")
        } catch {
            isError = true
            statusMessage = EvidenceLibraryModel.message(for: error)
        }
    }

    private func chooseAnchor() {
        let panel = NSOpenPanel()
        panel.title = L10n.t("选择自定义 TSA 的信任锚根证书", "Choose Root CA Certificate for Custom TSA")
        panel.resolvesAliases = false
        AirTheme.presentDialog(panel) { reply in
            guard reply == .OK, let url = panel.url else { return }
            isBusy = true
            statusMessage = nil
            isError = false
            activeTask?.cancel()
            activeTask = Task { @MainActor in
                defer {
                    isBusy = false
                    activeTask = nil
                }
                do {
                    let loaded = try await model.readTrustAnchor(url)
                    guard !Task.isCancelled else { return }
                    anchor = loaded
                } catch is CancellationError {
                    return
                } catch {
                    anchor = nil
                    isError = true
                    statusMessage = L10n.t("无法读取根证书。请选择单个 PEM 或 DER 格式的 CA 证书。", "Could not load CA certificate. Choose a single PEM or DER CA certificate.")
                }
            }
        }
    }
}

extension EvidenceCustomTSA.Region {
    var title: String {
        switch self {
        case .mainlandChina: L10n.t("中国大陆", "Mainland China")
        case .international: L10n.t("国际", "International")
        case .unspecified: L10n.t("未指定地区", "Unspecified Region")
        }
    }
}
