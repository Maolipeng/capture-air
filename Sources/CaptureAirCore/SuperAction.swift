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
        }
    }

    public var isConfigurable: Bool {
        switch self {
        case .beautify, .watermark, .retro, .ocr, .openInAI: true
        case .copyImage, .copyText, .saveImage, .pinImage, .stashImage: false
        }
    }

    public var acceptedInput: Set<SuperActionIOType> {
        switch self {
        case .beautify, .watermark, .retro, .ocr, .copyImage, .saveImage, .pinImage, .stashImage:
            [.image]
        case .copyText:
            [.text]
        case .openInAI:
            [.image, .text]
        }
    }

    public func outputType(given input: SuperActionIOType) -> SuperActionIOType {
        switch self {
        case .ocr: .text
        default: input
        }
    }

    public var requiresExternalConfirmation: Bool {
        if case .openInAI = self { return true }
        return false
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

    /// Validates that every step's input matches the previous step's output type.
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
                name: L10n.t("截图 → 识别文字 → 复制", "Capture → OCR → Copy Text"),
                inputType: .image,
                steps: [.ocr(.standard), .copyText]
            ),
            SuperActionWorkflow(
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
                name: L10n.t("截图 → 识别代码 → 复制", "Capture → Code OCR → Copy"),
                inputType: .image,
                steps: [.ocr(.codeIndent), .copyText]
            ),
            SuperActionWorkflow(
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

    public init(runID: UUID = UUID()) {
        self.runID = runID
    }

    public func recordSave(stepIndex: Int, url: URL) {
        savedFileByStep[stepIndex] = url
    }

    public func recordStash(stepIndex: Int) {
        stashedSteps.insert(stepIndex)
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

    public init(
        copyImage: @escaping (CGImage) throws -> Void,
        copyText: @escaping (String) throws -> Void,
        saveImage: @escaping (CGImage, String?) throws -> URL,
        pinImage: @escaping (CGImage, CGFloat) -> Void,
        stashImage: @escaping (CGImage, String?) throws -> Void,
        openInAI: @escaping (CGImage?, String?, String) -> Void
    ) {
        self.copyImage = copyImage
        self.copyText = copyText
        self.saveImage = saveImage
        self.pinImage = pinImage
        self.stashImage = stashImage
        self.openInAI = openInAI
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

        for (idx, step) in workflow.steps.enumerated() {
            results[idx].status = .running
            onProgress(results)

            do {
                switch step {
                case .beautify(let style):
                    let base = try currentImage ?? doc.renderComposite(scale: .original2x, includeDecorations: false)
                    var applied = style
                    applied.enabled = true
                    currentImage = try ImageDocument.renderBeautifyTransform(base, style: applied, scale: doc.sourceScale)
                    results[idx].status = .succeeded(L10n.t("已应用美化画布", "Beautify applied"))

                case .watermark(let wm):
                    let base = try currentImage ?? doc.renderComposite(scale: .original2x, includeDecorations: false)
                    var applied = wm
                    applied.enabled = true
                    currentImage = try ImageDocument.renderWatermarkTransform(base, style: applied)
                    results[idx].status = .succeeded(L10n.t("已添加水印", "Watermark added"))

                case .retro(let retro):
                    let base = try currentImage ?? doc.renderComposite(scale: .original2x, includeDecorations: false)
                    var applied = retro
                    applied.enabled = true
                    currentImage = ImageDocument.renderRetroTransform(base, style: applied)
                    results[idx].status = .succeeded(L10n.t("已应用复古胶片质感", "Retro film applied"))

                case .ocr(let mode):
                    let img = try currentImage ?? doc.renderForAnalysis()
                    let analysis = try await Task.detached(priority: .userInitiated) {
                        try VisionService.analyze(img)
                    }.value
                    currentText = analysis.formattedText(mode: mode)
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
                    let img = try currentText == nil ? (currentImage ?? doc.renderForAnalysis()) : nil
                    callbacks.openInAI(img, currentText, presetTitle)
                    results[idx].status = .succeeded(L10n.t("已打开 AI 发送前预览", "Opened AI preview"))
                }
            } catch {
                results[idx].status = .failed(error.localizedDescription)
                onProgress(results)
                return results
            }
            onProgress(results)
        }

        return results
    }
}
