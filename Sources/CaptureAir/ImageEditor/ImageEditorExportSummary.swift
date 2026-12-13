import CaptureAirCore
import SwiftUI

struct ImageEditorExportSummary: View {
    let model: ImageEditorModel
    @State private var estimate: Estimate?

    private struct Request: Equatable, Sendable {
        let documentID: UUID
        let version: Int
        let format: ExportFormat
        let scale: ExportScale
        let quality: Double
    }

    private struct Estimate {
        let request: Request
        let text: String
    }

    var body: some View {
        let request = Request(documentID: model.document.id, version: model.document.version,
                              format: model.exportFormat, scale: model.exportScale,
                              quality: model.exportFormat == .jpeg ? model.jpegQuality : 0.88)
        let filename = model.suggestedExportBaseName + "." + request.format.fileExtension
        let details = estimate?.request == request ? estimate?.text : nil

        VStack(alignment: .leading, spacing: 4) {
            Label(filename, systemImage: "doc")
                .font(AirType.captionMedium)
                .lineLimit(1)
                .truncationMode(.middle)
                .help(filename)
            Text(details ?? L10n.t("正在估算导出大小…", "Estimating export size…"))
                .font(AirType.caption.monospacedDigit())
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(8)
        .airWorkspaceWell()
        .task(id: request) { await estimateExport(request) }
    }

    private func estimateExport(_ request: Request) async {
        do {
            try await Task.sleep(for: .milliseconds(280))
            let snapshot = model.document
            let preview = try await model.previewForEstimate()
            guard model.document.version == snapshot.version, model.document.id == snapshot.id else { return }
            let worker = Task.detached(priority: .utility) {
                try Task.checkCancellation()
                let image = try snapshot.scaledForExport(preview, scale: request.scale)
                let bytes = try ImageDocument.encode(image, format: request.format, jpegQuality: request.quality).count
                let size = ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
                return L10n.t("\(image.width) × \(image.height) px · 约 \(size)", "\(image.width) × \(image.height) px · About \(size)")
            }
            let text = try await withTaskCancellationHandler {
                try await worker.value
            } onCancel: {
                worker.cancel()
            }
            try Task.checkCancellation()
            estimate = Estimate(request: request, text: text)
        } catch {
            guard !Task.isCancelled else { return }
            estimate = Estimate(request: request, text: L10n.t("无法估算导出大小", "Export size unavailable"))
        }
    }
}
