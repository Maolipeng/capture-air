import AVFoundation
import CaptureAirCore
import CoreGraphics
import CoreMedia
import XCTest

final class MediaExporterTests: XCTestCase {
    func testCancellingGIFDuringEncodingKeepsExistingDestinationAndRemovesStagingFile() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "capture-air-cancel-gif-\(UUID())")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let output = folder.appending(path: "existing.gif")
        let previous = Data("previous export".utf8)
        try previous.write(to: output)
        let image = makeTestImage(width: 240, height: 120)
        let archive = try GIFFrameArchive()
        let frames = try [archive.store(image, timestamp: 0), archive.store(image, timestamp: 0.2)]

        let task = Task.detached {
            try MediaExporter.exportGIF(frames: frames, maxLongEdge: 240, loopCount: 0, to: output) { progress in
                if progress == .processing(fraction: 0.5) {
                    withUnsafeCurrentTask { $0?.cancel() }
                }
            }
        }
        do {
            try await task.value
            XCTFail("Cancelled encoding unexpectedly completed")
        } catch is CancellationError {}
        XCTAssertEqual(try Data(contentsOf: output), previous)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path), ["existing.gif"])
    }

    func testGIFEncodingProducesValidHeaderAndScalesLongEdge() throws {
        let f1 = GIFFrame(image: makeTestImage(width: 1200, height: 600, color: (0.9, 0.2, 0.2)), timestamp: 0.0)
        let f2 = GIFFrame(image: makeTestImage(width: 1200, height: 600, color: (0.2, 0.2, 0.9)), timestamp: 0.12)
        let gif = try MediaExporter.encodeGIF(frames: [f1, f2], maxLongEdge: 640, loopCount: 0)
        let header = String(data: gif.prefix(6), encoding: .ascii)
        XCTAssertTrue(header == "GIF89a" || header == "GIF87a")
        let source = try XCTUnwrap(CGImageSourceCreateWithData(gif as CFData, nil))
        XCTAssertEqual(CGImageSourceGetCount(source), 2)
        let firstFrame = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
        XCTAssertEqual(firstFrame.width, 640)
        XCTAssertEqual(firstFrame.height, 320)

        var storedFrames: [GIFFrameArchive.Frame]
        weak var retainedArchive: GIFFrameArchive?
        do {
            let archive = try GIFFrameArchive()
            retainedArchive = archive
            storedFrames = try [archive.store(f1.image, timestamp: f1.timestamp), archive.store(f2.image, timestamp: f2.timestamp)]
        }
        XCTAssertNotNil(retainedArchive)
        XCTAssertEqual(storedFrames[0].loadImage(maxPixelSize: 120)?.width, 120)
        let output = FileManager.default.temporaryDirectory.appending(path: "capture-air-test-\(UUID()).gif")
        defer { try? FileManager.default.removeItem(at: output) }
        try MediaExporter.exportGIF(frames: storedFrames, maxLongEdge: 480, loopCount: 0, to: output)
        try MediaExporter.exportGIF(frames: storedFrames, maxLongEdge: 640, loopCount: 0, to: output)
        let fileSource = try XCTUnwrap(CGImageSourceCreateWithURL(output as CFURL, nil))
        XCTAssertEqual(CGImageSourceGetCount(fileSource), 2)
        XCTAssertEqual(CGImageSourceCreateImageAtIndex(fileSource, 0, nil)?.width, 640)
        storedFrames.removeAll()
        XCTAssertNil(retainedArchive)
    }


    func testStepGuideExportAndSubtitleFormatters() throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "capture-air-steps-\(UUID())")
        defer { try? FileManager.default.removeItem(at: dir) }
        let m1 = StepMarker(timelineSeconds: 1.5, title: "打开偏好设置", note: "点击菜单栏图标")
        let m2 = StepMarker(timelineSeconds: 4.2, frameOffsetSeconds: 0.4, title: "启用剪贴板历史")
        let img = makeTestImage(width: 160, height: 90)
        let mdURL = try MediaExporter.exportStepGuide(title: "配置指南", steps: [(m1, img), (m2, img)], to: dir)
        let md = try String(contentsOf: mdURL, encoding: .utf8)
        XCTAssertTrue(md.contains("# 配置指南"))
        XCTAssertTrue(md.contains("![步骤 1](./step-01.png)"))
        XCTAssertTrue(md.contains("![步骤 2](./step-02.png)"))
        XCTAssertTrue(FileManager.default.fileExists(atPath: dir.appending(path: "step-01.png").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: dir.appending(path: "step-02.png").path))

        let segs = [
            TranscriptSegment(startSeconds: 1.25, endSeconds: 4.5, text: "打开拾屏开始录制"),
            TranscriptSegment(startSeconds: 5.0, endSeconds: 8.125, text: "点击完成导出视频")
        ]
        let srt = MediaExporter.formatSRT(segs)
        XCTAssertTrue(srt.contains("00:00:01,250 --> 00:00:04,500"))
        XCTAssertTrue(srt.contains("00:00:05,000 --> 00:00:08,125"))

        let txt = MediaExporter.formatTXT(segs)
        XCTAssertTrue(txt.contains("[00:01] 打开拾屏开始录制"))

        let json = try MediaExporter.formatJSON(segs)
        let decoded = try JSONDecoder().decode([TranscriptSegment].self, from: json)
        XCTAssertEqual(decoded.count, 2)
    }


    func testDualTrackSystemAndMonoMicAudioMixesIntoSingleUniversalStereoTrack() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appending(path: "capture-air-audiomix-test-\(UUID())", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let segURL = dir.appending(path: "dual-track-seg.mp4")
        let mixedURL = dir.appending(path: "mixed-out.mp4")

        // Create a real MP4 segment with 1 H.264 video track + 2 audio tracks:
        // Track 1: 2-channel 48 kHz system audio
        // Track 2: 1-channel 44.1 kHz mono mic audio (verifies mono->stereo AAC channel layout conversion)
        let writer = try AVAssetWriter(outputURL: segURL, fileType: .mp4)
        let videoSettings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: 160,
            AVVideoHeightKey: 120
        ]
        let videoInput = AVAssetWriterInput(mediaType: .video, outputSettings: videoSettings)
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: videoInput,
            sourcePixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey as String: 160,
                kCVPixelBufferHeightKey as String: 120
            ]
        )
        let audioSettings = MediaExporter.stereoAACAudioSettings(bitrate: 128_000)
        let sysInput = AVAssetWriterInput(mediaType: .audio, outputSettings: audioSettings)
        let micInput = AVAssetWriterInput(mediaType: .audio, outputSettings: audioSettings)
        XCTAssertTrue(writer.canAdd(videoInput))
        XCTAssertTrue(writer.canAdd(sysInput))
        XCTAssertTrue(writer.canAdd(micInput))
        writer.add(videoInput)
        writer.add(sysInput)
        writer.add(micInput)

        XCTAssertTrue(writer.startWriting(), "AVAssetWriter failed to start: \(String(describing: writer.error))")
        writer.startSession(atSourceTime: .zero)

        // Append 10 video frames (0.5s at 20 fps)
        var pb: CVPixelBuffer?
        CVPixelBufferCreate(kCFAllocatorDefault, 160, 120, kCVPixelFormatType_32BGRA, nil, &pb)
        let pixelBuffer = try XCTUnwrap(pb)
        for frame in 0..<10 {
            while !videoInput.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(5)) }
            let pts = CMTime(value: CMTimeValue(frame), timescale: 20)
            XCTAssertTrue(adaptor.append(pixelBuffer, withPresentationTime: pts))
        }
        videoInput.markAsFinished()

        // Helper to synthesize PCM CMSampleBuffer
        func makePCMBuffer(sampleRate: Double, channels: UInt32, frameCount: Int, frequency: Double) throws -> CMSampleBuffer {
            var asbd = AudioStreamBasicDescription(
                mSampleRate: sampleRate,
                mFormatID: kAudioFormatLinearPCM,
                mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,
                mBytesPerPacket: 4 * channels,
                mFramesPerPacket: 1,
                mBytesPerFrame: 4 * channels,
                mChannelsPerFrame: channels,
                mBitsPerChannel: 32,
                mReserved: 0
            )
            var formatDesc: CMAudioFormatDescription?
            let status = CMAudioFormatDescriptionCreate(
                allocator: kCFAllocatorDefault,
                asbd: &asbd,
                layoutSize: 0, layout: nil,
                magicCookieSize: 0, magicCookie: nil,
                extensions: nil,
                formatDescriptionOut: &formatDesc
            )
            XCTAssertEqual(status, noErr)
            let desc = try XCTUnwrap(formatDesc)

            let totalFloats = frameCount * Int(channels)
            var samples = [Float](repeating: 0, count: totalFloats)
            for i in 0..<frameCount {
                let v = Float(sin(2.0 * Double.pi * frequency * Double(i) / sampleRate) * 0.25)
                for c in 0..<Int(channels) {
                    samples[i * Int(channels) + c] = v
                }
            }
            let byteCount = totalFloats * MemoryLayout<Float>.size
            var blockBuf: CMBlockBuffer?
            CMBlockBufferCreateWithMemoryBlock(
                allocator: kCFAllocatorDefault,
                memoryBlock: nil,
                blockLength: byteCount,
                blockAllocator: kCFAllocatorDefault,
                customBlockSource: nil,
                offsetToData: 0,
                dataLength: byteCount,
                flags: 0,
                blockBufferOut: &blockBuf
            )
            let bb = try XCTUnwrap(blockBuf)
            samples.withUnsafeBytes { raw in
                _ = CMBlockBufferReplaceDataBytes(with: raw.baseAddress!, blockBuffer: bb, offsetIntoDestination: 0, dataLength: byteCount)
            }
            var timing = CMSampleTimingInfo(
                duration: CMTime(value: 1, timescale: CMTimeScale(sampleRate)),
                presentationTimeStamp: .zero,
                decodeTimeStamp: .invalid
            )
            var sbuf: CMSampleBuffer?
            CMSampleBufferCreateReady(
                allocator: kCFAllocatorDefault,
                dataBuffer: bb,
                formatDescription: desc,
                sampleCount: frameCount,
                sampleTimingEntryCount: 1,
                sampleTimingArray: &timing,
                sampleSizeEntryCount: 0,
                sampleSizeArray: nil,
                sampleBufferOut: &sbuf
            )
            return try XCTUnwrap(sbuf)
        }

        let sysBuf = try makePCMBuffer(sampleRate: 48_000, channels: 2, frameCount: 24_000, frequency: 440)
        while !sysInput.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertTrue(sysInput.append(sysBuf), "Failed to append stereo system audio: \(String(describing: writer.error))")
        sysInput.markAsFinished()

        let micBuf = try makePCMBuffer(sampleRate: 44_100, channels: 1, frameCount: 22_050, frequency: 880)
        while !micInput.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertTrue(micInput.append(micBuf), "Failed to append mono mic audio: \(String(describing: writer.error))")
        micInput.markAsFinished()

        await writer.finishWriting()
        XCTAssertEqual(writer.status, .completed, "Segment writer status: \(writer.status.rawValue), error: \(String(describing: writer.error))")

        let segAsset = AVURLAsset(url: segURL)
        let segAudioTracks = try await segAsset.loadTracks(withMediaType: .audio)
        XCTAssertEqual(segAudioTracks.count, 2, "Segment should contain both system and mic audio tracks")

        // Stitch & mix via MediaExporter: dual-track segment MUST be mixed down into 1 universal audio track!
        let finalURL = try await MediaExporter.stitchSegments([segURL], to: mixedURL)
        let finalAsset = AVURLAsset(url: finalURL)
        let finalVideoTracks = try await finalAsset.loadTracks(withMediaType: .video)
        let finalAudioTracks = try await finalAsset.loadTracks(withMediaType: .audio)
        let finalDuration = try await finalAsset.load(.duration)

        XCTAssertEqual(finalVideoTracks.count, 1)
        XCTAssertEqual(finalAudioTracks.count, 1, "Mixed output must have 1 universal stereo audio track")
        XCTAssertGreaterThan(CMTimeGetSeconds(finalDuration), 0.35)
    }


    func testVideoTimelineSlicerMergesMidClipCutsAndRemapsClickEvents() {
        let cuts = [
            VideoCutRange(startSeconds: 3.0, endSeconds: 5.0),
            VideoCutRange(startSeconds: 4.5, endSeconds: 6.0), // overlaps previous -> merged to [3.0, 6.0]
            VideoCutRange(startSeconds: 8.0, endSeconds: 9.0)
        ]
        let kept = VideoTimelineSlicer.keptSegments(trimStart: 1.0, trimEnd: 11.0, cutRanges: cuts)
        XCTAssertEqual(kept.count, 3)
        XCTAssertEqual(kept[0].lowerBound, 1.0, accuracy: 0.001)
        XCTAssertEqual(kept[0].upperBound, 3.0, accuracy: 0.001)
        XCTAssertEqual(kept[1].lowerBound, 6.0, accuracy: 0.001)
        XCTAssertEqual(kept[1].upperBound, 8.0, accuracy: 0.001)
        XCTAssertEqual(kept[2].lowerBound, 9.0, accuracy: 0.001)
        XCTAssertEqual(kept[2].upperBound, 11.0, accuracy: 0.001)

        let clicks = [
            RecordedClickEvent(timestamp: 0.5, normalizedX: 0.1, normalizedY: 0.1),  // trimmed out
            RecordedClickEvent(timestamp: 2.0, normalizedX: 0.3, normalizedY: 0.4),  // maps to 1.0s
            RecordedClickEvent(timestamp: 4.0, normalizedX: 0.5, normalizedY: 0.5),  // inside cut [3,6] -> dropped
            RecordedClickEvent(timestamp: 7.0, normalizedX: 0.7, normalizedY: 0.2),  // maps to 2.0 + 1.0 = 3.0s
            RecordedClickEvent(timestamp: 10.5, normalizedX: 0.8, normalizedY: 0.9)  // maps to 2.0 + 2.0 + 1.5 = 5.5s
        ]
        let remapped = VideoTimelineSlicer.remapClickEvents(clicks, keptSegments: kept)
        XCTAssertEqual(remapped.count, 3)
        XCTAssertEqual(remapped[0].timestamp, 1.0, accuracy: 0.001)
        XCTAssertEqual(remapped[1].timestamp, 3.0, accuracy: 0.001)
        XCTAssertEqual(remapped[2].timestamp, 5.5, accuracy: 0.001)
        XCTAssertEqual(remapped[2].normalizedX, 0.8, accuracy: 0.001)
    }


    func testVideoZoomCurveSmoothlyZoomsAroundClicksAndReturnsNeutral() {
        let clicks = [RecordedClickEvent(timestamp: 4.0, normalizedX: 0.25, normalizedY: 0.75)]
        // Far before click -> neutral 1.0
        let before = VideoZoomCurve.evaluate(at: 1.0, clicks: clicks, maxScale: 1.65)
        XCTAssertEqual(before.scale, 1.0, accuracy: 0.001)

        // At click peak -> reaches maxScale centered on click
        let atClick = VideoZoomCurve.evaluate(at: 4.3, clicks: clicks, maxScale: 1.65)
        XCTAssertEqual(atClick.scale, 1.65, accuracy: 0.01)
        XCTAssertEqual(atClick.centerX, 0.25, accuracy: 0.01)
        XCTAssertEqual(atClick.centerY, 0.75, accuracy: 0.01)

        // Mid-ramp-in -> strictly between 1.0 and 1.65
        let rampIn = VideoZoomCurve.evaluate(at: 4.0, clicks: clicks, maxScale: 1.65)
        XCTAssertGreaterThan(rampIn.scale, 1.0)
        XCTAssertLessThan(rampIn.scale, 1.65)

        // Far after click -> back to neutral 1.0
        let after = VideoZoomCurve.evaluate(at: 8.0, clicks: clicks, maxScale: 1.65)
        XCTAssertEqual(after.scale, 1.0, accuracy: 0.001)

        // Disabled click must NOT trigger zoom; customScale + holdDuration override global defaults.
        let editedClicks = [
            RecordedClickEvent(timestamp: 2.0, normalizedX: 0.2, normalizedY: 0.2, isEnabled: false),
            RecordedClickEvent(timestamp: 6.0, normalizedX: 0.8, normalizedY: 0.3, isEnabled: true, customScale: 2.1, holdDuration: 2.0)
        ]
        XCTAssertEqual(VideoZoomCurve.evaluate(at: 2.3, clicks: editedClicks, maxScale: 1.65).scale, 1.0, accuracy: 0.001)
        let customPeak = VideoZoomCurve.evaluate(at: 7.5, clicks: editedClicks, maxScale: 1.65)
        XCTAssertEqual(customPeak.scale, 2.1, accuracy: 0.01)
        XCTAssertEqual(customPeak.centerX, 0.8, accuracy: 0.01)
    }


    func testMakeDemoVideoCompositionReturnsNilWhenDisabledAndExportsBeautifiedAutoZoomMP4() async throws {
        let tmpDir = FileManager.default.temporaryDirectory.appending(path: "capture-air-demo-vid-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let srcURL = tmpDir.appending(path: "src.mp4")
        let outURL = tmpDir.appending(path: "demo.mp4")
        let cancelledURL = tmpDir.appending(path: "cancelled.mp4")

        // Write a tiny 6-frame 320x240 H.264 MP4 clip.
        let writer = try AVAssetWriter(outputURL: srcURL, fileType: .mp4)
        let videoSettings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: 320,
            AVVideoHeightKey: 240
        ]
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: videoSettings)
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: input,
            sourcePixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey as String: 320,
                kCVPixelBufferHeightKey as String: 240
            ]
        )
        writer.add(input)
        writer.startWriting()
        writer.startSession(atSourceTime: .zero)
        for frameIdx in 0..<6 {
            while !input.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(2)) }
            var pb: CVPixelBuffer?
            CVPixelBufferCreate(kCFAllocatorDefault, 320, 240, kCVPixelFormatType_32BGRA, nil, &pb)
            let buf = try XCTUnwrap(pb)
            CVPixelBufferLockBaseAddress(buf, [])
            if let base = CVPixelBufferGetBaseAddress(buf) {
                memset(base, 0x80, CVPixelBufferGetBytesPerRow(buf) * 240)
            }
            CVPixelBufferUnlockBaseAddress(buf, [])
            adaptor.append(buf, withPresentationTime: CMTime(value: CMTimeValue(frameIdx * 2), timescale: 30))
        }
        input.markAsFinished()
        await writer.finishWriting()
        XCTAssertEqual(writer.status, .completed)

        let previous = Data("previous export".utf8)
        try previous.write(to: cancelledURL)
        let cancellation = Task.detached {
            try await MediaExporter.exportDemoVideo(
                sourceURL: srcURL, options: VideoDemoRenderOptions(trimStart: 0, trimEnd: 0.3), to: cancelledURL
            ) { progress in
                if progress == .processing(fraction: nil) {
                    withUnsafeCurrentTask { $0?.cancel() }
                }
            }
        }
        do {
            _ = try await cancellation.value
            XCTFail("Cancelled MP4 export unexpectedly completed")
        } catch is CancellationError {}
        XCTAssertEqual(try Data(contentsOf: cancelledURL), previous)
        XCTAssertEqual(Set(try FileManager.default.contentsOfDirectory(atPath: tmpDir.path)), ["src.mp4", "cancelled.mp4"])

        let asset = AVURLAsset(url: srcURL)
        let preview = try await MediaExporter.extractCrispFrame(
            from: srcURL, around: 0.13, maximumSize: CGSize(width: 80, height: 80)
        )
        XCTAssertEqual(preview.width, 80)
        let guideFolder = tmpDir.appending(path: "steps", directoryHint: .isDirectory)
        let guide = try await MediaExporter.exportStepGuide(
            title: "Demo", markers: [StepMarker(timelineSeconds: 0.13, title: "First step")],
            videoURL: srcURL, to: guideFolder
        )
        XCTAssertTrue(try String(contentsOf: guide, encoding: .utf8).contains("First step"))
        let guideSource = try XCTUnwrap(CGImageSourceCreateWithURL(guideFolder.appending(path: "step-01.png") as CFURL, nil))
        XCTAssertEqual(CGImageSourceCreateImageAtIndex(guideSource, 0, nil)?.width, 320)
        let disabled = MediaExporter.makeDemoVideoComposition(
            for: asset,
            naturalSize: CGSize(width: 320, height: 240),
            clicks: [],
            autoZoomEnabled: false,
            autoZoomScale: 1.65,
            beautifyEnabled: false,
            beautifyBackground: .ocean
        )
        XCTAssertNil(disabled)

        let clicks = [RecordedClickEvent(timestamp: 0.15, normalizedX: 0.4, normalizedY: 0.5)]
        let beautified = MediaExporter.makeDemoVideoComposition(
            for: asset,
            naturalSize: CGSize(width: 320, height: 240),
            clicks: clicks,
            autoZoomEnabled: true,
            autoZoomScale: 1.65,
            beautifyEnabled: true,
            beautifyBackground: .sunset
        )
        let comp = try XCTUnwrap(beautified)
        XCTAssertGreaterThan(comp.renderSize.width, 320)
        XCTAssertGreaterThan(comp.renderSize.height, 240)
        XCTAssertEqual(Int(comp.renderSize.width) % 2, 0)
        XCTAssertEqual(Int(comp.renderSize.height) % 2, 0)

        // End-to-end GPU demo export check
        let opts = VideoDemoRenderOptions(
            trimStart: 0,
            trimEnd: 0.4,
            cutRanges: [],
            clickEvents: clicks,
            autoZoomEnabled: true,
            autoZoomScale: 1.65,
            beautifyEnabled: true,
            beautifyBackground: .sunset
        )
        let exported = try await MediaExporter.exportDemoVideo(sourceURL: srcURL, options: opts, to: outURL)
        let outAsset = AVURLAsset(url: exported)
        let outTracks = try await outAsset.loadTracks(withMediaType: .video)
        XCTAssertEqual(outTracks.count, 1)
        let outSize = try await outTracks[0].load(.naturalSize)
        XCTAssertEqual(outSize.width, comp.renderSize.width, accuracy: 2)
        XCTAssertEqual(outSize.height, comp.renderSize.height, accuracy: 2)
    }

}
