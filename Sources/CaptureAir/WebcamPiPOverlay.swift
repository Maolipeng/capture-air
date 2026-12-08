import AppKit
import AVFoundation
import CaptureAirCore
import Observation
import SwiftUI

enum WebcamBubbleShape: String, CaseIterable {
    case circle
    case roundedRect
}

enum WebcamBubbleSize: CGFloat, CaseIterable {
    case small = 144
    case medium = 188
    case large = 236

    var next: WebcamBubbleSize {
        switch self {
        case .small: .medium
        case .medium: .large
        case .large: .small
        }
    }
}

@MainActor
@Observable
private final class WebcamPiPState {
    var shape: WebcamBubbleShape = .circle
    var size: WebcamBubbleSize = .medium
    var isMirrored = true
    var statusMessage: String?
}

private struct CaptureSessionBox: @unchecked Sendable {
    let session: AVCaptureSession
}

/// Native hardware-accelerated AVCaptureSession webcam bubble recorded directly
/// into the ScreenCaptureKit stream via `exceptingWindowIDs` with zero export overhead.
@MainActor
final class WebcamPiPController {
    private var panel: NSPanel?
    private let state = WebcamPiPState()
    private let session = AVCaptureSession()
    private let sessionQueue = DispatchQueue(label: "com.captureair.webcam.session", qos: .userInitiated)
    private var isConfigured = false
    private(set) var isRunning = false
    private var anchorRegion: CGRect = .zero

    var windowID: CGWindowID? {
        guard let panel, panel.isVisible else { return nil }
        return CGWindowID(panel.windowNumber)
    }

    init(desktopRegion: CGRect) {
        self.anchorRegion = desktopRegion
    }

    func prepareAndStart() async -> Bool {
        let granted = await AVCaptureDevice.requestAccess(for: .video)
        guard granted else {
            state.statusMessage = L10n.t("未授权摄像头", "Camera access denied")
            return false
        }
        guard AVCaptureDevice.default(for: .video) != nil else {
            state.statusMessage = L10n.t("未检测到摄像头", "No camera detected")
            return false
        }

        ensurePanel()
        panel?.orderFrontRegardless()

        if !isConfigured {
            isConfigured = true
            let box = CaptureSessionBox(session: session)
            sessionQueue.async {
                let capSession = box.session
                capSession.beginConfiguration()
                capSession.sessionPreset = .medium
                if let device = AVCaptureDevice.default(for: .video),
                   let input = try? AVCaptureDeviceInput(device: device),
                   capSession.canAddInput(input) {
                    capSession.addInput(input)
                }
                capSession.commitConfiguration()
                capSession.startRunning()
            }
        } else {
            let box = CaptureSessionBox(session: session)
            sessionQueue.async {
                if !box.session.isRunning { box.session.startRunning() }
            }
        }
        isRunning = true
        return true
    }

    func stop() {
        isRunning = false
        panel?.orderOut(nil)
        let box = CaptureSessionBox(session: session)
        sessionQueue.async {
            if box.session.isRunning {
                box.session.stopRunning()
            }
        }
    }

    private func toggleShape() {
        state.shape = state.shape == .circle ? .roundedRect : .circle
        resizePanel()
    }

    private func cycleSize() {
        state.size = state.size.next
        resizePanel()
    }

    private func toggleMirror() {
        state.isMirrored.toggle()
    }

    private func bubbleFrameSize() -> CGSize {
        let base = state.size.rawValue
        return state.shape == .circle
            ? CGSize(width: base, height: base)
            : CGSize(width: (base * 1.28).rounded(), height: base)
    }

    private func resizePanel() {
        guard let panel else { return }
        AirTheme.resizeFloatingPanel(panel, to: bubbleFrameSize())
    }

    private func ensurePanel() {
        if panel != nil { return }
        let size = bubbleFrameSize()
        let margin: CGFloat = 20
        let origin = CGPoint(
            x: anchorRegion.minX + margin,
            y: anchorRegion.minY + margin
        )
        let rect = CGRect(origin: origin, size: size)
        let p = NSPanel(
            contentRect: rect,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        p.backgroundColor = .clear
        p.isOpaque = false
        p.hasShadow = true
        p.isMovable = true
        p.isMovableByWindowBackground = true
        p.hidesOnDeactivate = false
        p.level = AirTheme.WindowPriority.overlay
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]

        let root = WebcamPiPView(
            session: session,
            state: state,
            onToggleShape: { [weak self] in self?.toggleShape() },
            onCycleSize: { [weak self] in self?.cycleSize() },
            onToggleMirror: { [weak self] in self?.toggleMirror() },
            onClose: { [weak self] in self?.stop() }
        )
        let host = NSHostingView(rootView: root)
        host.sizingOptions = []
        host.frame = CGRect(origin: .zero, size: size)
        p.contentView = host
        self.panel = p
    }
}

private struct WebcamPiPView: View {
    let session: AVCaptureSession
    let state: WebcamPiPState
    let onToggleShape: () -> Void
    let onCycleSize: () -> Void
    let onToggleMirror: () -> Void
    let onClose: () -> Void

    @State private var hovered = false

    var body: some View {
        let isCircle = state.shape == .circle
        let corner: CGFloat = isCircle ? state.size.rawValue / 2 : 18

        ZStack {
            CameraPreviewRepresentable(session: session, isMirrored: state.isMirrored)
                .clipShape(RoundedRectangle(cornerRadius: corner, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: corner, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.82), lineWidth: 2.5)
                )

            if hovered {
                VStack {
                    Spacer()
                    HStack(spacing: 6) {
                        pillBtn(icon: isCircle ? "rectangle" : "circle", help: L10n.t("切换圆形 / 方形", "Toggle Circle / Rounded Rect"), action: onToggleShape)
                        pillBtn(icon: "arrow.up.left.and.arrow.down.right", help: L10n.t("切换大小", "Cycle Size"), action: onCycleSize)
                        pillBtn(icon: "arrow.left.and.right.righttriangle.left.righttriangle.right", help: L10n.t("镜像翻转", "Flip Horizontally"), action: onToggleMirror)
                        pillBtn(icon: "xmark", help: L10n.t("关闭摄像头", "Close Camera"), action: onClose)
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .background(Color.black.opacity(0.68), in: Capsule())
                    .padding(.bottom, 10)
                }
                .transition(.opacity)
            }
        }
        .onHover { flag in
            withAnimation(AirTheme.gentleEase) { hovered = flag }
        }
    }

    private func pillBtn(icon: String, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 22, height: 22)
        }
        .buttonStyle(.plain)
        .help(help)
    }
}

private struct CameraPreviewRepresentable: NSViewRepresentable {
    let session: AVCaptureSession
    let isMirrored: Bool

    func makeNSView(context: Context) -> CameraPreviewNSView {
        CameraPreviewNSView(session: session, isMirrored: isMirrored)
    }

    func updateNSView(_ nsView: CameraPreviewNSView, context: Context) {
        nsView.setMirrored(isMirrored)
    }
}

@MainActor
private final class CameraPreviewNSView: NSView {
    private let previewLayer: AVCaptureVideoPreviewLayer

    init(session: AVCaptureSession, isMirrored: Bool) {
        self.previewLayer = AVCaptureVideoPreviewLayer(session: session)
        super.init(frame: .zero)
        wantsLayer = true
        previewLayer.videoGravity = .resizeAspectFill
        layer?.addSublayer(previewLayer)
        setMirrored(isMirrored)
    }

    required init?(coder: NSCoder) { nil }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        previewLayer.frame = bounds
        CATransaction.commit()
    }

    func setMirrored(_ mirrored: Bool) {
        if let conn = previewLayer.connection, conn.isVideoMirroringSupported {
            conn.automaticallyAdjustsVideoMirroring = false
            conn.isVideoMirrored = mirrored
        }
    }
}
