import CaptureAirCore
import CoreImage
import CoreMedia
import ImageIO
import ScreenCaptureKit
import UniformTypeIdentifiers

enum ScrollCapturePhase: Sendable, Equatable {
    case waiting, settling, ready, withinCapture, overlapLost, limit, storageFailure, interrupted

    var blocksAutoScroll: Bool {
        switch self {
        case .withinCapture, .overlapLost, .limit, .storageFailure, .interrupted: true
        case .waiting, .settling, .ready: false
        }
    }
}

enum ScrollCaptureEdge: Sendable, Equatable { case top, bottom }

struct ScrollPreviewTile: Identifiable, Sendable {
    let id: URL
    let image: CGImage
}

struct ScrollSeamPreview: Sendable {
    struct ID: Hashable, Sendable {
        let above: URL
        let below: URL
    }

    let id: ID
    let image: CGImage
    /// Rows of the lower frame mapped across the entire preview, top to bottom.
    let startRow: Int
    let endRow: Int
}

struct ScrollProgress: Sendable {
    var status = L10n.t("正在等待首帧…", "Waiting for first frame…")
    var phase: ScrollCapturePhase = .waiting
    var frames = 0
    var height = 0
    var viewportHeight = 0
    var latestEdge: ScrollCaptureEdge = .bottom
    var canUndo = false
    var seamRange: ClosedRange<Int>?
    var seam: Int?
    var seamPreview: ScrollSeamPreview?
    var previewTiles: [ScrollPreviewTile] = []
}

// SCStream and all public commands use the same serial queue. State and pixel
// buffers stay on that queue, and only progress and completed CGImages leave it.
final class ScrollFrameCollector: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    private struct Frame {
        let file: URL
        let preview: CGImage?
        let signature: ScrollSignature
        let offset: Int
        var seam: Int
        var seamRange: ClosedRange<Int>?
        var previewTile: ScrollPreviewTile? = nil
    }

    private enum Rejected: Error {
        case noFrame, storage, limits

        var message: String {
            switch self {
            case .noFrame: L10n.t("尚未得到稳定画面，请稍作停留。", "No stable frame yet. Pause briefly.")
            case .storage: L10n.t("无法写入临时图块。已拼接的部分仍可完成。", "Unable to write temporary tile. You can still finish what was captured.")
            case .limits: L10n.t("已到单图上限。完成这张后可另起一段继续。", "Single-image limit reached. Finish this one to start another.")
            }
        }
    }

    private struct BridgeFrame {
        let image: CGImage
        let signature: ScrollSignature
        let edge: ScrollCaptureEdge
        let join: ScrollAlignment.Join
    }

    let queue = DispatchQueue(label: "com.captureair.scroll.frames", qos: .userInitiated)
    private let ioQueue = DispatchQueue(label: "com.captureair.scroll.io", qos: .utility)
    private let pendingLock = NSLock()
    private var pendingImages: [URL: CGImage] = [:]
    private let directory: URL
    private var context: CIContext { ImageDocument.sharedCIContext }
    private let onProgress: @Sendable (ScrollProgress) -> Void
    private var entries: [Frame] = []
    private var addedEdges: [ScrollCaptureEdge] = []
    private var latestEdge: ScrollCaptureEdge { addedEdges.last ?? .bottom }
    private var latestSeamIndex: Int { latestEdge == .top ? 1 : entries.count - 1 }
    private var latest: (buffer: CVPixelBuffer, signature: ScrollSignature)?
    private var bridgeChain: [BridgeFrame] = []
    private var lockedEdge: ScrollCaptureEdge?
    private var observed: ScrollSignature?
    private var firstPendingTime: CFAbsoluteTime?
    private var lastStreamCheckTime: CFAbsoluteTime = 0
    private var settle: DispatchWorkItem?
    private var accepting = true
    private var atLimit = false
    private var status = L10n.t("正在等待首帧…", "Waiting for first frame…")
    private var phase: ScrollCapturePhase = .waiting
    private var previewTiles: [ScrollPreviewTile] = []
    private var seamPreview: ScrollSeamPreview?
    private var showsSeamPreview = false

    init(onProgress: @escaping @Sendable (ScrollProgress) -> Void) throws {
        self.onProgress = onProgress
        directory = FileManager.default.temporaryDirectory.appending(path: "capture-air-scroll-\(UUID())", directoryHint: .isDirectory)
        super.init()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    }

    deinit {
        try? FileManager.default.removeItem(at: directory)
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sample: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen,
              let metadata = (CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false)
                as? [[SCStreamFrameInfo: Any]])?.first,
              let status = metadata[.status] as? Int, status == SCFrameStatus.complete.rawValue,
              let buffer = sample.imageBuffer else { return }
        consume(buffer)
    }

    func consume(_ buffer: CVPixelBuffer) {
        dispatchPrecondition(condition: .onQueue(queue))
        guard accepting, !atLimit, let signature = Self.signature(for: buffer) else { return }
        if let observed, signature.resembles(observed) { return }
        observed = signature
        latest = (buffer, signature)
        if phase != .settling {
            publish(L10n.t("等待画面稳定…", "Waiting for the page to settle…"), phase: .settling)
        }

        let now = CFAbsoluteTimeGetCurrent()
        // Evaluate every incoming stream frame (~24fps) to opportunistically stitch
        // intermediate frames and maintain a rolling bridge chain so fast trackpad flicks
        // don't overshoot overlap.
        if !entries.isEmpty, now - lastStreamCheckTime >= 0.025 {
            lastStreamCheckTime = now
            evaluateStreamingFrame(buffer: buffer, signature: signature)
            if atLimit || phase == .storageFailure {
                settle?.cancel()
                settle = nil
                latest = nil
                firstPendingTime = nil
                return
            }
        }

        if firstPendingTime == nil { firstPendingTime = now }

        // Anti-stall: if a localized animation/spinner keeps changing pixels for >1.1s,
        // stop postponing the settle timer and attempt a commit on the current frame.
        if let start = firstPendingTime, now - start >= 1.1, latest != nil {
            settle?.cancel()
            commitStableFrame(isSettled: false)
        }
        guard phase == .settling else { return }

        settle?.cancel()
        let item = DispatchWorkItem { [weak self] in self?.commitStableFrame() }
        settle = item
        let settleDelayMs = entries.isEmpty ? 220 : 260
        queue.asyncAfter(deadline: .now() + .milliseconds(settleDelayMs), execute: item)
    }

    func stream(_ stream: SCStream, didStopWithError error: any Error) {
        queue.async { [self] in
            guard accepting else { return }
            accepting = false
            settle?.cancel()
            latest = nil
            bridgeChain.removeAll()
            firstPendingTime = nil
            publish(entries.isEmpty
                ? L10n.t("采集已中断，请取消后重试。", "Capture interrupted. Cancel and try again.")
                : L10n.t("采集已中断，可完成已拼接的部分。", "Capture interrupted. You can finish the stitched portion."), phase: .interrupted)
        }
    }

    func undo() {
        queue.async { [self] in
            guard entries.count > 1, let edge = addedEdges.popLast() else { return }
            let removed = edge == .top ? entries.removeFirst() : entries.removeLast()
            if edge == .top {
                entries[0].seam = 0
                entries[0].seamRange = nil
            }
            removePendingImage(for: removed.file)
            let removedFile = removed.file
            ioQueue.async {
                try? FileManager.default.removeItem(at: removedFile)
            }
            settle?.cancel()
            latest = nil
            bridgeChain.removeAll()
            firstPendingTime = nil
            atLimit = false
            updatePreview(at: edge)
            publish(L10n.t("已撤回。回到已拼接的边缘再继续滚动。", "Undone. Return to the edge of the capture to continue."),
                    phase: accepting ? .overlapLost : .interrupted)
        }
    }

    func adjustSeam(_ delta: Int) {
        updateSeam { $0 + delta }
    }

    func setSeam(_ row: Int, for id: ScrollSeamPreview.ID) {
        updateSeam(matching: id) { _ in row }
    }

    private func updateSeam(matching id: ScrollSeamPreview.ID? = nil, _ targetRow: @escaping @Sendable (Int) -> Int) {
        queue.async { [self] in
            guard entries.count > 1, let range = entries[latestSeamIndex].seamRange else { return }
            let index = latestSeamIndex
            if let id, id != ScrollSeamPreview.ID(above: entries[index - 1].file, below: entries[index].file) { return }
            let current = entries[index].seam
            let updated = min(range.upperBound, max(range.lowerBound, targetRow(current)))
            guard updated != current else { return }
            entries[index].seam = updated
            updatePreview(at: latestEdge)
            publish(L10n.t("已调整最近接缝（\(updated) px）。", "Adjusted latest seam (\(updated) px)."), phase: phase)
        }
    }

    func setSeamPreviewEnabled(_ enabled: Bool) {
        queue.async { [self] in
            guard showsSeamPreview != enabled else { return }
            showsSeamPreview = enabled
            seamPreview = enabled ? renderLatestSeamPreview() : nil
            publish(status, phase: phase)
        }
    }

    func setLockedEdge(_ edge: ScrollCaptureEdge?) {
        queue.async { [self] in
            lockedEdge = edge
            if let edge, let lastBridge = bridgeChain.last, lastBridge.edge != edge {
                bridgeChain.removeAll()
            }
        }
    }

    func stopAccepting() {
        queue.async { [self] in
            accepting = false
            lockedEdge = nil
            settle?.cancel()
            latest = nil
            bridgeChain.removeAll()
            firstPendingTime = nil
        }
    }

    enum FinishError: Error {
        case tailNotCaptured
    }

    struct RenderOutput: Sendable {
        let image: CGImage
        let didSuppressStationaryOverlays: Bool
    }

    func image(
        allowPartial: Bool,
        cleanupOptions: ScrollCleanupOptions = ScrollCleanupOptions(),
        progress: @escaping @Sendable (Double) -> Void
    ) async throws -> RenderOutput {
        let token = ScrollStitchCancellation()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                queue.async { [self] in
                    continuation.resume(with: Result {
                        try token.check()
                        settle?.cancel()
                        commitStableFrame()
                        if !allowPartial, !entries.isEmpty,
                           atLimit || [.overlapLost, .storageFailure, .limit, .interrupted].contains(phase) {
                            throw FinishError.tailNotCaptured
                        }
                        return try render(
                            cancellation: token,
                            cleanupOptions: cleanupOptions,
                            progress: progress
                        )
                    })
                }
            }
        } onCancel: {
            token.cancel()
        }
    }

    private enum FrameMatch {
        case extending(ScrollCaptureEdge, ScrollAlignment.Join)
        case aligned
        case withinCapture
        case uncertain
    }

    private func match(_ signature: ScrollSignature) -> FrameMatch {
        guard let first = entries.first, let last = entries.last else { return .uncertain }
        if let lockedEdge {
            let anchor = lockedEdge == .top ? first : last
            if signature.resembles(anchor.signature) { return .aligned }
        } else if signature.resembles(first.signature) || signature.resembles(last.signature) {
            return .aligned
        }

        if entries.count == 1 {
            switch ScrollAlignment.directionalMatch(first.signature, signature) {
            case .forward(let join) where lockedEdge != .top: return .extending(.bottom, join)
            case .reverse(let join?) where lockedEdge != .bottom: return .extending(.top, join)
            case .forward, .reverse: return .withinCapture
            case .uncertain: return .uncertain
            }
        }

        let span = last.offset - first.offset
        let edges: [ScrollCaptureEdge]
        if let lockedEdge {
            edges = [lockedEdge]
        } else {
            edges = latestEdge == .top ? [.top, .bottom] : [.bottom, .top]
        }
        var withinCapture = false
        for edge in edges {
            let anchor = edge == .top ? first : last
            switch (edge, ScrollAlignment.directionalMatch(anchor.signature, signature)) {
            case (.top, .reverse(let join?)): return .extending(.top, join)
            case (.bottom, .forward(let join)): return .extending(.bottom, join)
            case (.top, .forward(let join)), (.bottom, .reverse(let join?)):
                if join.shift <= span {
                    withinCapture = true
                }
            default: break
            }
            // If the current edge already confirmed the viewport bounced back inside the capture,
            // do not probe the opposite far edge (prevents false matches between bottom & top).
            if withinCapture { return .withinCapture }
        }
        return .uncertain
    }

    /// Commit larger moves during the scroll and maintain a rolling chain of smaller
    /// intermediate frames so fast flicks can bridge across >84% viewport jumps.
    private func evaluateStreamingFrame(buffer: CVPixelBuffer, signature: ScrollSignature) {
        var result = match(signature)
        if case .uncertain = result {
            if commitBridgesIfHelpful(for: signature, phase: .settling) {
                firstPendingTime = nil
                result = match(signature)
            }
        }

        guard case .extending(let edge, let join) = result else {
            if case .withinCapture = result {
                bridgeChain.removeAll()
            }
            return
        }
        guard seamRange(for: edge, join: join) != nil else { return }

        if Double(join.shift) / Double(signature.rows) >= 0.30 {
            bridgeChain.removeAll()
            if let image = makeCGImage(from: buffer),
               appendFrame(image: image, signature: signature, edge: edge, join: join, phase: .settling) {
                latest = nil
                firstPendingTime = nil
            }
            return
        }

        // Keep bridges in a single direction; only add a bridge if it advances past the last bridge.
        if let lastBridge = bridgeChain.last, lastBridge.edge != edge {
            bridgeChain.removeAll()
        }
        let minAdvance = max(12, signature.rows / 25)
        let shouldRecord = bridgeChain.last.map { join.shift >= $0.join.shift + minAdvance } ?? true
        if shouldRecord, let image = makeCGImage(from: buffer) {
            bridgeChain.append(BridgeFrame(image: image, signature: signature, edge: edge, join: join))
            if bridgeChain.count > 4 {
                bridgeChain.removeFirst()
            }
        }
    }

    /// Tries to bridge an `.uncertain` frame through the most recent matching intermediate bridge.
    private func commitBridgesIfHelpful(for signature: ScrollSignature, phase: ScrollCapturePhase) -> Bool {
        guard !bridgeChain.isEmpty else { return false }
        for idx in stride(from: bridgeChain.count - 1, through: 0, by: -1) {
            let bridge = bridgeChain[idx]
            let matchesBridge: Bool
            switch (bridge.edge, ScrollAlignment.directionalMatch(bridge.signature, signature)) {
            case (.bottom, .forward): matchesBridge = true
            case (.top, .reverse(.some)): matchesBridge = true
            default: matchesBridge = false
            }
            if matchesBridge {
                bridgeChain.removeAll()
                return appendFrame(image: bridge.image, signature: bridge.signature, edge: bridge.edge,
                                   join: bridge.join, phase: phase)
            }
        }
        return false
    }

    private func commitStableFrame(isSettled: Bool = true) {
        settle = nil
        firstPendingTime = nil
        guard accepting, !atLimit else {
            bridgeChain.removeAll()
            return
        }
        guard let frame = latest else {
            bridgeChain.removeAll()
            if isSettled, phase == .settling, !entries.isEmpty { publish(status, phase: .ready) }
            return
        }
        latest = nil
        let nextPhase: ScrollCapturePhase = isSettled ? .ready : .settling

        guard !entries.isEmpty else {
            bridgeChain.removeAll()
            if let image = makeCGImage(from: frame.buffer) {
                appendFrame(image: image, signature: frame.signature, edge: .bottom, join: nil, phase: nextPhase)
            }
            return
        }

        var result = match(frame.signature)
        if case .uncertain = result {
            if commitBridgesIfHelpful(for: frame.signature, phase: .settling) {
                result = match(frame.signature)
            }
        }
        if isSettled {
            bridgeChain.removeAll()
        }

        switch result {
        case .aligned:
            if isSettled, let image = makeCGImage(from: frame.buffer),
               refreshMatchingEdgeIfImproved(image: image, signature: frame.signature, phase: nextPhase) {
                return
            }
            publish(L10n.t("画面已对齐，可以继续滚动。", "Aligned with the captured image. Continue scrolling."), phase: nextPhase)
        case .withinCapture:
            publish(L10n.t("当前位置已截取，滚到长图边缘可继续拼接。", "This area is already captured. Scroll past either edge to extend it."), phase: .withinCapture)
        case .uncertain:
            if isSettled, let image = makeCGImage(from: frame.buffer),
               refreshMatchingEdgeIfImproved(image: image, signature: frame.signature, phase: nextPhase) {
                return
            }
            if isSettled {
                publish(L10n.t("无法确认重叠，请滚回已拼接的边缘附近。", "Overlap unclear. Scroll back near an edge of the capture."), phase: .overlapLost)
            } else {
                publish(L10n.t("等待画面稳定…", "Waiting for the page to settle…"), phase: .settling)
            }
        case .extending(let edge, let join):
            bridgeChain.removeAll()
            if let image = makeCGImage(from: frame.buffer) {
                appendFrame(image: image, signature: frame.signature, edge: edge, join: join, phase: nextPhase)
            }
        }
    }

    /// Replaces the latest edge frame in place when a settled frame is at the exact same scroll position
    /// but localized content finished loading (e.g. lazy-loaded images replacing skeleton placeholders).
    private func refreshMatchingEdgeIfImproved(
        image: CGImage,
        signature: ScrollSignature,
        phase nextPhase: ScrollCapturePhase
    ) -> Bool {
        guard !entries.isEmpty else { return false }
        let edge: ScrollCaptureEdge = lockedEdge ?? latestEdge
        let idx = edge == .top ? 0 : entries.count - 1
        let anchor = entries[idx]
        guard ScrollAlignment.isSamePositionRefresh(anchor.signature, signature) else { return false }

        let oldFile = anchor.file
        let newFile = directory.appending(path: "\(UUID()).png")
        storePendingImage(image, for: newFile)
        removePendingImage(for: oldFile)
        ioQueue.async { [weak self] in
            try? FileManager.default.removeItem(at: oldFile)
            guard let output = CGImageDestinationCreateWithURL(newFile as CFURL, UTType.png.identifier as CFString, 1, nil) else {
                return
            }
            CGImageDestinationAddImage(output, image, nil)
            if CGImageDestinationFinalize(output) {
                self?.removePendingImage(for: newFile)
            } else {
                try? FileManager.default.removeItem(at: newFile)
            }
        }
        let thumbnail = makeThumbnail(image)
        entries[idx] = Frame(
            file: newFile,
            preview: thumbnail,
            signature: signature,
            offset: anchor.offset,
            seam: anchor.seam,
            seamRange: anchor.seamRange,
            previewTile: nil
        )
        updatePreview(at: edge)
        publish(L10n.t("已自动刷新延迟加载画面，可继续滚动。", "Refreshed newly loaded content. Continue scrolling."), phase: nextPhase)
        return true
    }

    private func seamRange(for edge: ScrollCaptureEdge, join: ScrollAlignment.Join) -> ClosedRange<Int>? {
        let minimum: Int
        let maximum: Int
        switch edge {
        case .top:
            minimum = join.seamRange.lowerBound
            maximum = min(join.seamRange.upperBound, endRow(at: 0) - 1)
        case .bottom:
            guard let last = entries.last else { return nil }
            minimum = max(join.seamRange.lowerBound, last.seam - join.shift + 1)
            maximum = join.seamRange.upperBound
        }
        return minimum <= maximum ? minimum...maximum : nil
    }

    private func makeCGImage(from buffer: CVPixelBuffer) -> CGImage? {
        let source = CIImage(cvPixelBuffer: buffer)
        return context.createCGImage(source, from: source.extent)
    }

    private func storePendingImage(_ image: CGImage, for file: URL) {
        pendingLock.withLock { pendingImages[file] = image }
    }

    private func removePendingImage(for file: URL) {
        pendingLock.withLock { _ = pendingImages.removeValue(forKey: file) }
    }

    private func loadImage(for file: URL) -> CGImage? {
        if let pending = pendingLock.withLock({ pendingImages[file] }) {
            return pending
        }
        return Self.load(file)
    }

    @discardableResult
    private func appendFrame(
        image: CGImage,
        signature: ScrollSignature,
        edge: ScrollCaptureEdge,
        join: ScrollAlignment.Join?,
        phase nextPhase: ScrollCapturePhase
    ) -> Bool {
        let width = image.width
        let offset: Int
        var seam = 0
        var range: ClosedRange<Int>?
        if let join {
            guard let validRange = seamRange(for: edge, join: join) else {
                publish(L10n.t("接缝超出重叠范围，请往回滚一点再试。", "Seam outside overlap range. Scroll back slightly and retry."), phase: .overlapLost)
                return false
            }
            range = validRange
            seam = min(validRange.upperBound, max(validRange.lowerBound, join.seam))
            offset = edge == .top ? entries[0].offset - join.shift : entries[entries.count - 1].offset + join.shift
        } else {
            offset = 0
        }

        do {
            let top = min(offset, entries.first?.offset ?? offset)
            let bottom = max(offset + signature.rows, entries.last.map { $0.offset + $0.signature.rows } ?? 0)
            let height = bottom - top
            guard height <= 16_000, width * height <= 64_000_000, entries.count < 200 else { throw Rejected.limits }
            let file = directory.appending(path: "\(UUID()).png")
            storePendingImage(image, for: file)
            ioQueue.async { [weak self] in
                guard let output = CGImageDestinationCreateWithURL(file as CFURL, UTType.png.identifier as CFString, 1, nil) else {
                    return
                }
                CGImageDestinationAddImage(output, image, nil)
                if CGImageDestinationFinalize(output) {
                    self?.removePendingImage(for: file)
                } else {
                    try? FileManager.default.removeItem(at: file)
                }
            }
            let thumbnail = makeThumbnail(image)
            if edge == .top, join != nil {
                entries[0].seam = seam
                entries[0].seamRange = range
                entries.insert(Frame(file: file, preview: thumbnail, signature: signature, offset: offset, seam: 0, seamRange: nil), at: 0)
            } else {
                entries.append(Frame(file: file, preview: thumbnail, signature: signature, offset: offset, seam: seam, seamRange: range))
            }
            if join != nil { addedEdges.append(edge) }
            updatePreview(at: edge)
            publish(entries.count == 1
                ? L10n.t("首帧就绪，向上或向下滚动即可拼接。", "First frame ready. Scroll up or down to stitch.")
                : L10n.t("已拼接第 \(entries.count) 段。", "Stitched segment \(entries.count)."), phase: nextPhase)
            return true
        } catch let error as Rejected {
            if case .limits = error { atLimit = true }
            publish(error.message, phase: atLimit ? .limit : .storageFailure)
            return false
        } catch {
            publish(Rejected.storage.message, phase: .storageFailure)
            return false
        }
    }

    private func publish(_ message: String, phase: ScrollCapturePhase) {
        status = message
        self.phase = phase
        let last = entries.last
        let top = entries.first?.offset ?? 0
        let seam = entries.count > 1 ? entries[latestSeamIndex] : nil
        onProgress(ScrollProgress(
            status: status, phase: phase, frames: entries.count,
            height: last.map { $0.offset + $0.signature.rows - top } ?? 0,
            viewportHeight: last?.signature.rows ?? 0, latestEdge: latestEdge,
            canUndo: entries.count > 1, seamRange: seam?.seamRange, seam: seam?.seam,
            seamPreview: seamPreview, previewTiles: previewTiles
        ))
    }

    private func makeThumbnail(_ image: CGImage) -> CGImage? {
        let scale = min(1, 420 / Double(image.width), 900 / Double(image.height))
        let width = max(1, Int((Double(image.width) * scale).rounded()))
        let height = max(1, Int((Double(image.height) * scale).rounded()))
        guard let context = ImageDocument.bitmap(width: width, height: height,
                                                 colorSpace: ImageDocument.compatibleColorSpace(for: image)) else { return nil }
        context.interpolationQuality = .medium
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage()
    }

    private func updatePreview(at edge: ScrollCaptureEdge) {
        // Only the slices at the changed edge need to be regenerated.
        let indexes = edge == .top ? entries.indices.prefix(2) : entries.indices.suffix(2)
        for index in indexes {
            guard let thumbnail = entries[index].preview else { continue }
            let end = endRow(at: index)
            let scale = Double(thumbnail.height) / Double(entries[index].signature.rows)
            let top = min(thumbnail.height - 1, Int((Double(entries[index].seam) * scale).rounded()))
            let bottom = min(thumbnail.height, max(top + 1, Int((Double(end) * scale).rounded())))
            let file = entries[index].file
            entries[index].previewTile = thumbnail
                .cropping(to: CGRect(x: 0, y: top, width: thumbnail.width, height: bottom - top))
                .map { ScrollPreviewTile(id: file, image: $0) }
        }
        previewTiles = entries.compactMap(\.previewTile)
        seamPreview = showsSeamPreview ? renderLatestSeamPreview() : nil
    }

    private func endRow(at index: Int) -> Int {
        let entry = entries[index]
        guard index + 1 < entries.count else { return entry.signature.rows }
        let next = entries[index + 1]
        return next.offset - entry.offset + next.seam
    }

    /// Holds the preview bounds steady as the seam moves so the guide tracks the source rows.
    private func renderLatestSeamPreview() -> ScrollSeamPreview? {
        guard entries.count >= 2, let range = entries[latestSeamIndex].seamRange else { return nil }
        let prev = entries[latestSeamIndex - 1]
        let curr = entries[latestSeamIndex]
        guard let prevImg = loadImage(for: prev.file), let currImg = loadImage(for: curr.file),
              prevImg.width == currImg.width else { return nil }

        let shift = curr.offset - prev.offset
        let halfBand = 48
        let startRow = max(prev.seam - shift, range.lowerBound - halfBand)
        let endRow = min(self.endRow(at: latestSeamIndex), range.upperBound + halfBand, currImg.height)
        let topH = curr.seam - startRow
        let botH = endRow - curr.seam
        let totalH = topH + botH
        guard topH >= 0, botH >= 0, totalH > 0 else { return nil }

        let srcW = prevImg.width
        let targetW = min(srcW, 600)
        let scale = CGFloat(targetW) / CGFloat(srcW)
        let targetH = max(1, Int((CGFloat(totalH) * scale).rounded()))
        let targetTopH = Int((Double(topH) / Double(totalH) * Double(targetH)).rounded())
        let targetBotH = targetH - targetTopH

        let cs = ImageDocument.compatibleColorSpace(for: prevImg)
        guard let ctx = ImageDocument.bitmap(width: targetW, height: targetH, colorSpace: cs) else { return nil }

        ctx.interpolationQuality = .medium
        // Bottom-left CG coordinates: topSlice goes on top (y = targetBotH), botSlice on bottom (y = 0).
        if targetTopH > 0 {
            guard let slice = prevImg.cropping(to: CGRect(x: 0, y: shift + startRow, width: srcW, height: topH)) else { return nil }
            ctx.draw(slice, in: CGRect(x: 0, y: targetBotH, width: targetW, height: targetTopH))
        }
        if targetBotH > 0 {
            guard let slice = currImg.cropping(to: CGRect(x: 0, y: curr.seam, width: srcW, height: botH)) else { return nil }
            ctx.draw(slice, in: CGRect(x: 0, y: 0, width: targetW, height: targetBotH))
        }
        guard let image = ctx.makeImage() else { return nil }
        return ScrollSeamPreview(id: .init(above: prev.file, below: curr.file), image: image,
                                 startRow: startRow, endRow: endRow)
    }

    private func render(
        cancellation: ScrollStitchCancellation,
        cleanupOptions: ScrollCleanupOptions,
        progress: @escaping @Sendable (Double) -> Void
    ) throws -> RenderOutput {
        guard let first = entries.first, let last = entries.last else { throw Rejected.noFrame }
        guard let firstImage = loadImage(for: first.file) else { throw Rejected.storage }
        try cancellation.check()
        if entries.count == 1 { return RenderOutput(image: firstImage, didSuppressStationaryOverlays: false) }
        let width = firstImage.width
        let height = last.offset + last.signature.rows - first.offset
        let colorSpace = ImageDocument.compatibleColorSpace(for: firstImage)
        guard let output = ImageDocument.bitmap(width: width, height: height, colorSpace: colorSpace) else {
            throw CaptureError.unableToRender
        }

        let offsets = entries.map(\.offset)
        let fullFrameSize = CGSize(width: width, height: firstImage.height)
        let thumbnails = entries.compactMap(\.preview)
        let hasAllThumbnails = thumbnails.count == entries.count

        // 1. Detect fixed left/right sidebars (used both for sidebar handling and for locating inner scrollbars).
        let sidebars: DetectedFixedSidebars
        if hasAllThumbnails && (cleanupOptions.sidebarHandling != .keep || cleanupOptions.removeScrollbars) {
            sidebars = ScrollCaptureCleaner.detectFixedSidebars(
                frames: thumbnails,
                offsets: offsets,
                fullFrameSize: fullFrameSize
            )
        } else {
            sidebars = DetectedFixedSidebars(leftWidth: 0, rightWidth: 0, fullWidth: width)
        }

        var donorCache: [Int: CGImage] = [0: firstImage]
        func loadDonor(_ idx: Int) -> CGImage? {
            if let cached = donorCache[idx] { return cached }
            guard let img = loadImage(for: entries[idx].file) else { return nil }
            if donorCache.count >= 4 {
                if let evict = donorCache.keys.first(where: { $0 != 0 && $0 != idx }) {
                    donorCache.removeValue(forKey: evict)
                }
            }
            donorCache[idx] = img
            return img
        }

        // 2. Detect moving scrollbar thumbs along pane/window edges.
        var detectedScrollbars: [DetectedScrollbar] = []
        var cleanTrackStrips: [CGImage?] = []
        if cleanupOptions.removeScrollbars {
            try cancellation.check()
            let zones = ScrollCaptureCleaner.defaultScrollbarCandidateZones(
                fullWidth: width,
                sidebars: sidebars,
                includeOuterSidebarEdges: cleanupOptions.sidebarHandling != .crop
            )
            detectedScrollbars = ScrollCaptureCleaner.detectScrollbars(
                frameCount: entries.count,
                frameSize: fullFrameSize,
                offsets: offsets,
                candidateZones: zones
            ) { idx, stripRect in
                loadDonor(idx)?.cropping(to: stripRect)
            }
            if !detectedScrollbars.isEmpty {
                cleanTrackStrips = detectedScrollbars.map { sb in
                    ScrollCaptureCleaner.buildCleanTrackStrip(
                        scrollbar: sb,
                        frameCount: entries.count,
                        frameHeight: firstImage.height,
                        colorSpace: colorSpace
                    ) { idx, rect in
                        loadDonor(idx)?.cropping(to: rect)
                    }
                }
            }
        }

        // 3. Detect localized stationary floating badges/buttons.
        var detectedOverlays: [CGRect] = []
        if cleanupOptions.suppressStationaryOverlays && hasAllThumbnails {
            let rawOverlays = ScrollStationaryOverlayFilter.detectStationaryOverlays(
                frames: thumbnails,
                offsets: offsets,
                fullFrameSize: fullFrameSize
            )
            if cleanupOptions.sidebarHandling != .keep && sidebars.hasAny {
                let scrollX = sidebars.scrollableXRange
                detectedOverlays = rawOverlays.filter { Int($0.midX) >= scrollX.lowerBound && Int($0.midX) < scrollX.upperBound }
            } else {
                detectedOverlays = rawOverlays
            }
        }

        var didMutate = false
        for (index, entry) in entries.enumerated() {
            try cancellation.check()
            try autoreleasepool {
                let end = endRow(at: index)
                let length = end - entry.seam
                guard length > 0, let image = (index == 0 ? firstImage : loadImage(for: entry.file)),
                      image.width == width, image.height == entry.signature.rows,
                      let slice = image.cropping(to: CGRect(x: 0, y: entry.seam, width: width, height: length)) else {
                    throw Rejected.storage
                }
                output.draw(slice, in: CGRect(x: 0, y: height - (entry.offset - first.offset) - end, width: width, height: length))

                // Subtle 2px linear alpha feathering right above internal seams in cleanup mode
                // eliminates faint gradient/anti-aliasing lines without touching raw evidence mode.
                if cleanupOptions.isAnyEnabled, index > 0, entry.seam >= 2 {
                    let seamDestTop = height - (entry.offset - first.offset) - entry.seam
                    for (offsetFromSeam, alpha) in [(2, CGFloat(0.33)), (1, CGFloat(0.67))] {
                        let srcRow = entry.seam - offsetFromSeam
                        if let featherRow = image.cropping(to: CGRect(x: 0, y: srcRow, width: width, height: 1)) {
                            output.saveGState()
                            output.setAlpha(alpha)
                            output.draw(featherRow, in: CGRect(x: 0, y: seamDestTop + offsetFromSeam - 1, width: width, height: 1))
                            output.restoreGState()
                        }
                    }
                }

                let sliceRange = entry.seam..<end

                // Remove localized stationary floating overlays.
                if !detectedOverlays.isEmpty {
                    for overlay in detectedOverlays {
                        if let donor = ScrollStationaryOverlayFilter.findDonorPatch(
                            overlayRect: overlay,
                            sliceRange: sliceRange,
                            targetIndex: index,
                            offsets: offsets,
                            frameHeight: image.height
                        ), let donorImage = loadDonor(donor.donorIndex),
                           let patchImage = donorImage.cropping(to: donor.donorSourceRect) {
                            let patch = donor.targetViewportRect
                            let destRect = CGRect(
                                x: patch.minX,
                                y: CGFloat(height) - CGFloat(entry.offset - first.offset) - patch.maxY,
                                width: patch.width,
                                height: patch.height
                            )
                            output.draw(patchImage, in: destRect)
                            didMutate = true
                        } else {
                            let sliceBounds = CGRect(x: 0, y: entry.seam, width: width, height: length)
                            let patch = overlay.intersection(sliceBounds).integral
                            if !patch.isNull, patch.width >= 1, patch.height >= 1,
                               let profile = BackgroundFillRenderer.sampleBorderProfile(around: overlay, in: image) {
                                let destRect = CGRect(
                                    x: patch.minX,
                                    y: CGFloat(height) - CGFloat(entry.offset - first.offset) - patch.maxY,
                                    width: patch.width,
                                    height: patch.height
                                )
                                output.saveGState()
                                output.setFillColor(profile.fallback.cgColor)
                                output.fill(destRect)
                                output.restoreGState()
                                didMutate = true
                            }
                        }
                    }
                }

                // Remove moving scrollbar thumbs (prefer world-aligned donor patch; fall back to clean temporal track).
                if !detectedScrollbars.isEmpty {
                    for (sbIdx, scrollbar) in detectedScrollbars.enumerated() {
                        if let donor = ScrollCaptureCleaner.findScrollbarDonorPatch(
                            scrollbar: scrollbar,
                            sliceRange: sliceRange,
                            targetIndex: index,
                            offsets: offsets,
                            frameHeight: image.height
                        ), let donorImage = loadDonor(donor.donorIndex),
                           let patchImage = donorImage.cropping(to: donor.donorSourceRect) {
                            let patch = donor.targetViewportRect
                            let destRect = CGRect(
                                x: patch.minX,
                                y: CGFloat(height) - CGFloat(entry.offset - first.offset) - patch.maxY,
                                width: patch.width,
                                height: patch.height
                            )
                            output.draw(patchImage, in: destRect)
                            didMutate = true
                        } else if index < scrollbar.thumbYRanges.count,
                                  let thumbY = scrollbar.thumbYRanges[index] {
                            let overlapY0 = max(sliceRange.lowerBound, thumbY.lowerBound)
                            let overlapY1 = min(sliceRange.upperBound, thumbY.upperBound)
                            if overlapY1 > overlapY0,
                               sbIdx < cleanTrackStrips.count,
                               let cleanTrack = cleanTrackStrips[sbIdx],
                               let patchImage = cleanTrack.cropping(to: CGRect(
                                   x: 0, y: overlapY0,
                                   width: scrollbar.trackXRange.count,
                                   height: overlapY1 - overlapY0
                               )) {
                                let destRect = CGRect(
                                    x: CGFloat(scrollbar.trackXRange.lowerBound),
                                    y: CGFloat(height) - CGFloat(entry.offset - first.offset) - CGFloat(overlapY1),
                                    width: CGFloat(scrollbar.trackXRange.count),
                                    height: CGFloat(overlapY1 - overlapY0)
                                )
                                output.draw(patchImage, in: destRect)
                                didMutate = true
                            }
                        }
                    }
                }
            }
            progress(Double(index + 1) / Double(entries.count))
        }

        // 4. Freeze fixed sidebars (draw once at top + seamless background/divider extension below).
        if cleanupOptions.sidebarHandling == .freeze && sidebars.hasAny {
            func freezeSidebar(xRange: Range<Int>, innerEdgeIsLeft: Bool) {
                guard xRange.count > 0 else { return }
                let topRect = CGRect(x: xRange.lowerBound, y: 0, width: xRange.count, height: firstImage.height)
                if let topSlice = firstImage.cropping(to: topRect) {
                    output.draw(topSlice, in: CGRect(
                        x: CGFloat(xRange.lowerBound),
                        y: CGFloat(height - firstImage.height),
                        width: CGFloat(xRange.count),
                        height: CGFloat(firstImage.height)
                    ))
                    // If a detected scrollbar overlapped this sidebar in frame 0, clean it on the frozen top slice too.
                    for (sbIdx, scrollbar) in detectedScrollbars.enumerated()
                    where scrollbar.trackXRange.overlaps(xRange) {
                        if let thumbY = scrollbar.thumbYRanges.first ?? nil,
                           sbIdx < cleanTrackStrips.count,
                           let cleanTrack = cleanTrackStrips[sbIdx],
                           let patch = cleanTrack.cropping(to: CGRect(
                               x: 0, y: thumbY.lowerBound,
                               width: scrollbar.trackXRange.count,
                               height: thumbY.count
                           )) {
                            output.draw(patch, in: CGRect(
                                x: CGFloat(scrollbar.trackXRange.lowerBound),
                                y: CGFloat(height - thumbY.upperBound),
                                width: CGFloat(scrollbar.trackXRange.count),
                                height: CGFloat(thumbY.count)
                            ))
                        }
                    }
                }
                let extHeight = height - firstImage.height
                if extHeight > 0,
                   let extStrip = ScrollCaptureCleaner.sampleSidebarExtensionStrip(
                       from: firstImage,
                       sidebarXRange: xRange,
                       innerEdgeIsLeft: innerEdgeIsLeft
                   ) {
                    output.saveGState()
                    output.interpolationQuality = .none
                    output.draw(extStrip, in: CGRect(
                        x: CGFloat(xRange.lowerBound),
                        y: 0,
                        width: CGFloat(xRange.count),
                        height: CGFloat(extHeight)
                    ))
                    output.restoreGState()
                }
                didMutate = true
            }

            if sidebars.leftWidth > 0 {
                freezeSidebar(xRange: 0..<sidebars.leftWidth, innerEdgeIsLeft: false)
            }
            if sidebars.rightWidth > 0 {
                freezeSidebar(xRange: (width - sidebars.rightWidth)..<width, innerEdgeIsLeft: true)
            }
        }

        try cancellation.check()
        guard var image = output.makeImage() else { throw CaptureError.unableToRender }

        // 5. Auto-crop fixed sidebars and/or consistent sticky footer.
        var cropX = 0
        var cropW = width
        if cleanupOptions.sidebarHandling == .crop && sidebars.hasAny {
            let scrollX = sidebars.scrollableXRange
            if scrollX.count >= 48, scrollX.count < width {
                cropX = scrollX.lowerBound
                cropW = scrollX.count
            }
        }
        var cropH = height
        if cleanupOptions.trimStickyFooter {
            let footerH = ScrollCaptureCleaner.detectConsistentStickyFooterHeight(
                signatures: entries.map(\.signature),
                offsets: offsets
            )
            if footerH >= 24, height - footerH >= 64 {
                cropH = height - footerH
            }
        }
        if (cropX > 0 || cropW < width || cropH < height),
           let cropped = image.cropping(to: CGRect(x: cropX, y: 0, width: cropW, height: cropH)) {
            image = cropped
            didMutate = true
        }

        return RenderOutput(image: image, didSuppressStationaryOverlays: didMutate)
    }

    private static func load(_ file: URL) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(file as CFURL, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCache: false] as CFDictionary)
    }

    private static func signature(for buffer: CVPixelBuffer) -> ScrollSignature? {
        guard CVPixelBufferGetPixelFormatType(buffer) == kCVPixelFormatType_32BGRA,
              CVPixelBufferLockBaseAddress(buffer, .readOnly) == kCVReturnSuccess else { return nil }
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        let width = CVPixelBufferGetWidth(buffer)
        let rows = CVPixelBufferGetHeight(buffer)
        guard width >= 48, rows >= 64, let pixels = CVPixelBufferGetBaseAddress(buffer) else { return nil }
        let columns = min(96, width / 2)
        let bytesPerRow = CVPixelBufferGetBytesPerRow(buffer)
        let edge = max(2, width / 22)
        let usableWidth = max(1, width - 2 * edge)
        let positions = (0..<columns).map { (edge + $0 * usableWidth / columns) * 4 }
        var samples: [UInt8] = []
        var texture: [UInt8] = []
        samples.reserveCapacity(rows * columns)
        texture.reserveCapacity(rows)
        for y in 0..<rows {
            let row = pixels.advanced(by: y * bytesPerRow).assumingMemoryBound(to: UInt8.self)
            var darkest: UInt8 = 255
            var brightest: UInt8 = 0
            for x in positions {
                // 3-tap horizontal [1, 2, 1]/4 filter reduces 1px thin-glyph aliasing & subpixel jitter.
                let l0 = (Int(row[x - 2]) * 54 + Int(row[x - 3]) * 183 + Int(row[x - 4]) * 19) >> 8
                let l1 = (Int(row[x + 2]) * 54 + Int(row[x + 1]) * 183 + Int(row[x]) * 19) >> 8
                let l2 = (Int(row[x + 6]) * 54 + Int(row[x + 5]) * 183 + Int(row[x + 4]) * 19) >> 8
                let luma = UInt8((l0 + l1 * 2 + l2) >> 2)
                samples.append(luma)
                darkest = min(darkest, luma)
                brightest = max(brightest, luma)
            }
            texture.append(brightest - darkest)
        }
        return ScrollSignature(rows: rows, columns: columns, samples: samples, texture: texture)
    }
}

private final class ScrollStitchCancellation: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false

    func cancel() {
        lock.withLock { cancelled = true }
    }

    func check() throws {
        if lock.withLock({ cancelled }) { throw CancellationError() }
    }
}
