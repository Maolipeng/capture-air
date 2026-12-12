import CoreGraphics
import Foundation

public enum CaptureError: LocalizedError, Sendable {
    case displayUnavailable
    case windowUnavailable
    case unableToRender
    case unableToCopy
    case invalidImage

    public var errorDescription: String? {
        switch self {
        case .displayUnavailable: L10n.t("当前显示器不可用，请重新发起截图。", "Display is unavailable. Please start the capture again.")
        case .windowUnavailable: L10n.t("目标窗口已关闭或不可用，请重新选择窗口。", "Target window is closed or unavailable. Please choose another window.")
        case .unableToRender: L10n.t("无法生成截图，请重新选取区域。", "Unable to render capture. Please select a region again.")
        case .unableToCopy: L10n.t("无法写入剪贴板，可以改用保存。", "Unable to write to clipboard. Try saving instead.")
        case .invalidImage: L10n.t("无法读取该图片文件。", "Unable to read this image file.")
        }
    }
}

/// Core editable image document decoupled from AppKit views.
/// All coordinates are stored in source-image pixel space (top-left origin).
public struct ImageDocument: Sendable {
    public enum Provenance: String, Codable, Equatable, Sendable {
        case uneditedCapture
        case stitchedScroll
        case crossDisplayStitch
        case unknown
    }

    public struct State: Codable, Equatable, Sendable {
        public var cropRect: CGRect
        public var quarterTurns: Int
        public var layers: [AnnotationLayer]
        public var beautify: BeautifyStyle
        public var watermark: WatermarkStyle
        public var retro: RetroStyle

        public init(
            cropRect: CGRect,
            quarterTurns: Int = 0,
            layers: [AnnotationLayer] = [],
            beautify: BeautifyStyle = BeautifyStyle(),
            watermark: WatermarkStyle = WatermarkStyle(),
            retro: RetroStyle = RetroStyle()
        ) {
            self.cropRect = cropRect
            self.quarterTurns = quarterTurns
            self.layers = layers
            self.beautify = beautify
            self.watermark = watermark
            self.retro = retro
        }
    }

    public let id: UUID
    public private(set) var sourceImage: CGImage
    public let sourceScale: CGFloat
    public let sourceAppName: String?
    public let sourceAppVersion: String?
    public let capturedAt: Date?
    public let provenance: Provenance
    public private(set) var hasPixelMutation: Bool = false
    public private(set) var state: State
    public private(set) var version: Int = 1

    private struct Revision: Sendable {
        let state: State
        let image: CGImage
        let hasPixelMutation: Bool
    }

    private var undoStack: [Revision] = []
    private var redoStack: [Revision] = []
    private var continuousStart: Revision?
    public init(
        id: UUID = UUID(),
        sourceImage: CGImage,
        sourceScale: CGFloat = 2.0,
        sourceAppName: String? = nil,
        sourceAppVersion: String? = nil,
        capturedAt: Date? = nil,
        provenance: Provenance = .unknown,
        hasPixelMutation: Bool = false,
        cropRect: CGRect? = nil,
        layers: [AnnotationLayer] = []
    ) {
        self.id = id
        self.sourceImage = sourceImage
        self.sourceScale = max(1, sourceScale)
        self.sourceAppName = sourceAppName
        self.sourceAppVersion = sourceAppVersion
        self.capturedAt = capturedAt
        self.provenance = provenance
        self.hasPixelMutation = hasPixelMutation
        let full = CGRect(x: 0, y: 0, width: sourceImage.width, height: sourceImage.height)
        let initialCrop = (cropRect ?? full).intersection(full)
        self.state = State(cropRect: initialCrop.isEmpty ? full : initialCrop, layers: layers)
    }

    public init(
        id: UUID = UUID(),
        sourceImage: CGImage,
        sourceScale: CGFloat = 2.0,
        sourceAppName: String? = nil,
        sourceAppVersion: String? = nil,
        capturedAt: Date? = nil,
        provenance: Provenance = .unknown,
        hasPixelMutation: Bool = false,
        state: State
    ) {
        self.id = id
        self.sourceImage = sourceImage
        self.sourceScale = max(1, sourceScale)
        self.sourceAppName = sourceAppName
        self.sourceAppVersion = sourceAppVersion
        self.capturedAt = capturedAt
        self.provenance = provenance
        self.hasPixelMutation = hasPixelMutation
        let full = CGRect(x: 0, y: 0, width: sourceImage.width, height: sourceImage.height)
        var sanitized = state
        let clampedCrop = sanitized.cropRect.intersection(full)
        sanitized.cropRect = clampedCrop.isEmpty ? full : clampedCrop
        self.state = sanitized
    }

    /// True when the underlying captured pixels have not been altered by crop/band removal.
    public var canExportUneditedOriginal: Bool {
        provenance == .uneditedCapture && !hasPixelMutation
    }

    /// True when the current rendered output has no annotations, beautification, watermark, rotation, or pixel mutation.
    public var isUneditedComposite: Bool {
        canExportUneditedOriginal && !hasNonDestructiveEdits
    }

    /// True when the document has annotations, redactions, beautify, watermark, retro, or rotation
    /// that would be baked into a flat export and therefore benefit from non-destructive sidecar persistence.
    public var hasNonDestructiveEdits: Bool {
        !state.layers.isEmpty
            || state.beautify.enabled
            || state.watermark.enabled
            || state.retro.enabled
            || state.quarterTurns != 0
    }

    /// Produces a compact copy cropped to `state.cropRect` with all annotation layers rebased to `(0, 0)`,
    /// avoiding storing full-display 5K backdrops when persisting a small region screenshot.
    public func compactedForPersistence() -> ImageDocument {
        let pixelCrop = state.cropRect.integral.intersection(fullBounds)
        guard !pixelCrop.isEmpty,
              pixelCrop != fullBounds,
              let cropped = sourceImage.cropping(to: pixelCrop) else {
            return self
        }
        var nextState = state
        nextState.cropRect = CGRect(x: 0, y: 0, width: cropped.width, height: cropped.height)
        nextState.layers = state.layers.map { $0.translated(dx: -pixelCrop.minX, dy: -pixelCrop.minY) }
        return ImageDocument(
            id: id,
            sourceImage: cropped,
            sourceScale: sourceScale,
            sourceAppName: sourceAppName,
            sourceAppVersion: sourceAppVersion,
            capturedAt: capturedAt,
            provenance: provenance,
            hasPixelMutation: hasPixelMutation,
            state: nextState
        )
    }

    public var canUndo: Bool { !undoStack.isEmpty || hasContinuousChange }
    public var canRedo: Bool { !hasContinuousChange && !redoStack.isEmpty }
    private var hasContinuousChange: Bool { continuousStart.map { $0.state != state } ?? false }
    private var revision: Revision { Revision(state: state, image: sourceImage, hasPixelMutation: hasPixelMutation) }
    public var fullBounds: CGRect { CGRect(x: 0, y: 0, width: sourceImage.width, height: sourceImage.height) }

    public func topmostLayer(at point: CGPoint, tolerance: CGFloat) -> AnnotationLayer? {
        state.layers.reversed().first { $0.hitTest(point, tolerance: tolerance) }
    }

    public mutating func mutate(_ body: (inout State) -> Void) {
        var next = state
        body(&next)
        guard next != state else { return }
        applyEdit(next, image: sourceImage)
    }

    public mutating func mutateContinuously(_ body: (inout State) -> Void) {
        var next = state
        body(&next)
        guard next != state else { return }
        if continuousStart == nil { continuousStart = revision }
        state = next
        version += 1
    }

    public mutating func finishContinuousEdit() {
        guard let start = continuousStart else { return }
        continuousStart = nil
        if start.state != state { recordUndo(start) }
    }

    public mutating func cancelContinuousEdit() {
        guard let start = continuousStart else { return }
        continuousStart = nil
        if start.state != state {
            state = start.state
            version += 1
        }
    }

    private mutating func recordUndo(_ revision: Revision) {
        undoStack.append(revision)
        if undoStack.count > 80 { undoStack.removeFirst() }
        redoStack.removeAll()
    }

    mutating func applyEdit(_ next: State, image: CGImage, marksPixelMutation: Bool = false) {
        finishContinuousEdit()
        let changesPixels = image !== sourceImage
        recordUndo(revision)
        state = next
        sourceImage = image
        if changesPixels || marksPixelMutation { hasPixelMutation = true }
        version += 1
        if changesPixels { limitRasterUndoMemory() }
    }

    private mutating func limitRasterUndoMemory() {
        // Vector edits share their source image. Keep the newest pre-cut image even for very large captures.
        var seen: Set<ObjectIdentifier> = [ObjectIdentifier(sourceImage)]
        var retainedBytes = 0
        for index in undoStack.indices.reversed() {
            let image = undoStack[index].image
            guard seen.insert(ObjectIdentifier(image)).inserted else { continue }
            let bytes = image.bytesPerRow * image.height
            if retainedBytes > 0, retainedBytes + bytes > 128 * 1024 * 1024 {
                undoStack.removeFirst(index + 1)
                break
            }
            retainedBytes += bytes
        }
    }

    @discardableResult
    public mutating func undo() -> Bool {
        finishContinuousEdit()
        guard let previous = undoStack.popLast() else { return false }
        redoStack.append(Revision(state: state, image: sourceImage, hasPixelMutation: hasPixelMutation))
        state = previous.state
        sourceImage = previous.image
        hasPixelMutation = previous.hasPixelMutation
        version += 1
        return true
    }

    @discardableResult
    public mutating func redo() -> Bool {
        finishContinuousEdit()
        guard let next = redoStack.popLast() else { return false }
        undoStack.append(Revision(state: state, image: sourceImage, hasPixelMutation: hasPixelMutation))
        state = next.state
        sourceImage = next.image
        hasPixelMutation = next.hasPixelMutation
        version += 1
        return true
    }

    public mutating func appendLayer(_ layer: AnnotationLayer) {
        mutate { $0.layers.append(layer) }
    }

    public mutating func removeLayer(id: UUID) {
        mutate { $0.layers.removeAll { $0.id == id } }
    }

    public mutating func updateLayer(_ layer: AnnotationLayer, continuously: Bool = false) {
        guard let index = state.layers.firstIndex(where: { $0.id == layer.id }) else { return }
        if continuously {
            mutateContinuously { $0.layers[index] = layer }
        } else {
            mutate { $0.layers[index] = layer }
        }
    }

    public mutating func rotateClockwise() {
        mutate { $0.quarterTurns = ($0.quarterTurns + 1) % 4 }
    }

    public mutating func setCropRect(_ rect: CGRect) {
        let clamped = rect.integral.intersection(fullBounds)
        guard clamped.width >= 4, clamped.height >= 4 else { return }
        mutate { $0.cropRect = clamped }
    }

    /// Trims the current image using a normalized rectangle in the rotated, top-left-origin preview.
    public mutating func trimDisplayedImage(to selection: CGRect) {
        let rect = selection.intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
        guard !rect.isEmpty else { return }
        let sourceRect: CGRect
        switch ((state.quarterTurns % 4) + 4) % 4 {
        case 1:
            sourceRect = CGRect(x: rect.minY, y: 1 - rect.maxX, width: rect.height, height: rect.width)
        case 2:
            sourceRect = CGRect(x: 1 - rect.maxX, y: 1 - rect.maxY, width: rect.width, height: rect.height)
        case 3:
            sourceRect = CGRect(x: 1 - rect.maxY, y: rect.minX, width: rect.height, height: rect.width)
        default:
            sourceRect = rect
        }
        let crop = state.cropRect.integral.intersection(fullBounds)
        let minX = (crop.minX + sourceRect.minX * crop.width).rounded()
        let maxX = (crop.minX + sourceRect.maxX * crop.width).rounded()
        let minY = (crop.minY + sourceRect.minY * crop.height).rounded()
        let maxY = (crop.minY + sourceRect.maxY * crop.height).rounded()
        let target = CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
        let clamped = target.integral.intersection(fullBounds)
        guard clamped.width >= 4, clamped.height >= 4 else { return }
        var next = state
        next.cropRect = clamped
        guard next != state else { return }
        applyEdit(next, image: sourceImage, marksPixelMutation: true)
    }
}
