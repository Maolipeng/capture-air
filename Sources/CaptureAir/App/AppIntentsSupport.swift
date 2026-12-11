import AppIntents
import AppKit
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

struct SuperActionWorkflowEntity: AppEntity {
    static var typeDisplayRepresentation: TypeDisplayRepresentation {
        TypeDisplayRepresentation(name: LocalizedStringResource(stringLiteral: L10n.t("超级动作", "Super Action")))
    }

    static let defaultQuery = SuperActionWorkflowQuery()

    let id: UUID
    let name: String
    let stepCount: Int

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(
            title: LocalizedStringResource(stringLiteral: name.isEmpty ? L10n.t("未命名动作", "Untitled Action") : name),
            subtitle: LocalizedStringResource(stringLiteral: L10n.t("\(stepCount) 个步骤", "\(stepCount) steps"))
        )
    }
}

struct SuperActionWorkflowQuery: EntityQuery {
    fileprivate static func loadWorkflows() -> [SuperActionWorkflow] {
        if let data = UserDefaults.standard.data(forKey: "superActionWorkflowsV1"),
           let decoded = try? JSONDecoder().decode([SuperActionWorkflow].self, from: data),
           !decoded.isEmpty {
            return decoded
        }
        return SuperActionWorkflow.builtInDefaults
    }

    func entities(for identifiers: [UUID]) async throws -> [SuperActionWorkflowEntity] {
        let all = Self.loadWorkflows()
        return identifiers.compactMap { id in
            guard let wf = all.first(where: { $0.id == id }) else { return nil }
            return SuperActionWorkflowEntity(id: wf.id, name: wf.name, stepCount: wf.steps.count)
        }
    }

    func suggestedEntities() async throws -> [SuperActionWorkflowEntity] {
        Self.loadWorkflows().map { SuperActionWorkflowEntity(id: $0.id, name: $0.name, stepCount: $0.steps.count) }
    }
}

struct RunSuperActionIntent: AppIntent {
    static var title: LocalizedStringResource {
        LocalizedStringResource(stringLiteral: L10n.t("运行超级动作", "Run Super Action"))
    }
    static var description: IntentDescription {
        IntentDescription(LocalizedStringResource(stringLiteral: L10n.t(
            "对传入图片执行拾屏中已配置的超级动作（支持美化、水印、OCR、保存、快捷指令与脚本）。",
            "Run a configured Capture Air Super Action on an image (supports beautify, watermark, OCR, save, Shortcuts, and scripts)."
        )))
    }
    static let openAppWhenRun: Bool = false

    @Parameter(title: LocalizedStringResource(stringLiteral: L10n.t("超级动作", "Super Action")))
    var workflow: SuperActionWorkflowEntity

    @Parameter(title: LocalizedStringResource(stringLiteral: L10n.t("图片文件", "Image File")), supportedTypeIdentifiers: ["public.image"])
    var imageFile: IntentFile

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<String> {
        guard let target = SuperActionWorkflowQuery.loadWorkflows().first(where: { $0.id == workflow.id }) else {
            throw NSError(domain: "CaptureAirIntent", code: 404, userInfo: [
                NSLocalizedDescriptionKey: L10n.t("未找到所选超级动作。", "Selected Super Action was not found.")
            ])
        }
        if let unsupported = target.steps.first(where: { step in
            switch step {
            case .pinImage, .stashImage, .openInAI: true
            default: false
            }
        }) {
            throw NSError(domain: "CaptureAirIntent", code: 422, userInfo: [
                NSLocalizedDescriptionKey: L10n.t(
                    "步骤「\(unsupported.title)」需要在拾屏的超级动作窗口运行。",
                    "Run this workflow in the Capture Air Super Actions window to use “\(unsupported.title)”."
                )
            ])
        }
        if let error = target.validationErrors().first {
            throw NSError(domain: "CaptureAirIntent", code: 422, userInfo: [NSLocalizedDescriptionKey: error])
        }

        let tempURL = FileManager.default.temporaryDirectory
            .appending(path: "capture-air-intent-sa-\(UUID()).png")
        try imageFile.data.write(to: tempURL, options: .atomic)
        defer { try? FileManager.default.removeItem(at: tempURL) }

        let image = try ImageDocument.loadNormalizedImage(from: tempURL)
        let doc = ImageDocument(sourceImage: image, sourceScale: 2.0, sourceAppName: imageFile.filename)
        var capturedText: String?

        let callbacks = SuperActionCallbacks(
            copyImage: { img in
                let png = try ImageDocument.pngData(img)
                let pb = NSPasteboard.general
                pb.clearContents()
                pb.setData(png, forType: .png)
            },
            copyText: { text in
                capturedText = text
                let pb = NSPasteboard.general
                pb.clearContents()
                pb.setString(text, forType: .string)
            },
            saveImage: { img, appName in
                let png = try ImageDocument.pngData(img)
                let savedDir = UserDefaults.standard.string(forKey: "quickSaveDirectoryPath")
                    ?? (FileManager.default.urls(for: .picturesDirectory, in: .userDomainMask).first?
                        .appending(path: L10n.appName, directoryHint: .isDirectory).path
                        ?? (NSHomeDirectory() + "/Pictures/" + L10n.appName))
                let template = UserDefaults.standard.string(forKey: "filenameTemplate") ?? "\(L10n.appName) {date} {time} {app}"
                let baseName = ImageDocument.formatFilename(template: template, appName: appName)
                return try ScreenshotOutput.save(
                    png, in: URL(fileURLWithPath: savedDir, isDirectory: true), baseName: baseName, extension: "png"
                )
            },
            pinImage: { _, _ in },
            stashImage: { _, _ in },
            openInAI: { _, _, _ in },
            runShortcut: { name, input, outputMode, timeoutSeconds in
                let out = try await SuperActionExternalExecutor.runShortcut(
                    name: name, input: input, outputMode: outputMode, timeoutSeconds: timeoutSeconds
                )
                if let t = out.text { capturedText = t }
                return out
            },
            runShellScript: { shell, script, input, outputMode, timeoutSeconds in
                let out = try await SuperActionExternalExecutor.runShellScript(
                    shell: shell, script: script, input: input, outputMode: outputMode, timeoutSeconds: timeoutSeconds
                )
                if let t = out.text { capturedText = t }
                return out
            }
        )

        let results = await SuperActionRunner.execute(
            workflow: target,
            document: doc,
            context: SuperActionRunContext(),
            callbacks: callbacks
        ) { _ in }

        if let failed = results.first(where: { if case .failed = $0.status { return true }; return false }),
           case .failed(let message) = failed.status {
            throw NSError(domain: "CaptureAirIntent", code: 500, userInfo: [NSLocalizedDescriptionKey: message])
        }

        if let capturedText, !capturedText.isEmpty {
            return .result(value: capturedText)
        }
        let summary = results.compactMap { step -> String? in
            switch step.status {
            case .succeeded(let msg): return "\(step.title): \(msg)"
            case .skipped(let msg): return "\(step.title): \(msg)"
            default: return nil
            }
        }.joined(separator: "\n")
        return .result(value: summary.isEmpty ? L10n.t("超级动作已完成。", "Super Action completed.") : summary)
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
        AppShortcut(
            intent: RunSuperActionIntent(),
            phrases: [
                makeShortcutPhrase(prefix: L10n.t("用 ", "Run Super Action with "), suffix: L10n.t(" 运行超级动作", ""))
            ],
            shortTitle: LocalizedStringResource(stringLiteral: L10n.t("运行超级动作", "Run Super Action")),
            systemImageName: "wand.and.stars"
        )
    }
}
