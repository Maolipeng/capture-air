import Foundation

public struct StepMarker: Identifiable, Codable, Equatable, Sendable {
    public let id: UUID
    public var timelineSeconds: Double
    public var frameOffsetSeconds: Double
    public var title: String
    public var note: String

    public init(
        id: UUID = UUID(),
        timelineSeconds: Double,
        frameOffsetSeconds: Double = 0,
        title: String = "",
        note: String = ""
    ) {
        self.id = id
        self.timelineSeconds = timelineSeconds
        self.frameOffsetSeconds = frameOffsetSeconds
        self.title = title
        self.note = note
    }

    public var effectiveTimeSeconds: Double {
        max(0, timelineSeconds + frameOffsetSeconds)
    }
}

public struct TranscriptSegment: Identifiable, Codable, Equatable, Sendable {
    public let id: UUID
    public let startSeconds: Double
    public let endSeconds: Double
    public let text: String

    public init(id: UUID = UUID(), startSeconds: Double, endSeconds: Double, text: String) {
        self.id = id
        self.startSeconds = startSeconds
        self.endSeconds = endSeconds
        self.text = text
    }
}
