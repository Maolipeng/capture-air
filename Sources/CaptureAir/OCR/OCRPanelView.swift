import AppKit
import CaptureAirCore
import SwiftUI
import UniformTypeIdentifiers
#if canImport(Translation)
@preconcurrency import Translation
#endif


struct OCRAndTranslateView: View {
    @Bindable var state: OCRPanelState
    @State private var copiedHint: String?
    @State private var selectedBlockID: UUID?
    @State private var showsBlocks = true
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        VStack(spacing: 0) {
            headerBar
            Divider()
            contentArea
        }
        .frame(minWidth: 680, minHeight: 460)
        .airWorkspace()
        .onChange(of: state.result?.blocks.first?.id) { _, _ in
            selectedBlockID = nil
            showsBlocks = true
        }
        .modifier(NativeTranslationModifier(state: state))
    }

    private var headerBar: some View {
        HStack(spacing: 10) {
            if state.result != nil {
                Picker(L10n.t("模式", "Mode"), selection: Binding(
                    get: { state.readingMode },
                    set: {
                        state.switchReadingMode($0)
                        showsBlocks = false
                    }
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
            .airWorkspaceWell()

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
        .airGlassBar(fallback: .bar)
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
                    OCRImagePreview(image: image, blocks: state.result?.blocks ?? [], selectedID: selectedBlockID) { block in
                        showsBlocks = true
                        selectedBlockID = block.id
                    }
                    .padding(8)
                    .airWorkspaceCard(cornerRadius: 10)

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
                            Label(L10n.t("识别结果", "Recognized Text"), systemImage: "doc.text")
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
                        if let blocks = state.result?.blocks, !blocks.isEmpty {
                            HStack(spacing: 8) {
                                Picker(L10n.t("结果视图", "Result View"), selection: $showsBlocks) {
                                    Text(L10n.t("文本块", "Text Blocks")).tag(true)
                                    Text(L10n.t("编辑全文", "Edit Full Text")).tag(false)
                                }
                                .pickerStyle(.segmented)
                                .labelsHidden()
                                .fixedSize()
                                Spacer(minLength: 0)
                                Button {
                                    state.unwrapLineBreaks()
                                    showsBlocks = false
                                    copiedHint = L10n.t("已合并断行", "Line breaks merged")
                                } label: {
                                    Label(L10n.t("合并断行", "Unwrap Lines"), systemImage: "text.alignleft")
                                }
                                .controlSize(.small)
                                .help(L10n.t("智能合并 OCR 硬回车，保留段落与列表结构", "Smartly merge hard line breaks while keeping paragraphs and lists"))
                                if showsBlocks, let selectedBlockID, let block = blocks.first(where: { $0.id == selectedBlockID }) {
                                    Button {
                                        copyToClipboard(block.text, hint: L10n.t("已复制文本块", "Block Copied"))
                                    } label: {
                                        Label(L10n.t("复制所选", "Copy Block"), systemImage: "doc.on.doc")
                                    }
                                    .controlSize(.small)
                                }
                            }
                            if showsBlocks {
                                OCRBlockList(blocks: blocks, selectedID: $selectedBlockID, monospaced: state.readingMode == .codeIndent)
                                    .airWorkspaceCard(cornerRadius: 10)
                            } else {
                                sourceEditor
                            }
                        } else {
                            sourceEditor
                        }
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
                                    Button(L10n.t("复制双语", "Copy Bilingual")) {
                                        copyToClipboard(state.bilingualText, hint: L10n.t("已复制双语对照", "Copied bilingual"))
                                    }
                                    .buttonStyle(.link)
                                    .font(AirType.captionMedium)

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
                                .airWorkspaceCard(cornerRadius: 10)
                                .frame(minHeight: 120)
                        }
                    }
                }
            }
            .padding(14)
            .frame(minWidth: 380)
        }
    }

    private var sourceEditor: some View {
        TextEditor(text: $state.editableText)
            .font(.system(.body, design: state.readingMode == .codeIndent ? .monospaced : .default))
            .scrollContentBackground(.hidden)
            .padding(8)
            .airWorkspaceCard(cornerRadius: 10)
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
