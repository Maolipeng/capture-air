import CaptureAirCore
import Foundation

struct MP4StudioExport {
    let sourceURL: URL
    let duration: Double
    let options: VideoDemoRenderOptions

    func write(to destination: URL) async throws -> URL {
        let requiresProcessing = options.needsVideoReencode
            || !options.cutRanges.isEmpty
            || options.trimStart > 0.05
            || (duration - options.trimEnd) > 0.05
        if requiresProcessing {
            return try await MediaExporter.exportDemoVideo(sourceURL: sourceURL, options: options, to: destination)
        }
        if FileManager.default.fileExists(atPath: destination.path) {
            try FileManager.default.removeItem(at: destination)
        }
        try FileManager.default.copyItem(at: sourceURL, to: destination)
        return destination
    }
}
