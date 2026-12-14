import CoreGraphics
import Darwin
import Foundation

public enum SuperActionExternalError: LocalizedError, Sendable {
    case executableMissing(String)
    case timedOut(Int)
    case nonZeroExit(Int32, String)
    case missingOutput(String)
    case invalidImageOutput

    public var errorDescription: String? {
        switch self {
        case .executableMissing(let path):
            L10n.t("未找到可执行程序：\(path)", "Executable not found: \(path)")
        case .timedOut(let seconds):
            L10n.t("执行超时（超过 \(seconds) 秒）", "Execution timed out after \(seconds)s")
        case .nonZeroExit(let code, let detail):
            detail.isEmpty
                ? L10n.t("退出码 \(code)", "Exited with status \(code)")
                : L10n.t("退出码 \(code)：\(detail)", "Exit \(code): \(detail)")
        case .missingOutput(let detail):
            detail
        case .invalidImageOutput:
            L10n.t("输出文件不是有效的图片格式。", "Output file is not a valid image.")
        }
    }
}

/// Safe, bounded, cancellable subprocess runner for macOS Shortcuts (`/usr/bin/shortcuts`)
/// and local shell scripts (`zsh` / `bash` / `python3`).
public enum SuperActionExternalExecutor {
    private static let shortcutsBinary = "/usr/bin/shortcuts"
    private static let maxOutputBytes = 1024 * 1024

    public static func listShortcuts() async -> [String] {
        guard FileManager.default.isExecutableFile(atPath: shortcutsBinary) else { return [] }
        do {
            let result = try await runProcess(
                executablePath: shortcutsBinary,
                arguments: ["list"],
                environment: ProcessInfo.processInfo.environment,
                stdinURL: nil,
                timeoutSeconds: 6
            )
            guard result.exitCode == 0 else { return [] }
            let text = String(data: result.stdout, encoding: .utf8) ?? ""
            var seen: Set<String> = []
            var names: [String] = []
            for rawLine in text.split(whereSeparator: \.isNewline) {
                let name = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
                if !name.isEmpty, seen.insert(name).inserted {
                    names.append(name)
                }
            }
            return names
        } catch {
            return []
        }
    }

    public static func runShortcut(
        name: String,
        input: SuperActionExternalInput,
        outputMode: SuperActionExternalOutputMode,
        timeoutSeconds: Int
    ) async throws -> SuperActionExternalOutput {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty else {
            throw SuperActionExternalError.missingOutput(L10n.t("请先选择快捷指令名称。", "Select a Shortcut name first."))
        }
        guard FileManager.default.isExecutableFile(atPath: shortcutsBinary) else {
            throw SuperActionExternalError.executableMissing(shortcutsBinary)
        }

        let workDir = try makeTempDir(prefix: "capture-air-shortcut")
        defer { try? FileManager.default.removeItem(at: workDir) }

        var args = ["run", trimmedName]
        switch input.inputType {
        case .image:
            if let image = input.image {
                let pngURL = workDir.appending(path: "input.png")
                try ImageDocument.pngData(image).write(to: pngURL, options: .atomic)
                args += ["--input-path", pngURL.path]
            }
        case .text:
            let txtURL = workDir.appending(path: "input.txt")
            try Data((input.text ?? "").utf8).write(to: txtURL, options: .atomic)
            args += ["--input-path", txtURL.path]
        case .recording:
            break
        }

        let outTextURL = workDir.appending(path: "output.txt")
        let outImageURL = workDir.appending(path: "output.png")
        switch outputMode {
        case .passthrough:
            break
        case .text:
            args += ["--output-path", outTextURL.path, "--output-type", "public.utf8-plain-text"]
        case .image:
            args += ["--output-path", outImageURL.path, "--output-type", "public.png"]
        }

        let result = try await runProcess(
            executablePath: shortcutsBinary,
            arguments: args,
            environment: ProcessInfo.processInfo.environment,
            stdinURL: nil,
            timeoutSeconds: timeoutSeconds
        )
        try ensureZeroExit(result)

        return try parseOutput(
            mode: outputMode,
            stdout: result.stdout,
            outTextURL: outTextURL,
            outImageURL: outImageURL,
            defaultSummary: L10n.t("已运行快捷指令「\(trimmedName)」", "Ran Shortcut \"\(trimmedName)\""),
            missingTextDetail: L10n.t(
                "快捷指令「\(trimmedName)」未返回文本输出（请确认快捷指令包含输出动作，或将输出模式改为「透传原内容」）。",
                "Shortcut \"\(trimmedName)\" produced no text output (add an output action, or switch Output to Pass Through)."
            )
        )
    }

    public static func runShellScript(
        shell: SuperActionShellKind,
        script: String,
        input: SuperActionExternalInput,
        outputMode: SuperActionExternalOutputMode,
        timeoutSeconds: Int
    ) async throws -> SuperActionExternalOutput {
        let trimmed = script.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw SuperActionExternalError.missingOutput(L10n.t("脚本内容不能为空。", "Script cannot be empty."))
        }
        guard FileManager.default.isExecutableFile(atPath: shell.executablePath) else {
            throw SuperActionExternalError.executableMissing(shell.executablePath)
        }

        let workDir = try makeTempDir(prefix: "capture-air-script")
        defer { try? FileManager.default.removeItem(at: workDir) }

        var env = ProcessInfo.processInfo.environment
        env["CAPTURE_AIR_INPUT_TYPE"] = input.inputType.rawValue
        env["CAPTURE_AIR_SOURCE_APP"] = input.sourceAppName ?? ""

        if let image = input.image {
            let pngURL = workDir.appending(path: "input.png")
            try ImageDocument.pngData(image).write(to: pngURL, options: .atomic)
            env["CAPTURE_AIR_IMAGE_PATH"] = pngURL.path
        }

        var stdinURL: URL?
        if let text = input.text {
            let txtURL = workDir.appending(path: "input.txt")
            let data = Data(text.utf8)
            try data.write(to: txtURL, options: .atomic)
            env["CAPTURE_AIR_TEXT_PATH"] = txtURL.path
            if input.inputType == .text {
                stdinURL = txtURL
            }
        }

        let outTextURL = workDir.appending(path: "output.txt")
        let outImageURL = workDir.appending(path: "output.png")
        switch outputMode {
        case .passthrough:
            env["CAPTURE_AIR_OUTPUT_PATH"] = outTextURL.path
        case .text:
            env["CAPTURE_AIR_OUTPUT_PATH"] = outTextURL.path
        case .image:
            env["CAPTURE_AIR_OUTPUT_PATH"] = outImageURL.path
        }

        let result = try await runProcess(
            executablePath: shell.executablePath,
            arguments: ["-c", script],
            environment: env,
            stdinURL: stdinURL,
            timeoutSeconds: timeoutSeconds
        )
        try ensureZeroExit(result)

        return try parseOutput(
            mode: outputMode,
            stdout: result.stdout,
            outTextURL: outTextURL,
            outImageURL: outImageURL,
            defaultSummary: L10n.t("\(shell.title) 脚本执行完成", "\(shell.title) script finished"),
            missingTextDetail: L10n.t(
                "脚本未返回文本输出（请输出到 stdout 或 $CAPTURE_AIR_OUTPUT_PATH，或将输出模式改为「透传原内容」）。",
                "Script produced no text output (write to stdout or $CAPTURE_AIR_OUTPUT_PATH, or switch Output to Pass Through)."
            )
        )
    }

    private static func parseOutput(
        mode: SuperActionExternalOutputMode,
        stdout: Data,
        outTextURL: URL,
        outImageURL: URL,
        defaultSummary: String,
        missingTextDetail: String
    ) throws -> SuperActionExternalOutput {
        switch mode {
        case .passthrough:
            return SuperActionExternalOutput(summary: defaultSummary)

        case .text:
            let fileOutput = try? Data(contentsOf: outTextURL)
            let output = (fileOutput?.isEmpty == false ? fileOutput : nil) ?? stdout
            let rawText = String(decoding: output, as: UTF8.self)
            let cleaned = stripSingleTrailingNewline(rawText)
            guard !cleaned.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw SuperActionExternalError.missingOutput(missingTextDetail)
            }
            return SuperActionExternalOutput(
                text: cleaned,
                summary: L10n.t("已接收 \(cleaned.count) 字文本输出", "Captured \(cleaned.count) chars of text")
            )

        case .image:
            guard FileManager.default.fileExists(atPath: outImageURL.path) else {
                throw SuperActionExternalError.missingOutput(
                    L10n.t("未生成输出图片（请将图片输出到 $CAPTURE_AIR_OUTPUT_PATH 或快捷指令图片输出）。", "No output image was produced (write an image to $CAPTURE_AIR_OUTPUT_PATH or return an image).")
                )
            }
            guard let img = try? ImageDocument.loadNormalizedImage(from: outImageURL) else {
                throw SuperActionExternalError.invalidImageOutput
            }
            return SuperActionExternalOutput(
                image: img,
                summary: L10n.t("已接收输出图片（\(img.width) × \(img.height)）", "Captured image (\(img.width) × \(img.height))")
            )
        }
    }

    private static func stripSingleTrailingNewline(_ s: String) -> String {
        if s.hasSuffix("\r\n") { return String(s.dropLast(2)) }
        if s.hasSuffix("\n") { return String(s.dropLast()) }
        return s
    }

    private static func ensureZeroExit(_ result: ProcessResult) throws {
        guard result.exitCode == 0 else {
            let errText = (String(data: result.stderr, encoding: .utf8) ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let firstLine = errText.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
            let summary = firstLine.count > 160 ? String(firstLine.prefix(160)) + "…" : firstLine
            throw SuperActionExternalError.nonZeroExit(result.exitCode, summary)
        }
    }

    private static func makeTempDir(prefix: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appending(path: "\(prefix)-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(
            at: dir,
            withIntermediateDirectories: false,
            attributes: [.posixPermissions: 0o700]
        )
        return dir
    }

    private struct ProcessResult: Sendable {
        let exitCode: Int32
        let stdout: Data
        let stderr: Data
    }

    private final class ProcessOutput: @unchecked Sendable {
        let pipe = Pipe()
        private let lock = NSLock()
        private let limit: Int
        private var storage = Data()
        private var finished = false

        init(limit: Int) throws {
            self.limit = limit
            let handle = pipe.fileHandleForReading
            let descriptor = handle.fileDescriptor
            let flags = fcntl(descriptor, F_GETFL)
            guard flags >= 0, fcntl(descriptor, F_SETFL, flags | O_NONBLOCK) >= 0 else {
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
            handle.readabilityHandler = { [weak self] handle in
                self?.lock.withLock {
                    guard let self, !self.finished else { return }
                    if self.drain(descriptor, budget: 64 * 1024) {
                        handle.readabilityHandler = nil
                    }
                }
            }
        }

        func finish() -> Data {
            let handle = pipe.fileHandleForReading
            handle.readabilityHandler = nil
            return lock.withLock {
                if !finished {
                    // Drain buffered bytes without waiting for unrelated descendants to close their pipes.
                    if storage.count < limit {
                        _ = drain(handle.fileDescriptor, budget: limit + 64 * 1024)
                    }
                    finished = true
                    try? handle.close()
                }
                return storage
            }
        }

        /// Returns true at end of file. Call only while holding the buffer lock.
        private func drain(_ descriptor: Int32, budget: Int) -> Bool {
            var remaining = budget
            var chunk = [UInt8](repeating: 0, count: 16 * 1024)
            while remaining > 0 {
                let capacity = min(remaining, chunk.count)
                let count = chunk.withUnsafeMutableBytes { Darwin.read(descriptor, $0.baseAddress, capacity) }
                if count < 0, errno == EINTR { continue }
                guard count > 0 else { return count == 0 }
                storage.append(contentsOf: chunk.prefix(min(count, limit - storage.count)))
                remaining -= count
            }
            return false
        }
    }

    private final class ProcessState: @unchecked Sendable {
        enum Interruption {
            case timeout, cancellation
        }

        private let lock = NSLock()
        private var started = false
        private var finished = false
        private var interruption: Interruption?

        func start(_ process: Process) throws {
            try lock.withLock {
                guard interruption == nil else { throw CancellationError() }
                try process.run()
                started = true
            }
        }

        func interrupt(_ reason: Interruption, process: Process) {
            lock.withLock {
                guard !finished, interruption == nil, !started || process.isRunning else { return }
                interruption = reason
                guard started else { return }
                let pid = process.processIdentifier
                guard pid > 1 else { return }
                // Foundation launches its child in its own process group on macOS.
                // Only signal a group when it is still led by this child.
                let destination = getpgid(pid) == pid ? -pid : pid
                _ = Darwin.kill(destination, SIGKILL)
            }
        }

        func complete() -> Interruption? {
            lock.withLock {
                finished = true
                return interruption
            }
        }
    }

    private static func runProcess(
        executablePath: String,
        arguments: [String],
        environment: [String: String],
        stdinURL: URL?,
        timeoutSeconds: Int
    ) async throws -> ProcessResult {
        let clampedTimeout = min(120, max(5, timeoutSeconds))
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executablePath)
        process.arguments = arguments
        process.environment = environment

        let stdout = try ProcessOutput(limit: maxOutputBytes)
        let stderr = try ProcessOutput(limit: 128 * 1024)
        process.standardOutput = stdout.pipe
        process.standardError = stderr.pipe
        let stdin = try stdinURL.map { try FileHandle(forReadingFrom: $0) }
        process.standardInput = stdin ?? FileHandle.nullDevice
        defer { try? stdin?.close() }
        let state = ProcessState()

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let timeoutTask = Task.detached {
                    do {
                        try await Task.sleep(for: .seconds(clampedTimeout))
                        state.interrupt(.timeout, process: process)
                    } catch {
                        return
                    }
                }

                process.terminationHandler = { proc in
                    let interruption = state.complete()
                    timeoutTask.cancel()
                    let output = stdout.finish()
                    let errors = stderr.finish()
                    switch interruption {
                    case .cancellation:
                        continuation.resume(throwing: CancellationError())
                    case .timeout:
                        continuation.resume(throwing: SuperActionExternalError.timedOut(clampedTimeout))
                    case nil:
                        continuation.resume(returning: ProcessResult(
                            exitCode: proc.terminationStatus, stdout: output, stderr: errors
                        ))
                    }
                }

                do {
                    try state.start(process)
                } catch {
                    _ = state.complete()
                    timeoutTask.cancel()
                    process.terminationHandler = nil
                    _ = stdout.finish()
                    _ = stderr.finish()
                    continuation.resume(throwing: error)
                }
            }
        } onCancel: {
            state.interrupt(.cancellation, process: process)
        }
    }
}
