import AppKit
import AVFoundation
import AVKit
import CaptureAirCore
import SwiftUI

@MainActor
final class QuickOverlayPreviewWindow: NSObject, NSWindowDelegate {
    private var panel: NSPanel?
    var onClose: (() -> Void)?
    var isVisible: Bool { panel?.isVisible == true }

    func present(image: CGImage, on screen: CGRect) {
        let size = CGSize(width: min(960, screen.width * 0.85), height: min(800, screen.height * 0.85))
        let rect = CGRect(x: screen.midX - size.width / 2, y: screen.midY - size.height / 2,
                          width: size.width, height: size.height)
        let panel = self.panel ?? PreviewPanel(
            contentRect: rect, styleMask: [.titled, .closable, .resizable, .nonactivatingPanel],
            backing: .buffered, defer: false
        )
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.level = AirTheme.WindowPriority.hud
        panel.delegate = self
        panel.title = L10n.t("截图预览 · \(image.width) × \(image.height) px", "Capture Preview · \(image.width) × \(image.height) px")
        panel.contentViewController = NSHostingController(rootView: LargeCapturePreview(image: image))
        panel.setFrame(panel.frameRect(forContentRect: rect), display: true)
        self.panel = panel
        panel.makeKeyAndOrderFront(nil)
    }

    func present(videoURL: URL, subtitle: String, on screen: CGRect) {
        let size = CGSize(width: min(960, screen.width * 0.85), height: min(720, screen.height * 0.85))
        let rect = CGRect(x: screen.midX - size.width / 2, y: screen.midY - size.height / 2,
                          width: size.width, height: size.height)
        let panel = self.panel ?? PreviewPanel(
            contentRect: rect, styleMask: [.titled, .closable, .resizable, .nonactivatingPanel],
            backing: .buffered, defer: false
        )
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.level = AirTheme.WindowPriority.hud
        panel.delegate = self
        panel.title = L10n.t("视频预览 · \(subtitle)", "Video Preview · \(subtitle)")
        panel.contentViewController = NSHostingController(rootView: LargeVideoPreview(url: videoURL))
        panel.setFrame(panel.frameRect(forContentRect: rect), display: true)
        self.panel = panel
        panel.makeKeyAndOrderFront(nil)
    }

    func close() {
        panel?.close()
    }

    func reposition(on visibleFrame: CGRect) {
        guard let panel, panel.isVisible else { return }
        let frame = panel.frame
        let width = min(frame.width, visibleFrame.width * 0.9)
        let height = min(frame.height, visibleFrame.height * 0.9)
        let destination = CGRect(x: frame.minX, y: frame.minY, width: width, height: height)
        let clamped = CapturePanelPlacement.clamped(destination, to: visibleFrame)
        if clamped != frame { panel.setFrame(clamped, display: true) }
    }

    func windowWillClose(_ notification: Notification) {
        panel = nil
        onClose?()
    }

    private final class PreviewPanel: NSPanel {
        override var canBecomeKey: Bool { true }
        override var canBecomeMain: Bool { false }

        override func keyDown(with event: NSEvent) {
            if event.keyCode == 53 || event.keyCode == 49 {
                close()
            } else {
                super.keyDown(with: event)
            }
        }
    }
}

private struct LargeCapturePreview: View {
    let image: CGImage
    @State private var fitWidth = false

    var body: some View {
        VStack(spacing: 0) {
            Toggle(L10n.t("适应宽度", "Fit Width"), isOn: $fitWidth)
                .toggleStyle(.checkbox)
                .frame(maxWidth: .infinity, alignment: .trailing)
                .padding(10)
                .airGlassBar()
            Divider()
            if fitWidth {
                ScrollView {
                    preview.scaledToFit().frame(maxWidth: .infinity)
                }
            } else {
                preview.scaledToFit().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(minWidth: 320, minHeight: 240)
        .airWorkspace()
    }

    private var preview: Image {
        Image(decorative: image, scale: 1).resizable()
    }
}

private struct LargeVideoPreview: View {
    @State private var player: AVPlayer

    init(url: URL) {
        _player = State(initialValue: AVPlayer(url: url))
    }

    var body: some View {
        VideoPlayer(player: player)
            .frame(minWidth: 420, minHeight: 280)
            .onAppear { player.play() }
            .onDisappear { player.pause() }
    }
}
