import CaptureAirCore
import Foundation

struct MP4StudioExport: Sendable {
    let sourceURL: URL
    let duration: Double
    let options: VideoDemoRenderOptions

    func write(to destination: URL, progress: @escaping @Sendable (MediaExportProgress) -> Void) async throws -> URL {
        guard destination.resolvingSymlinksInPath() != sourceURL.resolvingSymlinksInPath() else {
            throw MediaExportError.exportFailed(L10n.t("请另选保存位置，保留原始录屏。", "Choose a different destination to keep the original recording."))
        }
        let requiresProcessing = options.needsVideoReencode
            || !options.cutRanges.isEmpty
            || options.trimStart > 0.05
            || (duration - options.trimEnd) > 0.05
        if requiresProcessing {
            return try await MediaExporter.exportDemoVideo(sourceURL: sourceURL, options: options, to: destination, progress: progress)
        }
        try MediaExportFile.copy(from: sourceURL, to: destination, progress: progress)
        return destination
    }
}
