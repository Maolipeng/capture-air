import AppKit
import CaptureAirCore
import Observation
import SwiftUI
import UniformTypeIdentifiers

@MainActor
@Observable
final class AIPanelModel {
    var provider: AIProviderConfig {
        didSet { saveProvider() }
    }
    var presets: [AIPromptPreset] = AIPromptPreset.defaults
    var selectedPresetID: UUID?
    var promptText: String = AIPromptPreset.defaults[0].prompt
    var sourceImage: CGImage?
    var sanitizedPayload: SanitizedImagePayload?
    var textContext: String = ""
    var sendImageAttachment = true
    var responseText: String = ""
    var errorMessage: String?
    var isSending = false
    var isExtractingOCR = false
    var showProviderSettings = false
    var hasAPIKey = false
    var statusHint: String?

    @ObservationIgnored private var currentTask: Task<Void, Never>?
    @ObservationIgnored var onStashNote: ((String, String) -> Void)?

    private static let providerDefaultsKey = "aiProviderConfigV1"

    init() {
        if let data = UserDefaults.standard.data(forKey: Self.providerDefaultsKey),
           let decoded = try? JSONDecoder().decode(AIProviderConfig.self, from: data) {
            self.provider = decoded
        } else {
            self.provider = AIProviderConfig()
        }
        self.selectedPresetID = presets.first?.id
        self.hasAPIKey = !(KeychainStore.readKey(account: provider.id.uuidString) ?? "").isEmpty
    }

    func prepare(image: CGImage?, text: String?, presetTitle: String?) {
        cancelRequest()
        sourceImage = image
        sanitizedPayload = image.flatMap { try? AIServiceClient.sanitizeImageForUpload($0) }
        textContext = text ?? ""
        sendImageAttachment = (image != nil && provider.supportsVision)
        responseText = ""
        errorMessage = nil
        statusHint = nil

        if let presetTitle, let match = presets.first(where: { $0.title == presetTitle }) {
            selectedPresetID = match.id
            promptText = match.prompt
        } else if let first = presets.first {
            selectedPresetID = first.id
            promptText = first.prompt
        }
    }

    func extractOCRForTextMode() {
        guard let image = sourceImage, !isExtractingOCR else { return }
        isExtractingOCR = true
        statusHint = L10n.t("正在本机提取文字…", "Extracting text on device…")
        Task.detached(priority: .userInitiated) {
            let text = (try? VisionService.analyze(image).formattedText(mode: .standard)) ?? ""
            await MainActor.run { [weak self] in
                guard let self else { return }
                self.isExtractingOCR = false
                self.textContext = text
                self.sendImageAttachment = false
                self.statusHint = text.isEmpty
                    ? L10n.t("图片中未识别到文字", "No text found in image")
                    : L10n.t("已提取 \(text.count) 字，已切换为仅发送文字", "Extracted \(text.count) chars · switched to text-only")
            }
        }
    }

    func sendConfirmedRequest() {
        cancelRequest()
        let key = KeychainStore.readKey(account: provider.id.uuidString) ?? ""
        guard !key.isEmpty else {
            errorMessage = AIServiceError.missingAPIKey.localizedDescription
            showProviderSettings = true
            return
        }

        isSending = true
        errorMessage = nil
        responseText = ""
        statusHint = L10n.t("正在发送到 \(provider.hostDomain)…", "Sending to \(provider.hostDomain)…")

        let cfg = provider
        let prompt = promptText
        let txt = textContext.isEmpty ? nil : textContext
        let img = (sendImageAttachment && cfg.supportsVision) ? sanitizedPayload : nil

        let onDelta: @Sendable (String) -> Void = { [weak self] delta in
            Task { @MainActor in
                self?.responseText += delta
            }
        }
        currentTask = Task { [weak self] in
            do {
                _ = try await AIServiceClient.send(
                    config: cfg,
                    apiKey: key,
                    prompt: prompt,
                    textContext: txt,
                    imagePayload: img,
                    onDelta: onDelta
                )
                await MainActor.run {
                    self?.isSending = false
                    self?.statusHint = L10n.t("已完成", "Done")
                }
            } catch is CancellationError {
                await MainActor.run {
                    self?.isSending = false
                    self?.statusHint = L10n.t("已取消发送", "Request cancelled")
                }
            } catch {
                await MainActor.run {
                    self?.isSending = false
                    self?.errorMessage = error.localizedDescription
                    self?.statusHint = nil
                }
            }
        }
    }

    func cancelRequest() {
        currentTask?.cancel()
        currentTask = nil
        isSending = false
    }

    func hasSavedKey() -> Bool {
        !(KeychainStore.readKey(account: provider.id.uuidString) ?? "").isEmpty
    }

    func saveAPIKey(_ key: String) {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            KeychainStore.deleteKey(account: provider.id.uuidString)
            hasAPIKey = false
        } else {
            let saved = KeychainStore.saveKey(trimmed, account: provider.id.uuidString)
            hasAPIKey = saved || hasSavedKey()
            errorMessage = saved ? nil : L10n.t("无法将密钥保存到钥匙串。", "Couldn't save the key to Keychain.")
        }
    }

    private func saveProvider() {
        if let data = try? JSONEncoder().encode(provider) {
            UserDefaults.standard.set(data, forKey: Self.providerDefaultsKey)
        }
    }
}

@MainActor
final class AIPanelController {
    let model = AIPanelModel()
    private var window: NSWindow?

    func present(image: CGImage?, text: String? = nil, presetTitle: String? = nil) {
        model.prepare(image: image, text: text, presetTitle: presetTitle)
        if window == nil {
            let win = NSWindow(contentViewController: NSHostingController(rootView: AIPanelView(model: model)))
            win.title = "\(L10n.appName) · \(L10n.t("AI 助手（发送前预览）", "AI Assistant (Preview Before Sending)"))"
            win.styleMask = [.titled, .closable, .resizable, .miniaturizable]
            win.isReleasedWhenClosed = false
            win.setContentSize(NSSize(width: 880, height: 620))
            AirTheme.styleWindow(win, unifiedToolbar: true, level: AirTheme.WindowPriority.popup)
            win.center()
            window = win
        }
        if let window {
            AirTheme.presentWindow(window, level: AirTheme.WindowPriority.popup)
        }
    }
}

private struct AIPanelView: View {
    @Bindable var model: AIPanelModel

    var body: some View {
        VStack(spacing: 0) {
            topHeader
            Divider()
            HSplitView {
                sendPreviewColumn
                    .frame(minWidth: 320, idealWidth: 360)
                responseColumn
                    .frame(minWidth: 380)
            }
        }
        .frame(minWidth: 720, minHeight: 500)
        .sheet(isPresented: $model.showProviderSettings) {
            AIProviderSettingsSheet(model: model)
        }
    }

    private var topHeader: some View {
        HStack(spacing: 10) {
            HStack(spacing: 6) {
                Image(systemName: "lock.shield.fill")
                    .foregroundStyle(AirTheme.glacialBlue)
                Text(model.provider.hostDomain)
                    .font(.system(size: 12.5, weight: .semibold))
                Text("· \(model.provider.model)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text("· ≤\(model.provider.maxTokens) tokens")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(Color.primary.opacity(0.055), in: Capsule())

            Spacer()

            Button(L10n.t("服务与密钥…", "Provider & Key…")) { model.showProviderSettings = true }

            if model.isSending {
                Button(L10n.t("取消请求", "Cancel")) { model.cancelRequest() }
                    .tint(.orange)
            } else {
                AirPrimaryCTA(title: L10n.t("确认发送", "Confirm & Send"), icon: "paperplane.fill", height: 28, compact: true) {
                    model.sendConfirmedRequest()
                }
                .disabled(model.promptText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .opacity(model.promptText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? 0.45 : 1)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(.bar)
    }

    private var sendPreviewColumn: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                AirInspectorSection(title: L10n.t("提示词模板", "Prompt Presets"), icon: "text.bubble") {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach(model.presets) { preset in
                                let active = model.selectedPresetID == preset.id
                                Button(preset.title) {
                                    model.selectedPresetID = preset.id
                                    model.promptText = preset.prompt
                                }
                                .font(.system(size: 11.5, weight: active ? .semibold : .medium))
                                .foregroundStyle(active ? AirTheme.glacialBlue : .primary.opacity(0.8))
                                .padding(.horizontal, 9)
                                .padding(.vertical, 4)
                                .background(
                                    active ? AirTheme.glacialBlue.opacity(0.16) : Color.primary.opacity(0.05),
                                    in: Capsule()
                                )
                                .buttonStyle(AirPressButtonStyle())
                            }
                        }
                    }
                    TextEditor(text: $model.promptText)
                        .frame(height: 82)
                        .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(.primary.opacity(0.12)))
                }

                AirInspectorSection(title: L10n.t("待发送内容核对（点击确认发送前不会联网）", "Review Payload (Nothing Sent Until Confirmed)"), icon: "eye") {
                    if let payload = model.sanitizedPayload, let preview = NSImage(data: payload.jpegData) {
                        Toggle(
                            L10n.t(
                                "附带已脱敏缩放图片（\(payload.width)×\(payload.height)，\(ByteCountFormatter.string(fromByteCount: Int64(payload.jpegData.count), countStyle: .file))，已剥离元数据）",
                                "Attach sanitized image (\(payload.width)×\(payload.height), \(ByteCountFormatter.string(fromByteCount: Int64(payload.jpegData.count), countStyle: .file)), metadata stripped)"
                            ),
                            isOn: $model.sendImageAttachment
                        )
                            .disabled(!model.provider.supportsVision)
                            .font(.caption)
                            .toggleStyle(.switch)
                            .controlSize(.small)

                        if model.sendImageAttachment && model.provider.supportsVision {
                            Image(nsImage: preview)
                                .resizable()
                                .scaledToFit()
                                .frame(maxHeight: 156)
                                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                                .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(.primary.opacity(0.1)))
                        }

                        Button(L10n.t("改用本机 OCR 文本（不发图片）", "Use On-Device OCR Text Instead")) {
                            model.extractOCRForTextMode()
                        }
                        .controlSize(.small)
                        .disabled(model.isExtractingOCR)
                    }

                    Text(L10n.t("附带文本内容（可编辑）：", "Attached text (editable):"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    TextEditor(text: $model.textContext)
                        .frame(minHeight: 116)
                        .font(.system(.callout, design: .default))
                        .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(.primary.opacity(0.12)))
                }

                if !model.hasAPIKey {
                    Label(L10n.t("尚未配置 API 密钥，点击右上角「服务与密钥…」保存到 macOS 钥匙串。", "API key not configured. Click \"Provider & Key…\" to save it in macOS Keychain."), systemImage: "key.fill")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
            }
            .padding(14)
        }
        .background(.regularMaterial)
    }

    private var responseColumn: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(L10n.t("模型返回结果", "Response")).font(.headline)
                if let hint = model.statusHint {
                    Text("· \(hint)").font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Button(L10n.t("复制结果", "Copy")) {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(model.responseText, forType: .string)
                    model.statusHint = L10n.t("已复制结果", "Copied")
                }
                .disabled(model.responseText.isEmpty)

                Button(L10n.t("存为晾衣架便签", "Save to Stash")) {
                    model.onStashNote?(L10n.t("AI 摘要 · \(model.provider.model)", "AI Summary · \(model.provider.model)"), model.responseText)
                    model.statusHint = L10n.t("已存入晾衣架", "Saved to Stash")
                }
                .disabled(model.responseText.isEmpty)
            }

            if let err = model.errorMessage {
                Label(err, systemImage: "exclamationmark.triangle.fill")
                    .font(.callout)
                    .foregroundStyle(.red)
                    .padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.red.opacity(0.08), in: RoundedRectangle(cornerRadius: 6))
            }

            if model.responseText.isEmpty && !model.isSending {
                ContentUnavailableView(
                    L10n.t("等待确认发送", "Ready to Send"),
                    systemImage: "sparkles",
                    description: Text(L10n.t("左侧可核对发往 \(model.provider.hostDomain) 的具体内容，确认无误后点击「确认发送」。", "Review the exact payload for \(model.provider.hostDomain) on the left, then click \"Confirm & Send\"."))
                )
            } else {
                ScrollView {
                    Text(model.responseText.isEmpty ? L10n.t("正在接收流式响应…", "Streaming response…") : model.responseText)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(10)
                }
                .background(.background, in: RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.primary.opacity(0.12)))
            }
        }
        .padding(12)
    }
}

private struct AIProviderSettingsSheet: View {
    @Bindable var model: AIPanelModel
    @State private var apiKeyInput: String = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(L10n.t("AI 模型服务配置（密钥存于系统钥匙串）", "AI Provider Settings (Key Stored in Keychain)")).font(.headline)
            Form {
                TextField(L10n.t("服务名称", "Provider Name"), text: $model.provider.name)
                TextField(L10n.t("HTTPS 接口地址", "HTTPS Endpoint"), text: $model.provider.endpointURL)
                TextField(L10n.t("模型名称", "Model"), text: $model.provider.model)
                SecureField(L10n.t("API Key（留空表示保留原密钥）", "API Key (leave blank to keep current)"), text: $apiKeyInput)
                Toggle(L10n.t("模型支持图片输入（Vision）", "Supports Image Input (Vision)"), isOn: $model.provider.supportsVision)
                Toggle(L10n.t("启用流式输出（SSE）", "Enable Streaming (SSE)"), isOn: $model.provider.supportsStreaming)
                Stepper(L10n.t("最大返回 Tokens：\(model.provider.maxTokens)", "Max Output Tokens: \(model.provider.maxTokens)"), value: $model.provider.maxTokens, in: 256...8192, step: 256)
                Stepper(L10n.t("超时时间：\(Int(model.provider.timeoutSeconds)) 秒", "Timeout: \(Int(model.provider.timeoutSeconds))s"), value: $model.provider.timeoutSeconds, in: 10...180, step: 5)
            }
            .formStyle(.grouped)

            HStack {
                if !model.provider.isValidHTTPS {
                    Text(L10n.t("仅允许 HTTPS 或 localhost 地址", "Only HTTPS or localhost URLs are allowed")).font(.caption).foregroundStyle(.red)
                }
                Spacer()
                Button(L10n.t("关闭", "Close")) { model.showProviderSettings = false }
                Button(L10n.t("保存配置与密钥", "Save")) {
                    if !apiKeyInput.isEmpty { model.saveAPIKey(apiKeyInput) }
                    model.showProviderSettings = false
                }
                .buttonStyle(.borderedProminent)
                .disabled(!model.provider.isValidHTTPS)
            }
        }
        .padding(16)
        .frame(width: 480)
    }
}
