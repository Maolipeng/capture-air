import AppIntents
import CaptureAirCore
import Foundation
import UniformTypeIdentifiers

extension Notification.Name {
    static let captureAirStartRegionFromIntent = Notification.Name("com.captureair.intent.startRegionCapture")
}

enum IntentOCRMode: String, AppEnum {
    case standard, codeIndent, tableMarkdown, tableTSV

    static let typeDisplayRepresentation: TypeDisplayRepresentation = "识别模式"
    static let caseDisplayRepresentations: [IntentOCRMode: DisplayRepresentation] = [
        .standard: "标准阅读",
        .codeIndent: "代码缩进",
        .tableMarkdown: "Markdown 表格",
        .tableTSV: "TSV 表格"
    ]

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

    static let typeDisplayRepresentation: TypeDisplayRepresentation = "美化背景模板"
    static let caseDisplayRepresentations: [IntentBeautifyPreset: DisplayRepresentation] = [
        .ocean: "深海蓝",
        .twilight: "暮色紫",
        .mint: "薄荷青",
        .sunset: "落日橙",
        .slate: "极简灰",
        .solidWhite: "纯白",
        .solidDark: "纯黑"
    ]

    var corePreset: BackgroundPreset {
        BackgroundPreset(rawValue: rawValue) ?? .ocean
    }
}

struct StartRegionCaptureIntent: AppIntent {
    static let title: LocalizedStringResource = "开始区域截图"
    static let description = IntentDescription("唤起拾屏区域框选截图流程。")
    static let openAppWhenRun: Bool = true

    @MainActor
    func perform() async throws -> some IntentResult {
        NotificationCenter.default.post(name: .captureAirStartRegionFromIntent, object: nil)
        return .result()
    }
}

struct RecognizeImageTextIntent: AppIntent {
    static let title: LocalizedStringResource = "识别图片文字"
    static let description = IntentDescription("使用拾屏本机 Vision OCR 识别传入图片中的文字。")
    static let openAppWhenRun: Bool = false

    @Parameter(title: "图片文件", supportedTypeIdentifiers: ["public.image"])
    var imageFile: IntentFile

    @Parameter(title: "读取模式", default: .standard)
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
    static let title: LocalizedStringResource = "用指定模板导出图片"
    static let description = IntentDescription("为传入图片套用美化圆角与阴影背景并导出 PNG。")
    static let openAppWhenRun: Bool = false

    @Parameter(title: "图片文件", supportedTypeIdentifiers: ["public.image"])
    var imageFile: IntentFile

    @Parameter(title: "背景模板", default: .ocean)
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
        let outFile = IntentFile(data: png, filename: "拾屏美化导出.png", type: .png)
        return .result(value: outFile)
    }
}

struct CaptureAirShortcutsProvider: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: StartRegionCaptureIntent(),
            phrases: ["用 \(.applicationName) 区域截图", "打开 \(.applicationName) 截图"],
            shortTitle: "区域截图",
            systemImageName: "viewfinder"
        )
        AppShortcut(
            intent: RecognizeImageTextIntent(),
            phrases: ["用 \(.applicationName) 识别图片文字"],
            shortTitle: "识别图片文字",
            systemImageName: "text.viewfinder"
        )
        AppShortcut(
            intent: ExportBeautifiedImageIntent(),
            phrases: ["用 \(.applicationName) 美化导出图片"],
            shortTitle: "模板美化导出",
            systemImageName: "sparkles.rectangle.stack"
        )
    }
}
