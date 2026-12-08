import AppKit
import CaptureAirCore
import SwiftUI
import UniformTypeIdentifiers
#if canImport(Translation)
@preconcurrency import Translation
#endif

enum TranslateTargetLanguage: String, CaseIterable, Identifiable, Sendable {
    case simplifiedChinese = "zh-Hans"
    case english = "en-US"
    case japanese = "ja-JP"
    case korean = "ko-KR"
    case french = "fr-FR"
    case german = "de-DE"

    var id: String { rawValue }

    var label: String {
        switch self {
        case .simplifiedChinese: L10n.t("简体中文", "简体中文")
        case .english: "English"
        case .japanese: "日本語"
        case .korean: "한국어"
        case .french: "Français"
        case .german: "Deutsch"
        }
    }

    var localeLanguage: Locale.Language {
        Locale.Language(identifier: rawValue)
    }
}

enum TranslateSourceLanguage: String, CaseIterable, Identifiable, Sendable {
    case auto = "auto"
    case simplifiedChinese = "zh-Hans"
    case english = "en-US"
    case japanese = "ja-JP"
    case korean = "ko-KR"
    case french = "fr-FR"
    case german = "de-DE"

    var id: String { rawValue }

    var label: String {
        switch self {
        case .auto: L10n.t("自动检测", "Auto")
        case .simplifiedChinese: L10n.t("简体中文", "简体中文")
        case .english: "English"
        case .japanese: "日本語"
        case .korean: "한국어"
        case .french: "Français"
        case .german: "Deutsch"
        }
    }
}

struct OCRTranslationRequest: Equatable, Sendable {
    let id = UUID()
    let sourceIdentifier: String
    let target: TranslateTargetLanguage
    let fullText: String
}

@MainActor
@Observable
final class OCRPanelState {
    var previewImage: CGImage?
    var result: VisionAnalysisResult?
    var readingMode: OCRReadingMode = .standard
    var editableText: String = ""
    var translatedText: String = ""
    var sourceLanguage: TranslateSourceLanguage = .auto
    var targetLanguage: TranslateTargetLanguage = .simplifiedChinese
    var isLoading = false
    var isTranslating = false
    var errorMessage: String?
    var translateStatus: String?
    var translationRequest: OCRTranslationRequest?

    func applyAnalysis(_ analysis: VisionAnalysisResult) {
        self.result = analysis
        self.editableText = analysis.formattedText(mode: readingMode)
        self.translatedText = ""
        self.translateStatus = nil
        self.isLoading = false
        self.errorMessage = nil
        // Auto-select a sensible opposite target language when OCR finishes so
        // Chinese screenshots default to translating into English and English into Chinese.
        if sourceLanguage == .auto,
           let detected = LanguageDetector.detectLanguageIdentifier(for: editableText) {
            let code = LanguageDetector.canonicalCode(for: detected)
            if code == "zh-hans" || code == "zh-hant" {
                targetLanguage = .english
            } else {
                targetLanguage = .simplifiedChinese
            }
        }
    }

    func switchReadingMode(_ mode: OCRReadingMode) {
        readingMode = mode
        if let result {
            editableText = result.formattedText(mode: mode)
        }
    }

    func triggerTranslation() {
        let trimmed = editableText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        let resolvedSourceID: String
        if sourceLanguage == .auto {
            guard let detected = LanguageDetector.detectLanguageIdentifier(
                for: trimmed,
                targetIdentifier: targetLanguage.rawValue
            ) else {
                translateStatus = L10n.t("原文仅包含数字或符号，无需翻译", "Source text contains only numbers or symbols.")
                return
            }
            resolvedSourceID = detected
        } else {
            resolvedSourceID = sourceLanguage.rawValue
        }

        if LanguageDetector.canonicalCode(for: resolvedSourceID)
            == LanguageDetector.canonicalCode(for: targetLanguage.rawValue) {
            translateStatus = L10n.t("原文与目标语言（\(targetLanguage.label)）相同，请切换目标语言或手动选择源语言", "Source and target (\(targetLanguage.label)) are identical. Pick another target or choose source manually.")
            return
        }

        translateStatus = L10n.t("正在准备本机翻译…", "Preparing on-device translation…")
        translationRequest = OCRTranslationRequest(
            sourceIdentifier: resolvedSourceID,
            target: targetLanguage,
            fullText: editableText
        )
    }
}

@MainActor
final class OCRPanelController {
    private var window: NSWindow?
    private let state = OCRPanelState()
    private var currentTask: Task<Void, Never>?

    func presentForImage(_ image: CGImage, onRecognized: ((String) -> Void)? = nil) {
        currentTask?.cancel()
        state.previewImage = image
        state.result = nil
        state.editableText = ""
        state.translatedText = ""
        state.translateStatus = nil
        state.errorMessage = nil
        state.isLoading = true
        state.isTranslating = false
        state.translationRequest = nil
        showWindow(title: L10n.t("识别与翻译", "OCR & Translate"))

        currentTask = Task { [weak self] in
            let outcome = await Task.detached(priority: .userInitiated) {
                Result { try VisionService.analyze(image) }
            }.value
            guard let self, !Task.isCancelled else { return }
            switch outcome {
            case .success(let analysis):
                self.state.applyAnalysis(analysis)
                let text = analysis.formattedText(mode: .standard)
                if !text.isEmpty { onRecognized?(text) }
            case .failure(let err):
                self.state.isLoading = false
                self.state.errorMessage = L10n.t("识别失败：\(err.localizedDescription)", "Recognition failed: \(err.localizedDescription)")
            }
        }
    }

    func presentQuickTranslate(initialText: String = "") {
        currentTask?.cancel()
        state.previewImage = nil
        state.result = nil
        state.editableText = initialText
        state.translatedText = ""
        state.translateStatus = nil
        state.errorMessage = nil
        state.isLoading = false
        state.isTranslating = false
        state.translationRequest = nil
        showWindow(title: L10n.t("快捷翻译", "Quick Translate"))
    }

    private func showWindow(title: String) {
        if window == nil {
            let root = OCRAndTranslateView(state: state)
            let win = NSWindow(contentViewController: NSHostingController(rootView: root))
            win.styleMask = [.titled, .closable, .resizable, .miniaturizable]
            win.isReleasedWhenClosed = false
            win.setContentSize(NSSize(width: 820, height: 550))
            AirTheme.styleWindow(win, unifiedToolbar: true, level: AirTheme.WindowPriority.popup)
            win.center()
            window = win
        }
        window?.title = title
        if let window {
            AirTheme.presentWindow(window, level: AirTheme.WindowPriority.popup)
        }
    }
}

private struct OCRAndTranslateView: View {
    @Bindable var state: OCRPanelState
    @State private var copiedHint: String?
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        VStack(spacing: 0) {
            headerBar
            Divider()
            contentArea
        }
        .frame(minWidth: 680, minHeight: 460)
        .modifier(NativeTranslationModifier(state: state))
    }

    private var headerBar: some View {
        HStack(spacing: 10) {
            if state.result != nil {
                Picker(L10n.t("模式", "Mode"), selection: Binding(
                    get: { state.readingMode },
                    set: { state.switchReadingMode($0) }
                )) {
                    ForEach(OCRReadingMode.allCases) { mode in
                        Text(mode.title).tag(mode)
                    }
                }
                .labelsHidden()
                .frame(width: 148)
            }

            HStack(spacing: 6) {
                Picker(L10n.t("源语言", "Source Language"), selection: $state.sourceLanguage) {
                    ForEach(TranslateSourceLanguage.allCases) { lang in
                        Text(lang.label).tag(lang)
                    }
                }
                .labelsHidden()
                .frame(width: 92)
                .help(L10n.t("源语言（默认自动检测；遇混合文本可手动指定）", "Source language (Auto by default; set manually for mixed text)"))

                Image(systemName: "arrow.right")
                    .font(.system(size: 10.5, weight: .bold))
                    .foregroundStyle(.secondary)

                Picker(L10n.t("译为", "Target Language"), selection: $state.targetLanguage) {
                    ForEach(TranslateTargetLanguage.allCases) { lang in
                        Text(lang.label).tag(lang)
                    }
                }
                .labelsHidden()
                .frame(width: 92)
                .help(L10n.t("目标语言", "Target language"))
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 3)
            .background(AirTheme.trayFill(scheme), in: RoundedRectangle(cornerRadius: 8, style: .continuous))

            AirPrimaryCTA(
                title: state.isTranslating ? L10n.t("翻译中…", "Translating…") : L10n.t("本机翻译", "Translate"),
                icon: "translate",
                height: 28,
                compact: true
            ) {
                state.triggerTranslation()
            }
            .disabled(state.isTranslating || state.editableText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            .opacity(state.isTranslating || state.editableText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? 0.45 : 1)

            Spacer()

            if let copiedHint {
                HStack(spacing: 4) {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 11))
                    Text(copiedHint)
                        .font(AirType.captionMedium)
                }
                .foregroundStyle(AirTheme.glacialBlue)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(AirTheme.glacialBlue.opacity(0.12), in: Capsule())
            }

            Button {
                copyToClipboard(state.editableText, hint: L10n.t("已复制原文", "Copied"))
            } label: {
                Label(L10n.t("复制全文", "Copy Text"), systemImage: "doc.on.doc")
                    .font(AirType.control)
                    .padding(.horizontal, 9)
                    .frame(height: 28)
                    .background(AirTheme.trayFill(scheme), in: RoundedRectangle(cornerRadius: 7.5, style: .continuous))
            }
            .buttonStyle(AirPressButtonStyle())
            .disabled(state.editableText.isEmpty)

            Button {
                saveTXT(state.editableText)
            } label: {
                Label(L10n.t("导出 TXT", "Export TXT"), systemImage: "square.and.arrow.down")
                    .font(AirType.control)
                    .padding(.horizontal, 9)
                    .frame(height: 28)
                    .background(AirTheme.trayFill(scheme), in: RoundedRectangle(cornerRadius: 7.5, style: .continuous))
            }
            .buttonStyle(AirPressButtonStyle())
            .disabled(state.editableText.isEmpty)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(.bar)
    }

    private var contentArea: some View {
        HSplitView {
            if let image = state.previewImage {
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Label(L10n.t("截图预览", "Capture Preview"), systemImage: "photo")
                            .font(AirType.captionMedium)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Text("\(image.width) × \(image.height)")
                            .font(AirType.caption.monospacedDigit())
                            .foregroundStyle(.tertiary)
                    }
                    Image(decorative: image, scale: 2)
                        .resizable()
                        .scaledToFit()
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .padding(8)
                        .background(AirTheme.cardFill(scheme), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .strokeBorder(AirTheme.cardBorder(scheme), lineWidth: 1)
                        )

                    if let barcodes = state.result?.barcodes, !barcodes.isEmpty {
                        barcodesSection(barcodes)
                    }
                }
                .padding(14)
                .frame(minWidth: 240, idealWidth: 290)
            }

            VStack(spacing: 12) {
                if state.isLoading {
                    VStack(spacing: 10) {
                        ProgressView()
                        Text(L10n.t("正在本地识别文字与二维码…", "Recognizing text & QR codes on device…"))
                            .font(AirType.control)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if let error = state.errorMessage {
                    ContentUnavailableView(L10n.t("识别异常", "Recognition Error"), systemImage: "exclamationmark.triangle", description: Text(error))
                } else {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Label(L10n.t("识别结果 / 原文", "Recognized Text / Source"), systemImage: "doc.text")
                                .font(AirType.sectionTitle)
                            Spacer()
                            if let count = state.result?.blocks.count {
                                Text(L10n.t("\(count) 个文本块", "\(count) \(count == 1 ? "block" : "blocks")"))
                                    .font(AirType.caption.monospacedDigit())
                                    .foregroundStyle(.secondary)
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 2)
                                    .background(AirTheme.trayFill(scheme), in: Capsule())
                            }
                        }
                        TextEditor(text: $state.editableText)
                            .font(.system(.body, design: state.readingMode == .codeIndent ? .monospaced : .default))
                            .scrollContentBackground(.hidden)
                            .padding(8)
                            .background(AirTheme.cardFill(scheme), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .strokeBorder(AirTheme.cardBorder(scheme), lineWidth: 1)
                            )
                    }

                    if !state.translatedText.isEmpty || state.translateStatus != nil {
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Label(L10n.t("本机译文（\(state.targetLanguage.label)）", "Translation (\(state.targetLanguage.label))"), systemImage: "character.book.closed")
                                    .font(AirType.sectionTitle)
                                    .foregroundStyle(AirTheme.glacialBlue)
                                Spacer()
                                if let status = state.translateStatus {
                                    Text(status).font(AirType.caption).foregroundStyle(.secondary)
                                }
                                if !state.translatedText.isEmpty {
                                    Button(L10n.t("复制译文", "Copy Translation")) {
                                        copyToClipboard(state.translatedText, hint: L10n.t("已复制译文", "Copied translation"))
                                    }
                                    .buttonStyle(.link)
                                    .font(AirType.captionMedium)
                                }
                            }
                            TextEditor(text: $state.translatedText)
                                .font(.body)
                                .scrollContentBackground(.hidden)
                                .padding(8)
                                .background(AirTheme.cardFill(scheme), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                                        .strokeBorder(AirTheme.glacialBlue.opacity(0.28), lineWidth: 1)
                                )
                                .frame(minHeight: 120)
                        }
                    }
                }
            }
            .padding(14)
            .frame(minWidth: 380)
        }
    }

    private func barcodesSection(_ barcodes: [DetectedBarcode]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(L10n.t("识别到 \(barcodes.count) 个二维码 / 条码", "Found \(barcodes.count) QR / Barcode(s)"), systemImage: "qrcode")
                .font(.caption.weight(.semibold))
            ForEach(barcodes) { code in
                HStack(spacing: 6) {
                    Text(code.payload)
                        .font(.caption.monospaced())
                        .lineLimit(2)
                        .textSelection(.enabled)
                    Spacer()
                    Button(L10n.t("复制", "Copy")) {
                        copyToClipboard(code.payload, hint: L10n.t("已复制码内容", "Copied payload"))
                    }
                    .controlSize(.small)
                    if let url = code.webURL {
                        Button(L10n.t("打开链接", "Open Link")) {
                            confirmAndOpen(url: url)
                        }
                        .controlSize(.small)
                    } else if let scheme = code.nonWebURLScheme {
                        Text(L10n.t("非网页协议 (\(scheme))", "Non-web scheme (\(scheme))"))
                            .font(AirType.caption)
                            .foregroundStyle(.orange)
                    }
                }
                .padding(6)
                .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 6))
            }
        }
    }

    private func copyToClipboard(_ text: String, hint: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        copiedHint = hint
    }

    private func confirmAndOpen(url: URL) {
        let alert = NSAlert()
        alert.messageText = L10n.t("确认打开二维码链接？", "Open QR Code Link?")
        alert.informativeText = url.absoluteString
        alert.addButton(withTitle: L10n.t("在浏览器打开", "Open in Browser"))
        alert.addButton(withTitle: L10n.t("取消", "Cancel"))
        if AirTheme.runAlert(alert) == .alertFirstButtonReturn {
            NSWorkspace.shared.open(url)
        }
    }

    private func saveTXT(_ text: String) {
        let panel = NSSavePanel()
        panel.title = L10n.t("导出识别文本", "Export Recognized Text")
        panel.allowedContentTypes = [.plainText]
        panel.nameFieldStringValue = L10n.t("拾屏识别文本.txt", "CaptureAir-OCR.txt")
        AirTheme.presentDialog(panel) { res in
            guard res == .OK, let url = panel.url else { return }
            try? Data(text.utf8).write(to: url, options: .atomic)
        }
    }
}

private struct NativeTranslationModifier: ViewModifier {
    @Bindable var state: OCRPanelState

    func body(content: Content) -> some View {
        #if canImport(Translation)
        if #available(macOS 15.0, *) {
            content.modifier(MacOS15TranslationRunner(state: state))
        } else {
            content.onChange(of: state.translationRequest) { _, newReq in
                if newReq != nil {
                    state.translateStatus = L10n.t("本机翻译需要 macOS 15 或更高版本，请先复制原文。", "On-device translation requires macOS 15 or later.")
                }
            }
        }
        #else
        content
        #endif
    }
}

#if canImport(Translation)
@available(macOS 15.0, *)
private struct MacOS15TranslationRunner: ViewModifier {
    @Bindable var state: OCRPanelState
    @State private var configuration: TranslationSession.Configuration?
    @State private var activeRequest: OCRTranslationRequest?

    func body(content: Content) -> some View {
        content
            .onChange(of: state.translationRequest) { _, newReq in
                guard let newReq else { return }
                activeRequest = newReq
                let source = Locale.Language(identifier: newReq.sourceIdentifier)
                let target = newReq.target.localeLanguage
                if configuration?.source == source && configuration?.target == target {
                    configuration?.invalidate()
                } else {
                    configuration = TranslationSession.Configuration(source: source, target: target)
                }
            }
            .translationTask(configuration) { session in
                nonisolated(unsafe) let session = session
                guard let req = await MainActor.run(body: { activeRequest }) else { return }
                await MainActor.run {
                    state.isTranslating = true
                    state.translateStatus = L10n.t("正在本机翻译…", "Translating on device…")
                }
                do {
                    try await session.prepareTranslation()
                    let lines = req.fullText.components(separatedBy: .newlines)
                    var outputLines = lines

                    // Collect translatable non-empty line indices and batch in chunks of 30
                    // so multi-line OCR output preserves structure and never trips single-blob limits.
                    var translatableIndices: [Int] = []
                    for (idx, line) in lines.enumerated() {
                        let trimmed = line.trimmingCharacters(in: .whitespaces)
                        if !trimmed.isEmpty, LanguageDetector.containsTranslatableText(trimmed) {
                            translatableIndices.append(idx)
                        }
                    }

                    let batchSize = 30
                    var cursor = 0
                    while cursor < translatableIndices.count {
                        try Task.checkCancellation()
                        let end = min(translatableIndices.count, cursor + batchSize)
                        let items: [(Int, String)] = translatableIndices[cursor..<end].map { ($0, lines[$0]) }
                        let translatedPairs = try await Self.translateBatch(session: session, items: items)
                        for (idx, text) in translatedPairs where idx < outputLines.count {
                            outputLines[idx] = text
                        }
                        cursor = end
                    }

                    let joined = outputLines.joined(separator: "\n")
                    await MainActor.run {
                        state.translatedText = joined
                        state.isTranslating = false
                        state.translateStatus = L10n.t("已完成（本机离线）", "Done (on-device)")
                    }
                } catch is CancellationError {
                    await MainActor.run { state.isTranslating = false }
                } catch {
                    let message = Self.friendlyErrorMessage(error)
                    await MainActor.run {
                        state.isTranslating = false
                        state.translateStatus = message
                    }
                }
            }
    }

    private nonisolated static func translateBatch(
        session: TranslationSession,
        items: [(Int, String)]
    ) async throws -> [(Int, String)] {
        let requests = items.map { idx, text in
            TranslationSession.Request(sourceText: text, clientIdentifier: "\(idx)")
        }
        let responses = try await session.translations(from: requests)
        return responses.compactMap { response in
            guard let idStr = response.clientIdentifier, let idx = Int(idStr) else { return nil }
            return (idx, response.targetText)
        }
    }

    private static func friendlyErrorMessage(_ error: Error) -> String {
        if TranslationError.unsupportedLanguagePairing ~= error
            || TranslationError.unsupportedSourceLanguage ~= error
            || TranslationError.unsupportedTargetLanguage ~= error {
            return L10n.t("当前 macOS 暂不支持该语言对的离线翻译", "Offline translation is not supported for this language pair on macOS.")
        }
        if TranslationError.unableToIdentifyLanguage ~= error {
            return L10n.t("未能自动识别原文语言，请手动选择「源语言」后重试", "Could not detect source language. Select a source language and try again.")
        }
        if #available(macOS 26.0, *), TranslationError.notInstalled ~= error {
            return L10n.t("尚未下载离线语言包，请在系统弹窗中确认下载后重试", "Offline language pack not downloaded. Approve the download prompt and try again.")
        }
        return L10n.t("无法翻译当前片段，请尝试手动选择「源语言」或检查离线语言包（\(error.localizedDescription)）", "Unable to translate. Try selecting a source language or checking offline language packs (\(error.localizedDescription)).")
    }
}
#endif
