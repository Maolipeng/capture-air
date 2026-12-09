import CaptureAirCore
import CoreImage
import CoreMedia
import ImageIO
import ScreenCaptureKit
import UniformTypeIdentifiers

struct ScrollProgress: @unchecked Sendable {
    var status = L10n.t("正在等待首帧…", "Waiting for first frame…")
    var frames = 0
    var height = 0
    var canUndo = false
    var seamRange: ClosedRange<Int>?
    var seam: Int?
    var seamPreview: CGImage?
}

// SCStream and all public commands use the same serial queue. State and pixel
// buffers stay on that queue, and only progress and completed CGImages leave it.
final class ScrollFrameCollector: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    private struct Frame {
        let file: URL
        let signature: ScrollSignature
        let offset: Int
        var seam: Int
        let seamRange: ClosedRange<Int>?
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

    let queue = DispatchQueue(label: "com.captureair.scroll.frames", qos: .userInitiated)
    private let directory: URL
    private var context: CIContext { ImageDocument.sharedCIContext }
    private let onProgress: @Sendable (ScrollProgress) -> Void
    private var entries: [Frame] = []
    private var latest: (buffer: CVPixelBuffer, signature: ScrollSignature)?
    private var observed: ScrollSignature?
    private var firstPendingTime: CFAbsoluteTime?
    private var settle: DispatchWorkItem?
    private var accepting = true
    private var atLimit = false
    private var status = L10n.t("正在等待首帧…", "Waiting for first frame…")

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
        guard type == .screen, accepting, !atLimit,
              let metadata = (CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false)
                as? [[SCStreamFrameInfo: Any]])?.first,
              let status = metadata[.status] as? Int, status == SCFrameStatus.complete.rawValue,
              let buffer = sample.imageBuffer, let signature = Self.signature(for: buffer) else { return }

        if let observed, signature.resembles(observed) { return }
        observed = signature
        latest = (buffer, signature)

        let now = CFAbsoluteTimeGetCurrent()
        if firstPendingTime == nil { firstPendingTime = now }

        // Anti-stall: if a localized animation/spinner keeps changing pixels for >1.1s,
        // stop postponing the settle timer and attempt a commit on the current frame.
        if let start = firstPendingTime, now - start >= 1.1 {
            settle?.cancel()
            commitStableFrame()
            return
        }

        settle?.cancel()
        let item = DispatchWorkItem { [weak self] in self?.commitStableFrame() }
        settle = item
        queue.asyncAfter(deadline: .now() + .milliseconds(300), execute: item)
    }

    func stream(_ stream: SCStream, didStopWithError error: any Error) {
        queue.async { [self] in
            guard accepting else { return }
            accepting = false
            settle?.cancel()
            latest = nil
            firstPendingTime = nil
            publish(entries.isEmpty
                ? L10n.t("采集已中断，请取消后重试。", "Capture interrupted. Cancel and try again.")
                : L10n.t("采集已中断，可完成已拼接的部分。", "Capture interrupted. You can finish the stitched portion."))
        }
    }

    func undo() {
        queue.async { [self] in
            guard entries.count > 1, let last = entries.popLast() else { return }
            try? FileManager.default.removeItem(at: last.file)
            settle?.cancel()
            latest = nil
            firstPendingTime = nil
            atLimit = false
            publish(L10n.t("已撤回。回到上一段附近，再向下滚动。", "Undone. Return near the previous segment and scroll down."))
        }
    }

    func adjustSeam(_ delta: Int) {
        queue.async { [self] in
            guard entries.count > 1, let range = entries.last?.seamRange else { return }
            let index = entries.count - 1
            let current = entries[index].seam
            let updated = min(range.upperBound, max(range.lowerBound, current + delta))
            guard updated != current else { return }
            entries[index].seam = updated
            publish(L10n.t("已调整最近接缝（\(updated) px）。", "Adjusted latest seam (\(updated) px)."))
        }
    }

    func stopAccepting() {
        queue.async { [self] in
            accepting = false
            settle?.cancel()
            latest = nil
            firstPendingTime = nil
        }
    }

    func image() async throws -> CGImage {
        try await withCheckedThrowingContinuation { continuation in
            queue.async { [self] in
                continuation.resume(with: Result { try render() })
            }
        }
    }

    private func commitStableFrame() {
        settle = nil
        firstPendingTime = nil
        guard accepting, !atLimit, let frame = latest else { return }
        latest = nil
        let signature = frame.signature
        let width = CVPixelBufferGetWidth(frame.buffer)
        var offset = 0
        var seam = 0
        var seamRange: ClosedRange<Int>?

        if let previous = entries.last {
            if signature.resembles(previous.signature) { return }
            switch ScrollAlignment.match(previous.signature, signature) {
            case .reverse:
                publish(L10n.t("已向上滚动。回到最后一段附近再向下。", "Scrolled up. Return near the last segment and scroll down."))
                return
            case .uncertain:
                publish(L10n.t("无法确认重叠。回滚一点，停稳后再试。", "Overlap unclear. Scroll back slightly and pause."))
                return
            case .forward(let join):
                offset = previous.offset + join.shift
                let minimum = max(join.seamRange.lowerBound, previous.seam - join.shift + 1)
                guard minimum <= join.seamRange.upperBound else {
                    publish(L10n.t("接缝超出重叠范围。请回滚一点再试。", "Seam outside overlap range. Scroll back slightly and retry."))
                    return
                }
                seamRange = minimum...join.seamRange.upperBound
                seam = max(minimum, join.seam)
            }
        }

        do {
            let height = offset + signature.rows
            guard height <= 16_000, width * height <= 64_000_000, entries.count < 200 else { throw Rejected.limits }
            let source = CIImage(cvPixelBuffer: frame.buffer)
            guard let image = context.createCGImage(source, from: source.extent) else { throw Rejected.storage }
            let file = directory.appending(path: "\(UUID()).png")
            guard let output = CGImageDestinationCreateWithURL(file as CFURL, UTType.png.identifier as CFString, 1, nil) else {
                throw Rejected.storage
            }
            CGImageDestinationAddImage(output, image, nil)
            guard CGImageDestinationFinalize(output) else {
                try? FileManager.default.removeItem(at: file)
                throw Rejected.storage
            }
            entries.append(Frame(file: file, signature: signature, offset: offset, seam: seam, seamRange: seamRange))
            publish(entries.count == 1
                ? L10n.t("首帧就绪，向下滚动一段后停一下。", "First frame ready. Scroll down a bit and pause.")
                : L10n.t("已添加第 \(entries.count) 段，可继续向下滚动。", "Added segment \(entries.count). Keep scrolling down."))
        } catch let error as Rejected {
            if case .limits = error { atLimit = true }
            publish(error.message)
        } catch {
            publish(Rejected.storage.message)
        }
    }

    private func publish(_ message: String) {
        status = message
        let last = entries.last
        let preview = renderLatestSeamPreview()
        onProgress(ScrollProgress(
            status: status, frames: entries.count, height: last.map { $0.offset + $0.signature.rows } ?? 0,
            canUndo: entries.count > 1, seamRange: last?.seamRange, seam: last?.seam,
            seamPreview: preview
        ))
    }

    /// Generates a compact live preview around the latest stitch seam so ↑/↓ adjustments are visible immediately.
    private func renderLatestSeamPreview() -> CGImage? {
        guard entries.count >= 2 else { return nil }
        let prev = entries[entries.count - 2]
        let curr = entries[entries.count - 1]
        guard let prevImg = Self.load(prev.file), let currImg = Self.load(curr.file),
              prevImg.width == currImg.width else { return nil }

        let shift = curr.offset - prev.offset
        let prevSeamY = shift + curr.seam
        let halfBand = 48
        let topH = min(halfBand, max(0, prevSeamY - prev.seam))
        let botH = min(halfBand, max(0, currImg.height - curr.seam))
        let totalH = topH + botH
        guard topH > 0, botH > 0, totalH > 0 else { return nil }

        let srcW = prevImg.width
        let targetW = min(srcW, 600)
        let scale = CGFloat(targetW) / CGFloat(srcW)
        let targetTopH = max(1, Int((CGFloat(topH) * scale).rounded()))
        let targetBotH = max(1, Int((CGFloat(botH) * scale).rounded()))
        let targetH = targetTopH + targetBotH

        let cs = ImageDocument.compatibleColorSpace(for: prevImg)
        guard let ctx = ImageDocument.bitmap(width: targetW, height: targetH, colorSpace: cs),
              let topSlice = prevImg.cropping(to: CGRect(x: 0, y: prevSeamY - topH, width: srcW, height: topH)),
              let botSlice = currImg.cropping(to: CGRect(x: 0, y: curr.seam, width: srcW, height: botH)) else {
            return nil
        }

        ctx.interpolationQuality = .medium
        // Bottom-left CG coordinates: topSlice goes on top (y = targetBotH), botSlice on bottom (y = 0).
        ctx.draw(topSlice, in: CGRect(x: 0, y: targetBotH, width: targetW, height: targetTopH))
        ctx.draw(botSlice, in: CGRect(x: 0, y: 0, width: targetW, height: targetBotH))

        // Subtle dashed cyan seam guide line.
        ctx.setStrokeColor(CGColor(srgbRed: 0.28, green: 0.72, blue: 1, alpha: 0.85))
        ctx.setLineWidth(1.5)
        ctx.setLineDash(phase: 0, lengths: [6, 4])
        ctx.move(to: CGPoint(x: 0, y: CGFloat(targetBotH)))
        ctx.addLine(to: CGPoint(x: CGFloat(targetW), y: CGFloat(targetBotH)))
        ctx.strokePath()
        return ctx.makeImage()
    }

    private func render() throws -> CGImage {
        guard let first = entries.first, let last = entries.last else { throw Rejected.noFrame }
        guard let firstImage = Self.load(first.file) else { throw Rejected.storage }
        if entries.count == 1 { return firstImage }
        let width = firstImage.width
        let height = last.offset + last.signature.rows
        let colorSpace = ImageDocument.compatibleColorSpace(for: firstImage)
        guard let output = ImageDocument.bitmap(width: width, height: height, colorSpace: colorSpace) else {
            throw CaptureError.unableToRender
        }

        for (index, entry) in entries.enumerated() {
            try autoreleasepool {
                let end: Int
                if index + 1 < entries.count {
                    let next = entries[index + 1]
                    end = next.offset - entry.offset + next.seam
                } else {
                    end = entry.signature.rows
                }
                let length = end - entry.seam
                guard length > 0, let image = (index == 0 ? firstImage : Self.load(entry.file)),
                      image.width == width, image.height == entry.signature.rows,
                      let slice = image.cropping(to: CGRect(x: 0, y: entry.seam, width: width, height: length)) else {
                    throw Rejected.storage
                }
                output.draw(slice, in: CGRect(x: 0, y: height - entry.offset - end, width: width, height: length))
            }
        }
        guard let image = output.makeImage() else { throw CaptureError.unableToRender }
        return image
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
        let columns = min(64, width / 2)
        let bytesPerRow = CVPixelBufferGetBytesPerRow(buffer)
        let edge = max(1, width / 22)
        let positions = (0..<columns).map { (edge + $0 * (width - 2 * edge) / columns) * 4 }
        var samples: [UInt8] = []
        var texture: [UInt8] = []
        samples.reserveCapacity(rows * columns)
        texture.reserveCapacity(rows)
        for y in 0..<rows {
            let row = pixels.advanced(by: y * bytesPerRow).assumingMemoryBound(to: UInt8.self)
            var darkest: UInt8 = 255
            var brightest: UInt8 = 0
            for x in positions {
                let luma = UInt8((Int(row[x + 2]) * 54 + Int(row[x + 1]) * 183 + Int(row[x]) * 19) >> 8)
                samples.append(luma)
                darkest = min(darkest, luma)
                brightest = max(brightest, luma)
            }
            texture.append(brightest - darkest)
        }
        return ScrollSignature(rows: rows, columns: columns, samples: samples, texture: texture)
    }
}
