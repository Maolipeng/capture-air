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
        case .simplifiedChinese: "简体中文"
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
        case .auto: "自动检测"
        case .simplifiedChinese: "简体中文"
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
                translateStatus = "原文仅包含数字或符号，无需翻译"
                return
            }
            resolvedSourceID = detected
        } else {
            resolvedSourceID = sourceLanguage.rawValue
        }

        if LanguageDetector.canonicalCode(for: resolvedSourceID)
            == LanguageDetector.canonicalCode(for: targetLanguage.rawValue) {
            translateStatus = "原文与目标语言（\(targetLanguage.label)）相同，请切换目标语言或手动选择源语言"
            return
        }

        translateStatus = "正在准备本机翻译…"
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
        showWindow(title: "识别与翻译")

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
                self.state.errorMessage = "识别失败：\(err.localizedDescription)"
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
        showWindow(title: "快捷翻译")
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
                Picker("模式", selection: Binding(
                    get: { state.readingMode },
                    set: { state.switchReadingMode($0) }
                )) {
                    ForEach(OCRReadingMode.allCases) { mode in
                        Text(mode.title).tag(mode)
                    }
                }
                .labelsHidden()
                .frame(width: 142)
            }

            HStack(spacing: 6) {
                Picker("源语言", selection: $state.sourceLanguage) {
                    ForEach(TranslateSourceLanguage.allCases) { lang in
                        Text(lang.label).tag(lang)
                    }
                }
                .labelsHidden()
                .frame(width: 92)
                .help("源语言（默认自动检测；遇混合文本可手动指定）")

                Image(systemName: "arrow.right")
                    .font(.system(size: 10.5, weight: .bold))
                    .foregroundStyle(.secondary)

                Picker("译为", selection: $state.targetLanguage) {
                    ForEach(TranslateTargetLanguage.allCases) { lang in
                        Text(lang.label).tag(lang)
                    }
                }
                .labelsHidden()
                .frame(width: 92)
                .help("目标语言")
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 3)
            .background(AirTheme.trayFill(scheme), in: RoundedRectangle(cornerRadius: 8, style: .continuous))

            AirPrimaryCTA(
                title: state.isTranslating ? "翻译中…" : "本机翻译",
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
                copyToClipboard(state.editableText, hint: "已复制原文")
            } label: {
                Label("复制全文", systemImage: "doc.on.doc")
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
                Label("导出 TXT", systemImage: "square.and.arrow.down")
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
                        Label("截图预览", systemImage: "photo")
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
                        Text("正在本地识别文字与二维码…")
                            .font(AirType.control)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if let error = state.errorMessage {
                    ContentUnavailableView("识别异常", systemImage: "exclamationmark.triangle", description: Text(error))
                } else {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Label("识别结果 / 原文", systemImage: "doc.text")
                                .font(AirType.sectionTitle)
                            Spacer()
                            if let count = state.result?.blocks.count {
                                Text("\(count) 个文本块")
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
                                Label("本机译文（\(state.targetLanguage.label)）", systemImage: "character.book.closed")
                                    .font(AirType.sectionTitle)
                                    .foregroundStyle(AirTheme.glacialBlue)
                                Spacer()
                                if let status = state.translateStatus {
                                    Text(status).font(AirType.caption).foregroundStyle(.secondary)
                                }
                                if !state.translatedText.isEmpty {
                                    Button("复制译文") {
                                        copyToClipboard(state.translatedText, hint: "已复制译文")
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
            Label("识别到 \(barcodes.count) 个二维码 / 条码", systemImage: "qrcode")
                .font(.caption.weight(.semibold))
            ForEach(barcodes) { code in
                HStack(spacing: 6) {
                    Text(code.payload)
                        .font(.caption.monospaced())
                        .lineLimit(2)
                        .textSelection(.enabled)
                    Spacer()
                    Button("复制") {
                        copyToClipboard(code.payload, hint: "已复制码内容")
                    }
                    .controlSize(.small)
                    if let url = code.webURL {
                        Button("打开链接") {
                            confirmAndOpen(url: url)
                        }
                        .controlSize(.small)
                    } else if let scheme = code.nonWebURLScheme {
                        Text("非网页协议 (\(scheme))")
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
        alert.messageText = "确认打开二维码链接？"
        alert.informativeText = url.absoluteString
        alert.addButton(withTitle: "在浏览器打开")
        alert.addButton(withTitle: "取消")
        if AirTheme.runAlert(alert) == .alertFirstButtonReturn {
            NSWorkspace.shared.open(url)
        }
    }

    private func saveTXT(_ text: String) {
        let panel = NSSavePanel()
        panel.title = "导出识别文本"
        panel.allowedContentTypes = [.plainText]
        panel.nameFieldStringValue = "拾屏识别文本.txt"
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
                    state.translateStatus = "本机翻译需要 macOS 15 或更高版本，请先复制原文。"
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
                    state.translateStatus = "正在本机翻译…"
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
                        state.translateStatus = "已完成（本机离线）"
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
            return "当前 macOS 暂不支持该语言对的离线翻译"
        }
        if TranslationError.unableToIdentifyLanguage ~= error {
            return "未能自动识别原文语言，请手动选择「源语言」后重试"
        }
        if #available(macOS 26.0, *), TranslationError.notInstalled ~= error {
            return "尚未下载离线语言包，请在系统弹窗中确认下载后重试"
        }
        return "无法翻译当前片段，请尝试手动选择「源语言」或检查离线语言包（\(error.localizedDescription)）"
    }
}
#endif
