import CaptureAirCore
import Observation
import SwiftUI
import UniformTypeIdentifiers

@MainActor
@Observable
final class ExportJob {
    typealias Report = @Sendable (MediaExportProgress) -> Void
    struct FileTarget {
        let name: String
        let type: UTType
    }

    typealias Operation = @MainActor (URL?, @escaping Report) async throws -> Void

    enum Phase: Equatable {
        case running(MediaExportProgress)
        case cancelling
        case cancelled
        case failed(String)
    }

    private(set) var phase: Phase?
    private(set) var target: FileTarget?
    private var replacement: URL?
    private(set) var title = ""
    @ObservationIgnored private var operation: Operation?
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var attempt: UUID?
    var isRunning: Bool { phase == .cancelling || phase?.isRunning == true }

    static func work<T: Sendable>(_ operation: @escaping @Sendable () async throws -> T) async throws -> T {
        let worker = Task.detached(priority: .userInitiated, operation: operation)
        return try await withTaskCancellationHandler { try await worker.value } onCancel: { worker.cancel() }
    }

    func start(_ title: String, target: FileTarget? = nil, operation: @escaping Operation) {
        guard !isRunning else { return }
        self.title = title
        self.target = target
        replacement = nil
        self.operation = operation
        launch(operation)
    }

    func retry() {
        guard !isRunning, let operation else { return }
        launch(operation)
    }

    func chooseDestination() {
        guard let target, case .failed = phase else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [target.type]
        panel.nameFieldStringValue = replacement?.lastPathComponent ?? target.name
        panel.canCreateDirectories = true
        let generation = attempt
        AirTheme.presentDialog(panel) { [weak self] result in
            guard let self, result == .OK, let url = panel.url,
                  self.attempt == generation, case .failed = self.phase else { return }
            self.retry(at: url)
        }
    }

    func retry(at url: URL) {
        guard case .failed = phase, target != nil, url.isFileURL else { return }
        replacement = url
        retry()
    }

    func cancel() {
        guard isRunning, phase != .cancelling else { return }
        phase = .cancelling
        task?.cancel()
    }

    func dismissResult() {
        guard !isRunning else { return }
        operation = nil
        target = nil
        replacement = nil
        attempt = nil
        phase = nil
    }

    private func launch(_ operation: @escaping Operation) {
        let id = UUID()
        attempt = id
        phase = .running(.preparing)
        let destination = replacement
        task = Task { [weak self] in
            do {
                try Task.checkCancellation()
                try await operation(destination) { [weak self] progress in
                    Task { @MainActor in
                        guard let self, self.attempt == id, case .running(let old) = self.phase else { return }
                        if old == .finalizing { return }
                        if case .processing(let before?) = old,
                           case .processing(let next) = progress, (next ?? 0) < before { return }
                        self.phase = .running(progress)
                    }
                }
                self?.operation = nil
                self?.target = nil
                self?.replacement = nil
                self?.phase = nil
            } catch is CancellationError {
                self?.phase = .cancelled
            } catch {
                self?.phase = .failed(MediaExportFile.failureMessage(error))
            }
            self?.task = nil
        }
    }
}

private extension ExportJob.Phase {
    var isRunning: Bool {
        if case .running = self { return true }
        return false
    }
}

struct ExportJobBar: View {
    let job: ExportJob

    var body: some View {
        if let phase = job.phase {
            HStack(spacing: 10) {
                Label(job.title, systemImage: symbol(for: phase))
                    .font(AirType.control)
                    .lineLimit(1)
                switch phase {
                case .running(let progress):
                    ExportProgressIndicator(progress: progress)
                    Button(L10n.t("取消", "Cancel")) { job.cancel() }
                case .cancelling:
                    ExportProgressIndicator(progress: .preparing, message: L10n.t("正在取消…", "Cancelling…"))
                case .cancelled:
                    retryControls(L10n.t("已取消，编辑内容已保留", "Cancelled. Edits were kept."))
                case .failed(let description):
                    retryControls(description)
                }
            }
            .controlSize(.small)
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .airGlassBar()
        }
    }

    private func retryControls(_ message: String) -> some View {
        HStack(spacing: 8) {
            Text(message)
                .font(AirType.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .help(message)
            Spacer(minLength: 4)
            if case .failed = job.phase, job.target != nil {
                Button(L10n.t("换位置重试", "Choose Location…")) { job.chooseDestination() }
            }
            Button(L10n.t("重试", "Retry")) { job.retry() }
            AirIconButton(icon: "xmark", title: L10n.t("关闭导出提示", "Dismiss Export Status"),
                          size: CGSize(width: 23, height: 23)) { job.dismissResult() }
        }
    }

    private func symbol(for phase: ExportJob.Phase) -> String {
        if case .failed = phase { return "exclamationmark.triangle" }
        return "square.and.arrow.down"
    }
}

struct ExportProgressIndicator: View {
    let progress: MediaExportProgress
    var message: String?

    private var fraction: Double? {
        if case .processing(let value) = progress, let value, value.isFinite { return min(max(0, value), 1) }
        return nil
    }

    private var label: String {
        if let message { return message }
        switch progress {
        case .preparing: return L10n.t("正在准备", "Preparing")
        case .processing: return L10n.t("正在处理", "Processing")
        case .finalizing: return L10n.t("正在完成文件", "Finalizing file")
        }
    }

    var body: some View {
        HStack(spacing: 6) {
            Text(label)
                .font(AirType.caption)
                .lineLimit(1)
            if let fraction {
                ProgressView(value: fraction).tint(AirTheme.controlTint)
                Text(fraction, format: .percent.precision(.fractionLength(0)))
                    .font(AirType.caption.monospacedDigit())
            } else {
                ProgressView().controlSize(.mini).accessibilityLabel(label)
                Spacer(minLength: 0)
            }
        }
        .foregroundStyle(.secondary)
    }
}
