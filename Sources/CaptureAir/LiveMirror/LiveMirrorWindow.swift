import AppKit
import CaptureAirCore
import CoreImage
import Observation
import ScreenCaptureKit
import SwiftUI

@MainActor
@Observable
final class LiveMirrorState {
    var latestFrame: CGImage?
    var isFrozen = false
    var statusText = L10n.t("实时镜像中（静音）", "Live Mirror (Muted)")
    var sourceLost = false
    var isCollapsed = false
}

private final class LiveMirrorSink: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    let queue = DispatchQueue(label: "com.captureair.mirror.frames", qos: .userInteractive)
    private var ciContext: CIContext { ImageDocument.sharedCIContext }
    private var isFrozen = false
    private let onFrame: @Sendable (CGImage) -> Void
    private let onStopped: @Sendable (String) -> Void

    init(onFrame: @escaping @Sendable (CGImage) -> Void, onStopped: @escaping @Sendable (String) -> Void) {
        self.onFrame = onFrame
        self.onStopped = onStopped
    }

    func setFrozen(_ frozen: Bool) {
        queue.async { [self] in isFrozen = frozen }
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sample: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, !isFrozen,
              let meta = (CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false)
                as? [[SCStreamFrameInfo: Any]])?.first,
              let raw = meta[.status] as? Int, raw == SCFrameStatus.complete.rawValue,
              let buffer = sample.imageBuffer else { return }
        let ci = CIImage(cvPixelBuffer: buffer)
        if let cg = ciContext.createCGImage(ci, from: ci.extent) {
            onFrame(cg)
        }
    }

    func stream(_ stream: SCStream, didStopWithError error: any Error) {
        onStopped(L10n.t("镜像源已关闭或不可用 · 已冻结最后有效画面", "Source closed or unavailable · Last frame frozen"))
    }
}

@MainActor
final class LiveMirrorSession: NSObject, NSWindowDelegate {
    let state = LiveMirrorState()
    private(set) var isActive = false

    private var panel: NSPanel?
    private var expandedFrameSize: CGSize?
    private var stream: SCStream?
    private var sink: LiveMirrorSink?

    var onSnapshot: ((CGImage) -> Void)?
    var onClosed: (() -> Void)?

    func startRegion(displayID: CGDirectDisplayID, region: CGRect, pixelSize: CGSize) async throws {
        stop()
        let config = SCStreamConfiguration()
        config.sourceRect = region
        config.width = max(16, Int(pixelSize.width))
        config.height = max(16, Int(pixelSize.height))
        config.pixelFormat = kCVPixelFormatType_32BGRA
        config.minimumFrameInterval = CMTime(value: 1, timescale: 30)
        config.capturesAudio = false
        config.showsCursor = true

        presentPanel(aspectSize: region.size, title: L10n.t("\(L10n.appName) · 实时区域镜像", "\(L10n.appName) · Live Region Mirror"))
        let filter = try await ScreenCapture.freshDisplayFilter(for: displayID)
        try await startStream(filter: filter, config: config)
    }

    func startWindow(_ target: WindowTarget) async throws {
        stop()
        let filter = SCContentFilter(desktopIndependentWindow: target.window)
        let config = SCStreamConfiguration()
        let scale = max(1, CGFloat(filter.pointPixelScale))
        config.width = max(16, Int((target.window.frame.width * scale).rounded()))
        config.height = max(16, Int((target.window.frame.height * scale).rounded()))
        config.pixelFormat = kCVPixelFormatType_32BGRA
        config.minimumFrameInterval = CMTime(value: 1, timescale: 30)
        config.capturesAudio = false
        config.showsCursor = true

        presentPanel(aspectSize: target.window.frame.size, title: L10n.t("\(L10n.appName) · 镜像「\(target.name)」", "\(L10n.appName) · Mirror \"\(target.name)\""))
        try await startStream(filter: filter, config: config)
    }

    func toggleFreeze() {
        state.isFrozen.toggle()
        sink?.setFrozen(state.isFrozen)
        state.statusText = state.isFrozen
            ? L10n.t("已冻结画面", "Frame Frozen")
            : L10n.t("实时镜像中（静音）", "Live Mirror (Muted)")
    }

    func stop() {
        let activeStream = stream
        stream = nil
        sink = nil
        isActive = false
        state.latestFrame = nil
        panel?.delegate = nil
        panel?.orderOut(nil)
        panel = nil
        if let activeStream {
            Task { try? await activeStream.stopCapture() }
        }
    }

    func windowWillClose(_ notification: Notification) {
        stop()
        onClosed?()
    }

    private func presentPanel(aspectSize: CGSize, title: String) {
        let screen = NSScreen.main ?? NSScreen.screens.first
        let vis = screen?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1280, height: 800)
        let factor = min(1, 560 / max(1, aspectSize.width), 380 / max(1, aspectSize.height))
        let w = max(280, aspectSize.width * factor)
        let h = max(180, aspectSize.height * factor + 38)
        let rect = CGRect(x: vis.maxX - w - 28, y: vis.maxY - h - 48, width: w, height: h)

        let p = NSPanel(
            contentRect: rect,
            styleMask: [.titled, .closable, .resizable, .nonactivatingPanel],
            backing: .buffered, defer: false
        )
        p.title = title
        p.isReleasedWhenClosed = false
        p.hidesOnDeactivate = false
        p.isFloatingPanel = true
        p.isMovableByWindowBackground = true
        p.level = .floating
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        p.contentMinSize = CGSize(width: 260, height: 150)
        p.delegate = self

        let root = LiveMirrorView(
            state: state,
            toggleFreeze: { [weak self] in self?.toggleFreeze() },
            toggleCollapse: { [weak self] in self?.toggleCollapsed() },
            grabFrame: { [weak self] in
                if let img = self?.state.latestFrame { self?.onSnapshot?(img) }
            },
            close: { [weak self] in
                self?.stop()
                self?.onClosed?()
            }
        )
        p.contentView = NSHostingView(rootView: root)
        panel = p
        p.orderFrontRegardless()
    }

    func toggleCollapsed() {
        guard let p = panel else { return }
        let next = !state.isCollapsed
        if next {
            expandedFrameSize = p.frame.size
            state.isCollapsed = true
            let barHeight = p.frameRect(forContentRect: CGRect(x: 0, y: 0, width: p.contentLayoutRect.width, height: 42)).height
            p.contentMinSize = CGSize(width: 260, height: 42)
            AirTheme.resizeFloatingPanel(p, to: CGSize(width: p.frame.width, height: barHeight))
        } else {
            state.isCollapsed = false
            p.contentMinSize = CGSize(width: 260, height: 150)
            let restored = expandedFrameSize ?? CGSize(width: max(320, p.frame.width), height: 240)
            AirTheme.resizeFloatingPanel(p, to: restored)
        }
    }

    private func startStream(filter: SCContentFilter, config: SCStreamConfiguration) async throws {
        let st = state
        st.sourceLost = false
        st.isFrozen = false
        st.statusText = L10n.t("实时镜像中（静音）", "Live Mirror (Muted)")

        let sink = LiveMirrorSink(
            onFrame: { cg in
                Task { @MainActor in st.latestFrame = cg }
            },
            onStopped: { reason in
                Task { @MainActor in
                    st.sourceLost = true
                    st.isFrozen = true
                    st.statusText = reason
                }
            }
        )
        let stream = SCStream(filter: filter, configuration: config, delegate: sink)
        try stream.addStreamOutput(sink, type: .screen, sampleHandlerQueue: sink.queue)
        try await stream.startCapture()
        self.sink = sink
        self.stream = stream
        self.isActive = true
    }
}

private struct LiveMirrorView: View {
    let state: LiveMirrorState
    let toggleFreeze: () -> Void
    let toggleCollapse: () -> Void
    let grabFrame: () -> Void
    let close: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            if !state.isCollapsed {
                ZStack {
                    Color.black
                    if let img = state.latestFrame {
                        Image(decorative: img, scale: 2)
                            .resizable()
                            .scaledToFit()
                    } else {
                        ProgressView(L10n.t("正在连接镜像画面…", "Connecting to mirror…"))
                            .tint(.white)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }

            HStack(spacing: 8) {
                AirLiveDot(
                    color: state.sourceLost ? .orange : state.isFrozen ? .yellow : .green,
                    pulsing: !state.sourceLost && !state.isFrozen
                )
                Text(state.statusText)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer()
                Button(state.isFrozen ? L10n.t("继续", "Resume") : L10n.t("冻结", "Freeze"), action: toggleFreeze)
                    .controlSize(.small)
                    .disabled(state.sourceLost)
                AirPrimaryCTA(title: L10n.t("抓帧", "Snap"), icon: "camera", height: 24, compact: true, action: grabFrame)
                    .disabled(state.latestFrame == nil)
                    .opacity(state.latestFrame == nil ? 0.45 : 1)
                AirIconButton(
                    icon: state.isCollapsed ? "chevron.down" : "minus",
                    title: state.isCollapsed ? L10n.t("展开镜像画面", "Expand Mirror") : L10n.t("收起为细条", "Collapse to Bar"),
                    size: CGSize(width: 24, height: 24),
                    iconSize: 12,
                    action: toggleCollapse
                )
                AirIconButton(icon: "xmark", title: L10n.t("关闭", "Close"), size: CGSize(width: 24, height: 24), iconSize: 12, action: close)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .airGlassBar(fallback: .regularMaterial)
        }
    }
}
