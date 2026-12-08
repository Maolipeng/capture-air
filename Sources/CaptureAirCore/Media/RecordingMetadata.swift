import CoreGraphics
import Foundation

public struct GIFFrame: @unchecked Sendable {
    public let image: CGImage
    public let timestamp: Double

    public init(image: CGImage, timestamp: Double) {
        self.image = image
        self.timestamp = timestamp
    }
}

public struct RecordedClickEvent: Identifiable, Codable, Equatable, Sendable {
    public let id: UUID
    public var timestamp: Double
    /// Normalized 0...1 from left edge of recorded frame.
    public var normalizedX: CGFloat
    /// Normalized 0...1 from top edge of recorded frame.
    public var normalizedY: CGFloat
    /// Whether this click triggers an auto-zoom (can be toggled off per-point without deleting).
    public var isEnabled: Bool
    /// Optional per-point zoom scale override (`nil` inherits global auto-zoom scale).
    public var customScale: CGFloat?
    /// How long the zoom holds at peak magnification in seconds.
    public var holdDuration: Double

    public init(
        id: UUID = UUID(),
        timestamp: Double,
        normalizedX: CGFloat,
        normalizedY: CGFloat,
        isEnabled: Bool = true,
        customScale: CGFloat? = nil,
        holdDuration: Double = 1.15
    ) {
        self.id = id
        self.timestamp = max(0, timestamp)
        self.normalizedX = min(max(0, normalizedX), 1)
        self.normalizedY = min(max(0, normalizedY), 1)
        self.isEnabled = isEnabled
        self.customScale = customScale.map { min(max(1.1, $0), 2.4) }
        self.holdDuration = min(max(0.3, holdDuration), 5.0)
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        timestamp = max(0, try c.decode(Double.self, forKey: .timestamp))
        normalizedX = min(max(0, try c.decode(CGFloat.self, forKey: .normalizedX)), 1)
        normalizedY = min(max(0, try c.decode(CGFloat.self, forKey: .normalizedY)), 1)
        isEnabled = try c.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? true
        customScale = try c.decodeIfPresent(CGFloat.self, forKey: .customScale)
        holdDuration = try c.decodeIfPresent(Double.self, forKey: .holdDuration) ?? 1.15
    }
}

public struct VideoCutRange: Identifiable, Codable, Equatable, Sendable {
    public let id: UUID
    public var startSeconds: Double
    public var endSeconds: Double

    public init(id: UUID = UUID(), startSeconds: Double, endSeconds: Double) {
        self.id = id
        self.startSeconds = min(startSeconds, endSeconds)
        self.endSeconds = max(startSeconds, endSeconds)
    }

    public var duration: Double { max(0, endSeconds - startSeconds) }
}

public struct VideoDemoRenderOptions: Equatable, Sendable {
    public var trimStart: Double
    public var trimEnd: Double
    public var cutRanges: [VideoCutRange]
    public var clickEvents: [RecordedClickEvent]
    public var autoZoomEnabled: Bool
    public var autoZoomScale: CGFloat
    public var beautifyEnabled: Bool
    public var beautifyBackground: BackgroundPreset

    public init(
        trimStart: Double,
        trimEnd: Double,
        cutRanges: [VideoCutRange] = [],
        clickEvents: [RecordedClickEvent] = [],
        autoZoomEnabled: Bool = false,
        autoZoomScale: CGFloat = 1.65,
        beautifyEnabled: Bool = false,
        beautifyBackground: BackgroundPreset = .ocean
    ) {
        self.trimStart = trimStart
        self.trimEnd = trimEnd
        self.cutRanges = cutRanges
        self.clickEvents = clickEvents
        self.autoZoomEnabled = autoZoomEnabled
        self.autoZoomScale = autoZoomScale
        self.beautifyEnabled = beautifyEnabled
        self.beautifyBackground = beautifyBackground
    }

    public var needsVideoReencode: Bool {
        beautifyEnabled || (autoZoomEnabled && clickEvents.contains(where: \.isEnabled))
    }
}
