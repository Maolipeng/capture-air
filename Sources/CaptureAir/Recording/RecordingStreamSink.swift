import AVFoundation
import CaptureAirCore
import CoreImage
import CoreMedia
import Foundation
import ScreenCaptureKit

// MARK: - Serial Segment Writer (MP4 + GIF)

final class RecordingStreamSink: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    let queue = DispatchQueue(label: "com.captureair.record.writer", qos: .userInitiated)

    private let format: RecordingFormat
    private let width: Int
    private let height: Int
    private var writeSystemAudioTrack: Bool
    private var writeMicrophoneTrack: Bool
    private var systemAudioMuted: Bool
    private var microphoneMuted: Bool
    private let sessionDir: URL
    private var ciContext: CIContext { ImageDocument.sharedCIContext }

    private var writer: AVAssetWriter?
    private var videoInput: AVAssetWriterInput?
    private var sysAudioInput: AVAssetWriterInput?
    private var micAudioInput: AVAssetWriterInput?
    private var sessionStarted = false
    private var segmentStartPTS: CMTime?
    private var lastVideoPTS: CMTime?
    private var lastSysAudioPTS: CMTime?
    private var lastMicAudioPTS: CMTime?
    private var segmentURLs: [URL] = []
    private var currentSegmentURL: URL?
    private var recordingFailure: String?
    private var segmentFinishWaiters: [CheckedContinuation<Void, Never>] = []

    private let gifArchive: GIFFrameArchive?
    private var gifFrames: [GIFFrameArchive.Frame] = []
    private var gifBaseElapsed: Double = 0
    private var gifSegmentStartTime: CFAbsoluteTime?
    private let gifMaxSeconds: Double = 20.0

    private var accepting = false
    private var latestPixelBuffer: CVPixelBuffer?
    private var onAutoStop: (@Sendable () -> Void)?
    private var onError: (@Sendable (String) -> Void)?

    init(
        format: RecordingFormat,
        width: Int,
        height: Int,
        writeSystemAudioTrack: Bool,
        systemAudioMuted: Bool,
        writeMicrophoneTrack: Bool,
        microphoneMuted: Bool,
        onAutoStop: @escaping @Sendable () -> Void,
        onError: @escaping @Sendable (String) -> Void
    ) throws {
        self.format = format
        self.gifArchive = format == .gif ? try GIFFrameArchive() : nil
        self.width = width
        self.height = height
        self.writeSystemAudioTrack = writeSystemAudioTrack
        self.systemAudioMuted = systemAudioMuted
        self.writeMicrophoneTrack = writeMicrophoneTrack
        self.microphoneMuted = microphoneMuted
        self.onAutoStop = onAutoStop
        self.onError = onError
        self.sessionDir = FileManager.default.temporaryDirectory
            .appending(path: "capture-air-rec-\(UUID())", directoryHint: .isDirectory)
        super.init()
        try FileManager.default.createDirectory(at: sessionDir, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    }

    func setSystemAudioMuted(_ muted: Bool) {
        queue.async { [self] in systemAudioMuted = muted }
    }

    func setMicrophoneMuted(_ muted: Bool) {
        queue.async { [self] in microphoneMuted = muted }
    }

    func enableMicrophoneTrack() {
        queue.async { [self] in
            writeMicrophoneTrack = true
            microphoneMuted = false
        }
    }

    func beginSegment(baseElapsed: Double) async throws {
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            queue.async { [self] in
                do {
                    if format == .mp4 {
                        try setupWriterLocked()
                    } else {
                        gifBaseElapsed = baseElapsed
                        gifSegmentStartTime = CFAbsoluteTimeGetCurrent()
                    }
                    accepting = true
                    cont.resume()
                } catch {
                    cont.resume(throwing: error)
                }
            }
        }
    }

    func setAutoStop(_ handler: @escaping @Sendable () -> Void) {
        queue.async { [self] in onAutoStop = handler }
    }

    func finishCurrentSegment() async {
        final class WriterBox: @unchecked Sendable {
            let writer: AVAssetWriter
            init(_ writer: AVAssetWriter) { self.writer = writer }
        }
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            queue.async { [self] in
                accepting = false
                if !segmentFinishWaiters.isEmpty {
                    segmentFinishWaiters.append(cont)
                    return
                }
                guard format == .mp4, let activeWriter = writer else {
                    cont.resume()
                    return
                }
                let finishedURL = currentSegmentURL
                let hadFrames = lastVideoPTS != nil
                writer = nil
                videoInput = nil
                sysAudioInput = nil
                micAudioInput = nil
                currentSegmentURL = nil
                sessionStarted = false
                segmentStartPTS = nil
                lastVideoPTS = nil
                lastSysAudioPTS = nil
                lastMicAudioPTS = nil

                if hadFrames, activeWriter.status == .writing {
                    segmentFinishWaiters.append(cont)
                    let box = WriterBox(activeWriter)
                    activeWriter.inputs.forEach { $0.markAsFinished() }
                    box.writer.finishWriting { [self, box] in
                        queue.async {
                            if box.writer.status == .completed, let finishedURL {
                                self.segmentURLs.append(finishedURL)
                            } else {
                                self.reportMP4FailureLocked(box.writer.error)
                            }
                            let waiters = self.segmentFinishWaiters
                            self.segmentFinishWaiters.removeAll()
                            for waiter in waiters { waiter.resume() }
                        }
                    }
                } else {
                    if activeWriter.status == .failed || activeWriter.status == .cancelled {
                        reportMP4FailureLocked(activeWriter.error)
                    }
                    activeWriter.cancelWriting()
                    if let finishedURL { try? FileManager.default.removeItem(at: finishedURL) }
                    cont.resume()
                }
            }
        }
    }

    func grabLatestSnapshot() async -> CGImage? {
        await withCheckedContinuation { cont in
            queue.async { [self] in
                guard let buf = latestPixelBuffer else {
                    cont.resume(returning: nil)
                    return
                }
                let ci = CIImage(cvPixelBuffer: buf)
                cont.resume(returning: ciContext.createCGImage(ci, from: ci.extent))
            }
        }
    }

    func collectMP4Segments() async -> (urls: [URL], failure: String?) {
        await withCheckedContinuation { cont in
            queue.async { [self] in cont.resume(returning: (segmentURLs, recordingFailure)) }
        }
    }

    func collectGIFFrames() async -> [GIFFrameArchive.Frame] {
        await withCheckedContinuation { cont in
            queue.async { [self] in cont.resume(returning: gifFrames) }
        }
    }

    func cleanup() {
        queue.async { [self] in
            accepting = false
            writer?.cancelWriting()
            writer = nil
            latestPixelBuffer = nil
            gifFrames.removeAll()
            try? FileManager.default.removeItem(at: sessionDir)
        }
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sample: CMSampleBuffer, of type: SCStreamOutputType) {
        guard accepting, CMSampleBufferIsValid(sample) else { return }

        if type == .screen {
            guard let attachments = (CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false)
                as? [[SCStreamFrameInfo: Any]])?.first,
                  let statusRaw = attachments[.status] as? Int,
                  statusRaw == SCFrameStatus.complete.rawValue,
                  let buffer = sample.imageBuffer else { return }
            latestPixelBuffer = buffer

            if format == .gif {
                handleGIFFrameLocked(buffer)
            } else {
                handleMP4VideoLocked(sample)
            }
            return
        }

        if format == .mp4, sessionStarted, writer?.status == .writing, let startPTS = segmentStartPTS {
            let pts = CMSampleBufferGetPresentationTimeStamp(sample)
            guard pts.isValid, pts >= startPTS else { return }
            if type == .audio, !systemAudioMuted, let input = sysAudioInput, input.isReadyForMoreMediaData {
                if let last = lastSysAudioPTS, pts <= last { return }
                if input.append(sample) {
                    lastSysAudioPTS = pts
                } else {
                    stopAfterMP4FailureLocked(writer?.error)
                }
            } else if #available(macOS 15.0, *), type == .microphone, !microphoneMuted,
                      let input = micAudioInput, input.isReadyForMoreMediaData {
                if let last = lastMicAudioPTS, pts <= last { return }
                if input.append(sample) {
                    lastMicAudioPTS = pts
                } else {
                    stopAfterMP4FailureLocked(writer?.error)
                }
            }
        }
    }

    func stream(_ stream: SCStream, didStopWithError error: any Error) {
        queue.async { [self] in
            accepting = false
            let message = L10n.t("采集流已中断：\(error.localizedDescription)", "Capture stream interrupted: \(error.localizedDescription)")
            onError?(message)
            if format == .mp4 {
                recordingFailure = recordingFailure ?? message
                onAutoStop?()
            }
        }
    }

    private func reportMP4FailureLocked(_ error: Error?) {
        guard recordingFailure == nil else { return }
        let reason = error?.localizedDescription ?? L10n.t("写入器未完成当前片段。", "The writer could not finish the current segment.")
        let message = L10n.t("录屏片段写入失败：\(reason)", "Recording segment write failed: \(reason)")
        recordingFailure = message
        onError?(message)
    }

    private func stopAfterMP4FailureLocked(_ error: Error?) {
        accepting = false
        reportMP4FailureLocked(error)
        onAutoStop?()
    }

    private func setupWriterLocked() throws {
        let url = sessionDir.appending(path: "seg-\(segmentURLs.count + 1)-\(UUID().uuidString.prefix(6)).mp4")
        let aw = try AVAssetWriter(outputURL: url, fileType: .mp4)

        let bitrate = max(2_000_000, min(12_000_000, width * height * 4))
        let videoSettings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height,
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: bitrate,
                AVVideoExpectedSourceFrameRateKey: 30,
                AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel
            ]
        ]
        let vInput = AVAssetWriterInput(mediaType: .video, outputSettings: videoSettings)
        vInput.expectsMediaDataInRealTime = true
        guard aw.canAdd(vInput) else { throw MediaExportError.exportFailed(L10n.t("无法添加视频编码输入", "Unable to add video encoder input")) }
        aw.add(vInput)

        let audioSettings = MediaExporter.stereoAACAudioSettings(bitrate: 128_000)

        var sysInput: AVAssetWriterInput?
        if writeSystemAudioTrack {
            let input = AVAssetWriterInput(mediaType: .audio, outputSettings: audioSettings)
            input.expectsMediaDataInRealTime = true
            if aw.canAdd(input) {
                aw.add(input)
                sysInput = input
            }
        }

        var micInput: AVAssetWriterInput?
        if writeMicrophoneTrack {
            let input = AVAssetWriterInput(mediaType: .audio, outputSettings: audioSettings)
            input.expectsMediaDataInRealTime = true
            if aw.canAdd(input) {
                aw.add(input)
                micInput = input
            }
        }

        guard aw.startWriting() else {
            throw MediaExportError.exportFailed(aw.error?.localizedDescription ?? L10n.t("无法启动视频写入器", "Unable to start video writer"))
        }

        self.writer = aw
        self.videoInput = vInput
        self.sysAudioInput = sysInput
        self.micAudioInput = micInput
        self.currentSegmentURL = url
        self.sessionStarted = false
        self.segmentStartPTS = nil
        self.lastVideoPTS = nil
        self.lastSysAudioPTS = nil
        self.lastMicAudioPTS = nil
    }

    private func handleMP4VideoLocked(_ sample: CMSampleBuffer) {
        guard let writer, let videoInput else { return }
        guard writer.status == .writing else {
            stopAfterMP4FailureLocked(writer.error)
            return
        }
        let pts = CMSampleBufferGetPresentationTimeStamp(sample)
        guard pts.isValid else { return }

        if !sessionStarted {
            writer.startSession(atSourceTime: pts)
            sessionStarted = true
            segmentStartPTS = pts
        }
        if let last = lastVideoPTS, pts <= last { return }
        // Bounded backpressure: drop late video frame rather than stalling audio or bloating RAM.
        guard videoInput.isReadyForMoreMediaData else { return }
        if videoInput.append(sample) {
            lastVideoPTS = pts
        } else {
            stopAfterMP4FailureLocked(writer.error)
        }
    }

    private func handleGIFFrameLocked(_ buffer: CVPixelBuffer) {
        guard let start = gifSegmentStartTime, let gifArchive else { return }
        let elapsed = gifBaseElapsed + (CFAbsoluteTimeGetCurrent() - start)
        if elapsed >= gifMaxSeconds || gifFrames.count >= 200 {
            accepting = false
            onAutoStop?()
            return
        }
        do {
            try autoreleasepool {
                let source = CIImage(cvPixelBuffer: buffer)
                guard let image = ciContext.createCGImage(source, from: source.extent) else { return }
                gifFrames.append(try gifArchive.store(image, timestamp: elapsed))
            }
        } catch {
            accepting = false
            onError?(L10n.t("GIF 暂存失败：\(error.localizedDescription)", "Could not store GIF frame: \(error.localizedDescription)"))
            onAutoStop?()
        }
    }
}
