import CoreGraphics
import Foundation

public enum SuperActionIOType: String, Codable, Equatable, Sendable {
    case image
    case text
    case recording

    public var title: String {
        switch self {
        case .image: L10n.t("图片", "Image")
        case .text: L10n.t("文本", "Text")
        case .recording: L10n.t("录屏", "Recording")
        }
    }
}

public enum SuperActionExternalOutputMode: String, Codable, CaseIterable, Identifiable, Equatable, Sendable {
    case passthrough
    case text
    case image

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .passthrough: L10n.t("透传原内容", "Pass Through")
        case .text: L10n.t("接收文本输出", "Capture Text")
        case .image: L10n.t("接收图片输出", "Capture Image")
        }
    }
}

public enum SuperActionShellKind: String, Codable, CaseIterable, Identifiable, Equatable, Sendable {
    case zsh
    case bash
    case python3

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .zsh: "zsh"
        case .bash: "bash"
        case .python3: "python3"
        }
    }

    public var executablePath: String {
        switch self {
        case .zsh: "/bin/zsh"
        case .bash: "/bin/bash"
        case .python3: "/usr/bin/python3"
        }
    }
}

public struct SuperActionExternalInput: Sendable {
    public let inputType: SuperActionIOType
    public let image: CGImage?
    public let text: String?
    public let sourceAppName: String?

    public init(inputType: SuperActionIOType, image: CGImage?, text: String?, sourceAppName: String?) {
        self.inputType = inputType
        self.image = image
        self.text = text
        self.sourceAppName = sourceAppName
    }
}

public struct SuperActionExternalOutput: Sendable {
    public let text: String?
    public let image: CGImage?
    public let summary: String

    public init(text: String? = nil, image: CGImage? = nil, summary: String) {
        self.text = text
        self.image = image
        self.summary = summary
    }
}

public enum SuperActionStepKind: Codable, Equatable, Sendable {
    case beautify(BeautifyStyle)
    case watermark(WatermarkStyle)
    case retro(RetroStyle)
    case ocr(OCRReadingMode)
    case copyImage
    case copyText
    case saveImage
    case pinImage
    case stashImage
    case openInAI(presetTitle: String)
    case runShortcut(name: String, outputMode: SuperActionExternalOutputMode = .passthrough, timeoutSeconds: Int = 30)
    case runShellScript(shell: SuperActionShellKind = .zsh, script: String, outputMode: SuperActionExternalOutputMode = .passthrough, timeoutSeconds: Int = 30)

    public var title: String {
        switch self {
        case .beautify(let s): L10n.t("美化背景（\(s.background.title)）", "Beautify (\(s.background.title))")
        case .watermark(let w):
            L10n.t(
                "添加水印（\(w.text.isEmpty ? "未命名" : w.text)\(w.tiled ? " · 平铺" : "")）",
                "Watermark (\(w.text.isEmpty ? "Untitled" : w.text)\(w.tiled ? " · Tiled" : ""))"
            )
        case .retro(let r): L10n.t("复古胶片（\(Int((r.intensity * 100).rounded()))%）", "Retro Film (\(Int((r.intensity * 100).rounded()))%)")
        case .ocr(let m): L10n.t("本机 OCR（\(m.title)）", "On-Device OCR (\(m.title))")
        case .copyImage: L10n.t("复制图片", "Copy Image")
        case .copyText: L10n.t("复制文本", "Copy Text")
        case .saveImage: L10n.t("快速保存图片", "Quick Save Image")
        case .pinImage: L10n.t("置顶贴图", "Pin to Screen")
        case .stashImage: L10n.t("收纳到晾衣架", "Save to Stash")
        case .openInAI(let p): L10n.t("发送到 AI 预览（\(p.isEmpty ? "默认" : p)）", "Send to AI Preview (\(p.isEmpty ? "Default" : p))")
        case .runShortcut(let name, _, _):
            L10n.t(
                "运行快捷指令（\(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "未选择" : name.trimmingCharacters(in: .whitespacesAndNewlines))）",
                "Run Shortcut (\(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "Unselected" : name.trimmingCharacters(in: .whitespacesAndNewlines)))"
            )
        case .runShellScript(let shell, _, _, _):
            L10n.t("运行 \(shell.title) 脚本", "Run \(shell.title) Script")
        }
    }

    public var isConfigurable: Bool {
        switch self {
        case .beautify, .watermark, .retro, .ocr, .openInAI, .runShortcut, .runShellScript: true
        case .copyImage, .copyText, .saveImage, .pinImage, .stashImage: false
        }
    }

    public var acceptedInput: Set<SuperActionIOType> {
        switch self {
        case .beautify, .watermark, .retro, .ocr, .copyImage, .saveImage, .pinImage, .stashImage:
            [.image]
        case .copyText:
            [.text]
        case .openInAI, .runShortcut, .runShellScript:
            [.image, .text]
        }
    }

    public func outputType(given input: SuperActionIOType) -> SuperActionIOType {
        switch self {
        case .ocr: .text
        case .runShortcut(_, let mode, _), .runShellScript(_, _, let mode, _):
            switch mode {
            case .passthrough: input
            case .text: .text
            case .image: .image
            }
        default: input
        }
    }

    public var requiresExternalConfirmation: Bool {
        switch self {
        case .openInAI, .runShortcut, .runShellScript: true
        default: false
        }
    }

    public var configurationError: String? {
        switch self {
        case .runShortcut(let name, _, _):
            if name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return L10n.t("请先选择或填写快捷指令名称", "Choose or enter a Shortcut name")
            }
            return nil
        case .runShellScript(_, let script, _, _):
            if script.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return L10n.t("请先填写要执行的脚本内容", "Enter a script to execute")
            }
            return nil
        default:
            return nil
        }
    }
}

public struct SuperActionWorkflow: Identifiable, Codable, Equatable, Sendable {
    public let id: UUID
    public var version: Int
    public var name: String
    public var inputType: SuperActionIOType
    public var steps: [SuperActionStepKind]

    public init(
        id: UUID = UUID(),
        version: Int = 1,
        name: String,
        inputType: SuperActionIOType = .image,
        steps: [SuperActionStepKind]
    ) {
        self.id = id
        self.version = version
        self.name = name
        self.inputType = inputType
        self.steps = steps
    }

    /// Returns per-step validation issues keyed by step index for inline UI diagnostics.
    public func stepValidationErrors() -> [Int: String] {
        var map: [Int: String] = [:]
        var current = inputType
        for (idx, step) in steps.enumerated() {
            if !step.acceptedInput.contains(current) {
                map[idx] = L10n.t("无法接受上一步输出的「\(current.title)」", "Cannot accept '\(current.title)' from previous step")
            } else {
                if let configError = step.configurationError {
                    map[idx] = configError
                }
                current = step.outputType(given: current)
            }
        }
        return map
    }

    /// Returns the `(input, output)` IO types flowing through each step.
    public func stepIOFlow() -> [(input: SuperActionIOType, output: SuperActionIOType)] {
        var result: [(SuperActionIOType, SuperActionIOType)] = []
        var current = inputType
        for step in steps {
            let out = step.acceptedInput.contains(current) ? step.outputType(given: current) : current
            result.append((current, out))
            current = out
        }
        return result
    }

    /// Validates that every step's input matches the previous step's output type and required configuration is set.
    public func validationErrors() -> [String] {
        guard !steps.isEmpty else { return [L10n.t("流程至少需要 1 个步骤。", "Workflow requires at least 1 step.")] }
        var errors: [String] = []
        var current = inputType
        for (idx, step) in steps.enumerated() {
            if !step.acceptedInput.contains(current) {
                errors.append(L10n.t(
                    "第 \(idx + 1) 步「\(step.title)」无法接受上一步输出的「\(current.title)」。",
                    "Step \(idx + 1) '\(step.title)' cannot accept '\(current.title)' from the previous step."
                ))
            } else {
                if let configError = step.configurationError {
                    errors.append(L10n.t("第 \(idx + 1) 步：\(configError)。", "Step \(idx + 1): \(configError)."))
                }
                current = step.outputType(given: current)
            }
        }
        return errors
    }

    public mutating func moveStep(from sourceIndex: Int, to destinationIndex: Int) {
        guard steps.indices.contains(sourceIndex),
              steps.indices.contains(destinationIndex),
              sourceIndex != destinationIndex else { return }
        let moved = steps.remove(at: sourceIndex)
        steps.insert(moved, at: destinationIndex)
        version += 1
    }

    public var isValid: Bool { validationErrors().isEmpty }

    public static var builtInDefaults: [SuperActionWorkflow] {
        [
            SuperActionWorkflow(
                id: UUID(uuidString: "9AECD8E4-A635-460F-86CE-3882FFEF4D8C")!,
                name: L10n.t("截图 → 识别文字 → 复制", "Capture → OCR → Copy Text"),
                inputType: .image,
                steps: [.ocr(.standard), .copyText]
            ),
            SuperActionWorkflow(
                id: UUID(uuidString: "95783C9C-BCFA-48FB-AB85-DAFD446ADC63")!,
                name: L10n.t("截图 → 美化 + 水印 → 保存 → 晾衣架", "Capture → Beautify + Watermark → Save → Stash"),
                inputType: .image,
                steps: [
                    .beautify(BeautifyStyle(enabled: true, padding: 48, cornerRadius: 14, shadowRadius: 24, background: .ocean)),
                    .watermark(WatermarkStyle(enabled: true, text: "Capture Air", opacity: 0.36, tiled: false, colorMode: .auto)),
                    .saveImage,
                    .stashImage
                ]
            ),
            SuperActionWorkflow(
                id: UUID(uuidString: "68868F15-DADA-4E43-845E-730E5773E1B0")!,
                name: L10n.t("截图 → 识别代码 → 复制", "Capture → Code OCR → Copy"),
                inputType: .image,
                steps: [.ocr(.codeIndent), .copyText]
            ),
            SuperActionWorkflow(
                id: UUID(uuidString: "B7239550-6356-4314-B48B-C69E2E75040F")!,
                name: L10n.t("截图 → 发给 AI 解释（确认后发送）", "Capture → Explain with AI (Preview)"),
                inputType: .image,
                steps: [.openInAI(presetTitle: L10n.t("解释图片", "Explain Screenshot"))]
            )
        ]
    }
}

public struct SuperActionStepResult: Identifiable, Sendable {
    public enum Status: Equatable, Sendable {
        case pending, running, succeeded(String), skipped(String), failed(String)
    }

    public let id: Int
    public let title: String
    public var status: Status
}

/// Idempotent execution context for a Super Action run.
/// Retrying with the same `runID` skips already-completed file saves to prevent duplicates.
@MainActor
public final class SuperActionRunContext {
    public let runID: UUID
    public private(set) var savedFileByStep: [Int: URL] = [:]
    public private(set) var stashedSteps: Set<Int> = []
    public private(set) var externalOutputsByStep: [Int: SuperActionExternalOutput] = [:]

    public init(runID: UUID = UUID()) {
        self.runID = runID
    }

    public func recordSave(stepIndex: Int, url: URL) {
        savedFileByStep[stepIndex] = url
    }

    public func recordStash(stepIndex: Int) {
        stashedSteps.insert(stepIndex)
    }

    public func recordExternalOutput(stepIndex: Int, output: SuperActionExternalOutput) {
        externalOutputsByStep[stepIndex] = output
    }
}

@MainActor
public struct SuperActionCallbacks {
    public var copyImage: (CGImage) throws -> Void
    public var copyText: (String) throws -> Void
    public var saveImage: (CGImage, String?) throws -> URL
    public var pinImage: (CGImage, CGFloat) -> Void
    public var stashImage: (CGImage, String?) throws -> Void
    public var openInAI: (CGImage?, String?, String) -> Void
    public var runShortcut: ((_ name: String, _ input: SuperActionExternalInput, _ outputMode: SuperActionExternalOutputMode, _ timeoutSeconds: Int) async throws -> SuperActionExternalOutput)?
    public var runShellScript: ((_ shell: SuperActionShellKind, _ script: String, _ input: SuperActionExternalInput, _ outputMode: SuperActionExternalOutputMode, _ timeoutSeconds: Int) async throws -> SuperActionExternalOutput)?

    public init(
        copyImage: @escaping (CGImage) throws -> Void,
        copyText: @escaping (String) throws -> Void,
        saveImage: @escaping (CGImage, String?) throws -> URL,
        pinImage: @escaping (CGImage, CGFloat) -> Void,
        stashImage: @escaping (CGImage, String?) throws -> Void,
        openInAI: @escaping (CGImage?, String?, String) -> Void,
        runShortcut: ((_ name: String, _ input: SuperActionExternalInput, _ outputMode: SuperActionExternalOutputMode, _ timeoutSeconds: Int) async throws -> SuperActionExternalOutput)? = nil,
        runShellScript: ((_ shell: SuperActionShellKind, _ script: String, _ input: SuperActionExternalInput, _ outputMode: SuperActionExternalOutputMode, _ timeoutSeconds: Int) async throws -> SuperActionExternalOutput)? = nil
    ) {
        self.copyImage = copyImage
        self.copyText = copyText
        self.saveImage = saveImage
        self.pinImage = pinImage
        self.stashImage = stashImage
        self.openInAI = openInAI
        self.runShortcut = runShortcut
        self.runShellScript = runShellScript
    }
}

public enum SuperActionRunner {
    @MainActor
    public static func execute(
        workflow: SuperActionWorkflow,
        document initialDoc: ImageDocument,
        context: SuperActionRunContext,
        callbacks: SuperActionCallbacks,
        onProgress: @escaping ([SuperActionStepResult]) -> Void
    ) async -> [SuperActionStepResult] {
        let validation = workflow.validationErrors()
        var results = workflow.steps.enumerated().map {
            SuperActionStepResult(id: $0.offset, title: $0.element.title, status: .pending)
        }
        if let firstErr = validation.first {
            if !results.isEmpty { results[0].status = .failed(firstErr) }
            onProgress(results)
            return results
        }

        let doc = initialDoc
        var currentImage: CGImage?
        var currentText: String?
        var currentIO: SuperActionIOType = workflow.inputType

        for (idx, step) in workflow.steps.enumerated() {
            if Task.isCancelled {
                results[idx].status = .failed(L10n.t("已取消运行", "Cancelled"))
                onProgress(results)
                return results
            }
            results[idx].status = .running
            onProgress(results)

            do {
                switch step {
                case .beautify(let style):
                    let base = try currentImage ?? doc.renderComposite(scale: .original2x, includeDecorations: false)
                    var applied = style
                    applied.enabled = true
                    currentImage = try ImageDocument.renderBeautifyTransform(base, style: applied, scale: doc.sourceScale)
                    currentIO = .image
                    results[idx].status = .succeeded(L10n.t("已应用美化画布", "Beautify applied"))

                case .watermark(let wm):
                    let base = try currentImage ?? doc.renderComposite(scale: .original2x, includeDecorations: false)
                    var applied = wm
                    applied.enabled = true
                    currentImage = try ImageDocument.renderWatermarkTransform(base, style: applied)
                    currentIO = .image
                    results[idx].status = .succeeded(L10n.t("已添加水印", "Watermark added"))

                case .retro(let retro):
                    let base = try currentImage ?? doc.renderComposite(scale: .original2x, includeDecorations: false)
                    var applied = retro
                    applied.enabled = true
                    currentImage = ImageDocument.renderRetroTransform(base, style: applied)
                    currentIO = .image
                    results[idx].status = .succeeded(L10n.t("已应用复古胶片质感", "Retro film applied"))

                case .ocr(let mode):
                    let img = try currentImage ?? doc.renderForAnalysis()
                    let analysis = try await Task.detached(priority: .userInitiated) {
                        try VisionService.analyze(img)
                    }.value
                    currentText = analysis.formattedText(mode: mode)
                    currentIO = .text
                    results[idx].status = .succeeded(L10n.t("识别 \(analysis.blocks.count) 处文本", "Recognized \(analysis.blocks.count) text blocks"))

                case .copyImage:
                    let img = try currentImage ?? doc.renderComposite(scale: .original2x)
                    currentImage = img
                    try callbacks.copyImage(img)
                    results[idx].status = .succeeded(L10n.t("已复制图片", "Image copied"))

                case .copyText:
                    let text = currentText ?? ""
                    guard !text.isEmpty else {
                        results[idx].status = .failed(L10n.t("没有可复制的文本", "No text to copy"))
                        onProgress(results)
                        return results
                    }
                    try callbacks.copyText(text)
                    results[idx].status = .succeeded(L10n.t("已复制 \(text.count) 字", "Copied \(text.count) chars"))

                case .saveImage:
                    if let existing = context.savedFileByStep[idx] {
                        results[idx].status = .skipped(L10n.t("同次运行已保存：\(existing.lastPathComponent)", "Already saved in this run: \(existing.lastPathComponent)"))
                    } else {
                        let img = try currentImage ?? doc.renderComposite(scale: .original2x)
                        currentImage = img
                        let url = try callbacks.saveImage(img, doc.sourceAppName)
                        context.recordSave(stepIndex: idx, url: url)
                        results[idx].status = .succeeded(L10n.t("已保存：\(url.lastPathComponent)", "Saved: \(url.lastPathComponent)"))
                    }

                case .pinImage:
                    let img = try currentImage ?? doc.renderComposite(scale: .original2x)
                    currentImage = img
                    callbacks.pinImage(img, doc.sourceScale)
                    results[idx].status = .succeeded(L10n.t("已置顶贴图", "Pinned to screen"))

                case .stashImage:
                    if context.stashedSteps.contains(idx) {
                        results[idx].status = .skipped(L10n.t("同次运行已收纳", "Already stashed in this run"))
                    } else {
                        let img = try currentImage ?? doc.renderComposite(scale: .original2x)
                        currentImage = img
                        try callbacks.stashImage(img, doc.sourceAppName)
                        context.recordStash(stepIndex: idx)
                        results[idx].status = .succeeded(L10n.t("已收纳到晾衣架", "Saved to Stash"))
                    }

                case .openInAI(let presetTitle):
                    let img = try currentIO == .image ? (currentImage ?? doc.renderForAnalysis()) : nil
                    let txt = currentIO == .text ? currentText : nil
                    callbacks.openInAI(img, txt, presetTitle)
                    results[idx].status = .succeeded(L10n.t("已打开 AI 发送前预览", "Opened AI preview"))

                case .runShortcut(let name, let outputMode, let timeoutSeconds):
                    if let cached = context.externalOutputsByStep[idx] {
                        applyExternalOutput(cached, mode: outputMode, currentImage: &currentImage, currentText: &currentText, currentIO: &currentIO)
                        results[idx].status = .skipped(L10n.t("同次运行已完成：\(cached.summary)", "Already ran in this run: \(cached.summary)"))
                    } else {
                        guard let handler = callbacks.runShortcut else {
                            throw NSError(domain: "SuperAction", code: 1, userInfo: [
                                NSLocalizedDescriptionKey: L10n.t("当前环境未启用快捷指令执行器。", "Shortcut runner is unavailable in this environment.")
                            ])
                        }
                        let input = try makeExternalInput(currentIO: currentIO, currentImage: &currentImage, currentText: currentText, doc: doc)
                        let output = try await handler(name, input, outputMode, min(120, max(5, timeoutSeconds)))
                        context.recordExternalOutput(stepIndex: idx, output: output)
                        applyExternalOutput(output, mode: outputMode, currentImage: &currentImage, currentText: &currentText, currentIO: &currentIO)
                        results[idx].status = .succeeded(output.summary)
                    }

                case .runShellScript(let shell, let script, let outputMode, let timeoutSeconds):
                    if let cached = context.externalOutputsByStep[idx] {
                        applyExternalOutput(cached, mode: outputMode, currentImage: &currentImage, currentText: &currentText, currentIO: &currentIO)
                        results[idx].status = .skipped(L10n.t("同次运行已完成：\(cached.summary)", "Already ran in this run: \(cached.summary)"))
                    } else {
                        guard let handler = callbacks.runShellScript else {
                            throw NSError(domain: "SuperAction", code: 2, userInfo: [
                                NSLocalizedDescriptionKey: L10n.t("当前环境未启用脚本执行器。", "Script runner is unavailable in this environment.")
                            ])
                        }
                        let input = try makeExternalInput(currentIO: currentIO, currentImage: &currentImage, currentText: currentText, doc: doc)
                        let output = try await handler(shell, script, input, outputMode, min(120, max(5, timeoutSeconds)))
                        context.recordExternalOutput(stepIndex: idx, output: output)
                        applyExternalOutput(output, mode: outputMode, currentImage: &currentImage, currentText: &currentText, currentIO: &currentIO)
                        results[idx].status = .succeeded(output.summary)
                    }
                }
            } catch is CancellationError {
                results[idx].status = .failed(L10n.t("已取消运行", "Cancelled"))
                onProgress(results)
                return results
            } catch {
                results[idx].status = .failed(error.localizedDescription)
                onProgress(results)
                return results
            }
            onProgress(results)
        }

        return results
    }

    @MainActor
    private static func makeExternalInput(
        currentIO: SuperActionIOType,
        currentImage: inout CGImage?,
        currentText: String?,
        doc: ImageDocument
    ) throws -> SuperActionExternalInput {
        switch currentIO {
        case .image:
            let img = try currentImage ?? doc.renderComposite(scale: .original2x)
            currentImage = img
            return SuperActionExternalInput(inputType: .image, image: img, text: currentText, sourceAppName: doc.sourceAppName)
        case .text:
            return SuperActionExternalInput(inputType: .text, image: currentImage, text: currentText ?? "", sourceAppName: doc.sourceAppName)
        case .recording:
            return SuperActionExternalInput(inputType: .recording, image: currentImage, text: currentText, sourceAppName: doc.sourceAppName)
        }
    }

    private static func applyExternalOutput(
        _ output: SuperActionExternalOutput,
        mode: SuperActionExternalOutputMode,
        currentImage: inout CGImage?,
        currentText: inout String?,
        currentIO: inout SuperActionIOType
    ) {
        switch mode {
        case .passthrough:
            break
        case .text:
            currentText = output.text ?? ""
            currentIO = .text
        case .image:
            if let img = output.image {
                currentImage = img
            }
            currentIO = .image
        }
    }
}
