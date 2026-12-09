import AppIntents
import CaptureAirCore
import Foundation
import UniformTypeIdentifiers

extension Notification.Name {
    static let captureAirStartRegionFromIntent = Notification.Name("com.captureair.intent.startRegionCapture")
}

enum IntentOCRMode: String, AppEnum {
    case standard, codeIndent, tableMarkdown, tableTSV

    static var typeDisplayRepresentation: TypeDisplayRepresentation {
        TypeDisplayRepresentation(name: LocalizedStringResource(stringLiteral: L10n.t("识别模式", "Reading Mode")))
    }

    static var caseDisplayRepresentations: [IntentOCRMode: DisplayRepresentation] {
        [
            .standard: DisplayRepresentation(title: LocalizedStringResource(stringLiteral: L10n.t("标准阅读", "Standard"))),
            .codeIndent: DisplayRepresentation(title: LocalizedStringResource(stringLiteral: L10n.t("代码缩进", "Code Indentation"))),
            .tableMarkdown: DisplayRepresentation(title: LocalizedStringResource(stringLiteral: L10n.t("Markdown 表格", "Markdown Table"))),
            .tableTSV: DisplayRepresentation(title: LocalizedStringResource(stringLiteral: L10n.t("TSV 表格", "TSV Table")))
        ]
    }

    var coreMode: OCRReadingMode {
        switch self {
        case .standard: .standard
        case .codeIndent: .codeIndent
        case .tableMarkdown: .tableMarkdown
        case .tableTSV: .tableTSV
        }
    }
}

enum IntentBeautifyPreset: String, AppEnum {
    case ocean, twilight, mint, sunset, slate, solidWhite, solidDark

    static var typeDisplayRepresentation: TypeDisplayRepresentation {
        TypeDisplayRepresentation(name: LocalizedStringResource(stringLiteral: L10n.t("美化背景模板", "Beautify Background")))
    }

    static var caseDisplayRepresentations: [IntentBeautifyPreset: DisplayRepresentation] {
        [
            .ocean: DisplayRepresentation(title: LocalizedStringResource(stringLiteral: L10n.t("深海蓝", "Ocean"))),
            .twilight: DisplayRepresentation(title: LocalizedStringResource(stringLiteral: L10n.t("暮色紫", "Twilight"))),
            .mint: DisplayRepresentation(title: LocalizedStringResource(stringLiteral: L10n.t("薄荷青", "Mint"))),
            .sunset: DisplayRepresentation(title: LocalizedStringResource(stringLiteral: L10n.t("落日橙", "Sunset"))),
            .slate: DisplayRepresentation(title: LocalizedStringResource(stringLiteral: L10n.t("极简灰", "Slate"))),
            .solidWhite: DisplayRepresentation(title: LocalizedStringResource(stringLiteral: L10n.t("纯白", "Solid White"))),
            .solidDark: DisplayRepresentation(title: LocalizedStringResource(stringLiteral: L10n.t("纯黑", "Solid Dark")))
        ]
    }

    var corePreset: BackgroundPreset {
        BackgroundPreset(rawValue: rawValue) ?? .ocean
    }
}

struct StartRegionCaptureIntent: AppIntent {
    static var title: LocalizedStringResource {
        LocalizedStringResource(stringLiteral: L10n.t("开始区域截图", "Start Area Capture"))
    }
    static var description: IntentDescription {
        IntentDescription(LocalizedStringResource(stringLiteral: L10n.t("唤起拾屏区域框选截图流程。", "Start Capture Air's interactive area screenshot flow.")))
    }
    static let openAppWhenRun: Bool = true

    @MainActor
    func perform() async throws -> some IntentResult {
        NotificationCenter.default.post(name: .captureAirStartRegionFromIntent, object: nil)
        return .result()
    }
}

struct RecognizeImageTextIntent: AppIntent {
    static var title: LocalizedStringResource {
        LocalizedStringResource(stringLiteral: L10n.t("识别图片文字", "Recognize Text in Image"))
    }
    static var description: IntentDescription {
        IntentDescription(LocalizedStringResource(stringLiteral: L10n.t("使用拾屏本机 Vision OCR 识别传入图片中的文字。", "Extract text from an image using Capture Air's on-device Vision OCR.")))
    }
    static let openAppWhenRun: Bool = false

    @Parameter(title: LocalizedStringResource(stringLiteral: L10n.t("图片文件", "Image File")), supportedTypeIdentifiers: ["public.image"])
    var imageFile: IntentFile

    @Parameter(title: LocalizedStringResource(stringLiteral: L10n.t("读取模式", "Reading Mode")), default: .standard)
    var mode: IntentOCRMode

    func perform() async throws -> some IntentResult & ReturnsValue<String> {
        let tempURL = FileManager.default.temporaryDirectory
            .appending(path: "capture-air-intent-ocr-\(UUID()).png")
        try imageFile.data.write(to: tempURL, options: .atomic)
        defer { try? FileManager.default.removeItem(at: tempURL) }

        let image = try ImageDocument.loadNormalizedImage(from: tempURL)
        let result = try VisionService.analyze(image)
        return .result(value: result.formattedText(mode: mode.coreMode))
    }
}

struct ExportBeautifiedImageIntent: AppIntent {
    static var title: LocalizedStringResource {
        LocalizedStringResource(stringLiteral: L10n.t("用指定模板导出图片", "Export Beautified Image"))
    }
    static var description: IntentDescription {
        IntentDescription(LocalizedStringResource(stringLiteral: L10n.t("为传入图片套用美化圆角与阴影背景并导出 PNG。", "Apply rounded corners, shadow, and a background preset and export as PNG.")))
    }
    static let openAppWhenRun: Bool = false

    @Parameter(title: LocalizedStringResource(stringLiteral: L10n.t("图片文件", "Image File")), supportedTypeIdentifiers: ["public.image"])
    var imageFile: IntentFile

    @Parameter(title: LocalizedStringResource(stringLiteral: L10n.t("背景模板", "Background Preset")), default: .ocean)
    var background: IntentBeautifyPreset

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<IntentFile> {
        let tempURL = FileManager.default.temporaryDirectory
            .appending(path: "capture-air-intent-exp-\(UUID()).png")
        try imageFile.data.write(to: tempURL, options: .atomic)
        defer { try? FileManager.default.removeItem(at: tempURL) }

        let image = try ImageDocument.loadNormalizedImage(from: tempURL)
        var doc = ImageDocument(sourceImage: image, sourceScale: 2.0)
        doc.mutate {
            $0.beautify = BeautifyStyle(enabled: true, padding: 48, cornerRadius: 14, shadowRadius: 24, background: background.corePreset)
        }
        let rendered = try doc.renderComposite(scale: .original2x)
        let png = try ImageDocument.pngData(rendered)
        let outFile = IntentFile(data: png, filename: L10n.t("拾屏美化导出.png", "CaptureAir-Beautified.png"), type: .png)
        return .result(value: outFile)
    }
}

private func makeShortcutPhrase<Intent: AppIntent>(prefix: String, suffix: String) -> AppShortcutPhrase<Intent> {
    var interpolation = AppShortcutPhrase<Intent>.StringInterpolation(
        literalCapacity: prefix.count + suffix.count,
        interpolationCount: 1
    )
    interpolation.appendLiteral(prefix)
    interpolation.appendInterpolation(.applicationName)
    interpolation.appendLiteral(suffix)
    return AppShortcutPhrase(stringInterpolation: interpolation)
}

struct CaptureAirShortcutsProvider: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: StartRegionCaptureIntent(),
            phrases: [
                makeShortcutPhrase(prefix: L10n.t("用 ", "Capture area with "), suffix: L10n.t(" 区域截图", "")),
                makeShortcutPhrase(prefix: L10n.t("打开 ", "Open "), suffix: L10n.t(" 截图", " capture"))
            ],
            shortTitle: LocalizedStringResource(stringLiteral: L10n.t("区域截图", "Capture Area")),
            systemImageName: "viewfinder"
        )
        AppShortcut(
            intent: RecognizeImageTextIntent(),
            phrases: [
                makeShortcutPhrase(prefix: L10n.t("用 ", "Recognize text with "), suffix: L10n.t(" 识别图片文字", ""))
            ],
            shortTitle: LocalizedStringResource(stringLiteral: L10n.t("识别图片文字", "Recognize Text")),
            systemImageName: "text.viewfinder"
        )
        AppShortcut(
            intent: ExportBeautifiedImageIntent(),
            phrases: [
                makeShortcutPhrase(prefix: L10n.t("用 ", "Beautify image with "), suffix: L10n.t(" 美化导出图片", ""))
            ],
            shortTitle: LocalizedStringResource(stringLiteral: L10n.t("模板美化导出", "Beautify Export")),
            systemImageName: "sparkles.rectangle.stack"
        )
    }
}
