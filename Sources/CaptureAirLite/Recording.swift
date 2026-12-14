import AppKit
import AVFoundation
import CaptureAirCore
import ScreenCaptureKit

@available(macOS 15, *)
@MainActor
final class Recording: NSObject, SCRecordingOutputDelegate, SCStreamDelegate {
    private var stream: SCStream!
    private let url: URL
    private let onEnd: (Result<URL, Error>) -> Void
    private var output: SCRecordingOutput?
    private var finished = false

    init(filter: SCContentFilter, area: CGRect?, systemAudio: Bool, microphone: Bool,
         onEnd: @escaping (Result<URL, Error>) -> Void) throws {
        let folder = URL.moviesDirectory.appending(path: "Capture Air Lite", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let timestamp = Date.now.formatted(.iso8601.year().month().day().time(includingFractionalSeconds: false))
            .replacingOccurrences(of: ":", with: "-")
        url = folder.appending(path: "\(timestamp)-\(UUID().uuidString.prefix(8)).mp4")
        self.onEnd = onEnd

        let config = SCStreamConfiguration()
        if let area { config.sourceRect = area }
        let size = area?.size ?? filter.contentRect.size
        let scale = max(1, CGFloat(filter.pointPixelScale))
        let outputScale = min(scale, 3840 / max(1, max(size.width, size.height)))
        config.width = max(2, Int(size.width * outputScale) / 2 * 2)
        config.height = max(2, Int(size.height * outputScale) / 2 * 2)
        config.minimumFrameInterval = CMTime(value: 1, timescale: 30)
        config.queueDepth = 3
        config.pixelFormat = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        config.showsCursor = true
        config.capturesAudio = systemAudio
        config.excludesCurrentProcessAudio = true
        config.captureMicrophone = microphone

        super.init()
        stream = SCStream(filter: filter, configuration: config, delegate: self)
        let file = SCRecordingOutputConfiguration()
        file.outputURL = url
        let output = SCRecordingOutput(configuration: file, delegate: self)
        self.output = output
        try stream.addRecordingOutput(output)
    }

    func start() async {
        do { try await stream.startCapture() }
        catch { await fail(error) }
    }

    func stop() async {
        guard !finished else { return }
        do { try await stream.stopCapture() }
        catch { await fail(error) }
    }

    nonisolated func recordingOutputDidFinishRecording(_ recordingOutput: SCRecordingOutput) {
        Task { @MainActor in
            guard !finished else { return }
            finished = true
            stream = nil
            output = nil
            onEnd(.success(url))
        }
    }

    nonisolated func recordingOutput(_ recordingOutput: SCRecordingOutput, didFailWithError error: any Error) {
        Task { @MainActor in await fail(error) }
    }

    nonisolated func stream(_ stream: SCStream, didStopWithError error: any Error) {
        Task { @MainActor in await fail(error) }
    }

    private func fail(_ error: any Error) async {
        guard !finished else { return }
        finished = true
        try? await stream.stopCapture()
        stream = nil
        output = nil
        // Leave any partially written file available for recovery.
        onEnd(.failure(error))
    }
}
