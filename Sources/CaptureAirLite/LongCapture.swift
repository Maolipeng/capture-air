import AppKit
import CaptureAirCore
import ScreenCaptureKit

@MainActor
final class LongCapture {
    private let collector: ScrollFrameCollector
    private let stream: SCStream

    init(screen: NSScreen, area: CGRect, onProgress: @escaping @Sendable (ScrollProgress) -> Void) async throws {
        guard let id = ScreenCapture.displayID(for: screen) else { throw CaptureError.displayUnavailable }
        let filter = try await ScreenCapture.freshDisplayFilter(for: id)
        let configuration = SCStreamConfiguration()
        configuration.sourceRect = area
        configuration.width = Int((area.width * CGFloat(filter.pointPixelScale)).rounded())
        configuration.height = Int((area.height * CGFloat(filter.pointPixelScale)).rounded())
        configuration.pixelFormat = kCVPixelFormatType_32BGRA
        configuration.minimumFrameInterval = CMTime(value: 1, timescale: 24)
        // The collector can hold a settled frame and a bridge candidate concurrently.
        configuration.queueDepth = 6
        configuration.showsCursor = false
        collector = try ScrollFrameCollector(onProgress: onProgress)
        stream = SCStream(filter: filter, configuration: configuration, delegate: collector)
        try stream.addStreamOutput(collector, type: .screen, sampleHandlerQueue: collector.queue)
        try await stream.startCapture()
    }

    func undo() { collector.undo() }

    func finish(allowPartial: Bool) async throws -> CGImage {
        let image = try await collector.image(allowPartial: allowPartial, progress: { _ in })
        await cancel()
        return image
    }

    func cancel() async {
        collector.stopAccepting()
        try? await stream.stopCapture()
    }
}
