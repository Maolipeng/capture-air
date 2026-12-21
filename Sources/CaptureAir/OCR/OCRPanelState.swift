import AppKit
import CaptureAirCore
import Foundation
import Observation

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

    func unwrapLineBreaks() {
        editableText = OCRTextFormatter.unwrapHardLineBreaks(editableText)
    }

    var bilingualText: String {
        let src = editableText.trimmingCharacters(in: .whitespacesAndNewlines)
        let dst = translatedText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !src.isEmpty, !dst.isEmpty else { return dst.isEmpty ? src : dst }
        return "\(src)\n\n---\n\n\(dst)"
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
