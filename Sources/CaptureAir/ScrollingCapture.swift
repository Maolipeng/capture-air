import AppKit
import ScreenCaptureKit
import SwiftUI

@MainActor
@Observable
final class ScrollControlsState {
    var progress = ScrollProgress()
    var isFinishing = false
}

@MainActor
final class ScrollingCapture {
    let state = ScrollControlsState()
    let displayID: CGDirectDisplayID
    let scaleFactor: CGFloat
    private let collector: ScrollFrameCollector
    private let config: SCStreamConfiguration
    private var stream: SCStream?
    private let border: NSPanel
    private let controls: NSPanel
    private var started = false
    private var cancelled = false

    init(
        displayID: CGDirectDisplayID, scaleFactor: CGFloat, region: CGRect, screenFrame: CGRect,
        visibleFrame: CGRect, pixelSize: CGSize,
        onFinish: @escaping () -> Void, onCancel: @escaping () -> Void
    ) throws {
        self.displayID = displayID
        self.scaleFactor = scaleFactor
        let status = state
        collector = try ScrollFrameCollector { [weak status] progress in
            Task { @MainActor in status?.progress = progress }
        }

        let config = SCStreamConfiguration()
        config.sourceRect = region
        config.width = Int(pixelSize.width)
        config.height = Int(pixelSize.height)
        config.pixelFormat = kCVPixelFormatType_32BGRA
        config.minimumFrameInterval = CMTime(value: 1, timescale: 10)
        config.queueDepth = 3
        config.showsCursor = false
        self.config = config

        let desktopRegion = CGRect(
            x: screenFrame.minX + region.minX,
            y: screenFrame.maxY - region.maxY,
            width: region.width, height: region.height
        )
        border = Self.panel(at: desktopRegion.insetBy(dx: -2, dy: -2))
        border.ignoresMouseEvents = true
        border.contentView = ScrollCaptureBorder(frame: CGRect(origin: .zero, size: border.frame.size))

        let view = NSHostingView(rootView: ScrollControls(
            state: state, finish: onFinish, cancel: onCancel,
            undo: { [weak collector] in collector?.undo() },
            moveSeam: { [weak collector] in collector?.adjustSeam($0) }
        ))
        view.sizingOptions = []
        let initialSize = CGSize(width: 356, height: 176)
        controls = Self.panel(at: Self.controlsFrame(size: initialSize, around: desktopRegion, visible: visibleFrame))
        controls.contentView = view
        controls.isMovableByWindowBackground = true
        controls.hasShadow = true
    }

    func start() async throws {
        // Order panels onto screen first, then build a fresh SCContentFilter so
        // Capture Air's own border and controls are guaranteed excluded from capture.
        border.orderFrontRegardless()
        controls.orderFrontRegardless()

        let filter = try await ScreenCapture.freshDisplayFilter(for: displayID)
        if cancelled { throw CancellationError() }

        let stream = SCStream(filter: filter, configuration: config, delegate: collector)
        self.stream = stream
        try stream.addStreamOutput(collector, type: .screen, sampleHandlerQueue: collector.queue)
        try await stream.startCapture()
        if cancelled {
            try? await stream.stopCapture()
            throw CancellationError()
        }
        started = true
    }

    func result() async throws -> CGImage {
        state.isFinishing = true
        do {
            let image = try await collector.image()
            cancel()
            return image
        } catch {
            state.isFinishing = false
            state.progress.status = "暂时无法合成，可重试或撤回最近一段。"
            throw error
        }
    }

    func cancel() {
        guard !cancelled else { return }
        cancelled = true
        border.orderOut(nil)
        controls.orderOut(nil)
        collector.stopAccepting()
        if started, let stream {
            self.stream = nil
            Task { [stream, collector] in
                try? await stream.stopCapture()
                try? stream.removeStreamOutput(collector, type: .screen)
            }
        }
    }

    private static func panel(at rect: CGRect) -> NSPanel {
        let panel = NSPanel(contentRect: rect, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = false
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        return panel
    }

    private static func controlsFrame(size: CGSize, around region: CGRect, visible: CGRect) -> CGRect {
        let gap: CGFloat = 8
        let centerX = min(max(visible.minX + gap, region.midX - size.width / 2), visible.maxX - size.width - gap)
        let centerY = min(max(visible.minY + gap, region.midY - size.height / 2), visible.maxY - size.height - gap)
        let above = region.maxY + gap
        let below = region.minY - size.height - gap
        if above + size.height <= visible.maxY { return CGRect(origin: CGPoint(x: centerX, y: above), size: size) }
        if below >= visible.minY { return CGRect(origin: CGPoint(x: centerX, y: below), size: size) }
        if region.maxX + gap + size.width <= visible.maxX {
            return CGRect(origin: CGPoint(x: region.maxX + gap, y: centerY), size: size)
        }
        if region.minX - gap - size.width >= visible.minX {
            return CGRect(origin: CGPoint(x: region.minX - gap - size.width, y: centerY), size: size)
        }
        return CGRect(origin: CGPoint(x: centerX, y: visible.maxY - size.height - gap), size: size)
    }
}

private final class ScrollCaptureBorder: NSView {
    override func draw(_ dirtyRect: NSRect) {
        NSColor.systemBlue.setStroke()
        let line = NSBezierPath(rect: bounds.insetBy(dx: 1, dy: 1))
        line.lineWidth = 2
        line.stroke()
    }
}

private struct ScrollControls: View {
    let state: ScrollControlsState
    let finish: () -> Void
    let cancel: () -> Void
    let undo: () -> Void
    let moveSeam: (Int) -> Void

    var body: some View {
        AirFloatingChrome(cornerRadius: 14, padding: 13) {
            VStack(alignment: .leading, spacing: 9) {
                HStack(spacing: 7) {
                    AirLiveDot(color: AirTheme.glacialBlue, pulsing: !state.isFinishing)
                    Text("滚动长截图").font(.system(size: 13, weight: .semibold))
                    Spacer()
                    if state.progress.frames > 0 {
                        Text("\(state.progress.frames) 段 · \(state.progress.height) px")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(Color.primary.opacity(0.06), in: Capsule())
                    }
                }
                .frame(height: 22)
                Text(state.isFinishing ? "正在合成长图…" : state.progress.status)
                    .font(.caption)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .frame(height: 15)

                ZStack {
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(Color.primary.opacity(0.05))
                    if let preview = state.progress.seamPreview {
                        Image(decorative: preview, scale: 2)
                            .resizable()
                            .scaledToFit()
                            .frame(maxWidth: .infinity, maxHeight: 56)
                            .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                    } else {
                        Text("滚动拼接 2 段后在此显示实时接缝预览")
                            .font(.caption2)
                            .foregroundStyle(.secondary.opacity(0.75))
                    }
                }
                .frame(maxWidth: .infinity)
                .frame(height: 56)
                .overlay(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .strokeBorder(
                            state.progress.seamPreview != nil ? AirTheme.glacialBlue.opacity(0.35) : Color.primary.opacity(0.08),
                            lineWidth: 1
                        )
                )

                HStack(spacing: 6) {
                    AirIconButton(icon: "arrow.up", title: "上移最近接缝 4 px", isDisabled: !canMoveSeam(-4), size: CGSize(width: 26, height: 26)) {
                        moveSeam(-4)
                    }
                    AirIconButton(icon: "arrow.down", title: "下移最近接缝 4 px", isDisabled: !canMoveSeam(4), size: CGSize(width: 26, height: 26)) {
                        moveSeam(4)
                    }
                    Button("撤回一段", action: undo)
                        .controlSize(.small)
                        .disabled(!state.progress.canUndo)
                    Spacer()
                    Button("取消", action: cancel)
                        .controlSize(.small)
                    AirPrimaryCTA(title: "完成", height: 26, compact: true, action: finish)
                        .disabled(state.progress.frames == 0)
                        .opacity(state.progress.frames == 0 ? 0.45 : 1)
                }
                .disabled(state.isFinishing)
            }
            .frame(width: 326)
        }
    }

    private func canMoveSeam(_ delta: Int) -> Bool {
        guard let seam = state.progress.seam, let range = state.progress.seamRange else { return false }
        return delta < 0 ? seam > range.lowerBound : seam < range.upperBound
    }
}
