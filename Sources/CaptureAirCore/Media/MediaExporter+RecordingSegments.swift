import AVFoundation
import Foundation

extension MediaExporter {
    /// Stereo 48 kHz AAC settings with explicit channel layout so both 2-channel system audio
    /// and 1-channel mono microphones (MacBook mic / AirPods HFP) encode cleanly in AVAssetWriter.
    public static func stereoAACAudioSettings(bitrate: Int = 128_000) -> [String: Any] {
        var layout = AudioChannelLayout()
        layout.mChannelLayoutTag = kAudioChannelLayoutTag_Stereo
        let layoutData = Data(bytes: &layout, count: MemoryLayout<AudioChannelLayout>.size)
        return [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: 48_000,
            AVNumberOfChannelsKey: 2,
            AVChannelLayoutKey: layoutData,
            AVEncoderBitRateKey: bitrate
        ]
    }

    // MARK: - Segment Stitching (Pause/Resume Continuous Timeline & Multi-Track Audio Mix)

    /// Concatenates one or more completed MP4 segments into a single continuous MP4,
    /// omitting paused intervals while preserving video and all audio tracks.
    /// When segments contain multiple audio tracks (e.g. System Audio + Microphone),
    /// mixes them into a single universal stereo AAC track so QuickTime / WeChat / Safari play both.
    public static func stitchSegments(_ segmentURLs: [URL], to outputURL: URL) async throws -> URL {
        guard !segmentURLs.isEmpty else { throw MediaExportError.emptyInput }

        // Inspect maximum audio track count across segments so we know whether mixing is required.
        var maxAudioTrackCount = 0
        for url in segmentURLs {
            let asset = AVURLAsset(url: url)
            let audioTracks = (try? await asset.loadTracks(withMediaType: .audio)) ?? []
            maxAudioTrackCount = max(maxAudioTrackCount, audioTracks.count)
        }

        if segmentURLs.count == 1 && maxAudioTrackCount <= 1 {
            if FileManager.default.fileExists(atPath: outputURL.path) {
                try FileManager.default.removeItem(at: outputURL)
            }
            try FileManager.default.copyItem(at: segmentURLs[0], to: outputURL)
            return outputURL
        }

        let composition = AVMutableComposition()
        guard let compVideo = composition.addMutableTrack(
            withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid
        ) else {
            throw MediaExportError.exportFailed(L10n.t("无法创建视频轨道", "Unable to create video track"))
        }
        var compAudioTracks: [AVMutableCompositionTrack] = []
        var cursor = CMTime.zero

        for url in segmentURLs {
            let asset = AVURLAsset(url: url)
            let duration = try await asset.load(.duration)
            guard duration.isValid, duration > .zero else { continue }
            let range = CMTimeRange(start: .zero, duration: duration)

            if let srcVideo = try await asset.loadTracks(withMediaType: .video).first {
                try compVideo.insertTimeRange(range, of: srcVideo, at: cursor)
            }
            let srcAudios = try await asset.loadTracks(withMediaType: .audio)
            for (idx, srcAudio) in srcAudios.enumerated() {
                while compAudioTracks.count <= idx {
                    guard let newTrack = composition.addMutableTrack(
                        withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid
                    ) else { break }
                    compAudioTracks.append(newTrack)
                }
                if idx < compAudioTracks.count {
                    let trackDuration = (try? await srcAudio.load(.timeRange).duration) ?? duration
                    let clampedDuration = CMTimeMinimum(duration, trackDuration)
                    if clampedDuration.isValid, clampedDuration > .zero {
                        try compAudioTracks[idx].insertTimeRange(
                            CMTimeRange(start: .zero, duration: clampedDuration),
                            of: srcAudio,
                            at: cursor
                        )
                    }
                }
            }
            cursor = CMTimeAdd(cursor, duration)
        }

        let needsAudioMix = compAudioTracks.count > 1
        var audioMix: AVAudioMix?
        if needsAudioMix {
            let mix = AVMutableAudioMix()
            mix.inputParameters = compAudioTracks.map { track in
                let params = AVMutableAudioMixInputParameters(track: track)
                params.setVolume(1.0, at: .zero)
                return params
            }
            audioMix = mix
        }

        return try await exportComposition(
            composition,
            timeRange: nil,
            audioMix: audioMix,
            preferPassthrough: !needsAudioMix,
            to: outputURL
        )
    }
}
