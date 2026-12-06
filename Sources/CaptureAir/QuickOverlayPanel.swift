import AppKit
import CaptureAirCore
import SwiftUI

@MainActor
final class QuickOverlayController {
    private var panel: NSPanel?
    private var dismissTask: Task<Void, Never>?
    private var isHovering = false

    func present(
        image: CGImage,
        fileURL: URL,
        subtitle: String,
        onEdit: @escaping () -> Void,
        onPin: @escaping () -> Void,
        onStash: @escaping () -> Void,
        onOCR: @escaping () -> Void
    ) {
        dismissTask?.cancel()
        let screen = NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main
        let visible = screen?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1280, height: 800)
        let cardSize = CGSize(width: 280, height: 196)
        let rect = CGRect(
            x: visible.maxX - cardSize.width - 18,
            y: visible.minY + 18,
            width: cardSize.width,
            height: cardSize.height
        )

        let p = panel ?? {
            let created = NSPanel(
                contentRect: rect,
                styleMask: [.borderless, .nonactivatingPanel],
                backing: .buffered, defer: false
            )
            created.backgroundColor = .clear
            created.isOpaque = false
            created.hasShadow = true
            created.level = .floating
            created.isReleasedWhenClosed = false
            created.hidesOnDeactivate = false
            created.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
            panel = created
            return created
        }()

        let view = QuickOverlayCardView(
            image: image,
            fileURL: fileURL,
            subtitle: subtitle,
            onHoverChanged: { [weak self] hovering in
                self?.isHovering = hovering
                if !hovering { self?.scheduleDismiss() } else { self?.dismissTask?.cancel() }
            },
            onEdit: { [weak self] in self?.dismiss(); onEdit() },
            onPin: { [weak self] in self?.dismiss(); onPin() },
            onStash: { [weak self] in onStash(); self?.dismiss() },
            onOCR: { [weak self] in self?.dismiss(); onOCR() },
            onClose: { [weak self] in self?.dismiss() }
        )
        let host = NSHostingView(rootView: view)
        host.sizingOptions = []
        p.contentView = host
        p.setFrame(rect, display: true)
        p.orderFrontRegardless()
        scheduleDismiss()
    }

    func dismiss() {
        dismissTask?.cancel()
        dismissTask = nil
        panel?.orderOut(nil)
    }

    private func scheduleDismiss() {
        dismissTask?.cancel()
        dismissTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(5.5))
            guard let self, !Task.isCancelled, !self.isHovering else { return }
            self.dismiss()
        }
    }
}

private struct QuickOverlayCardView: View {
    let image: CGImage
    let fileURL: URL
    let subtitle: String
    let onHoverChanged: (Bool) -> Void
    let onEdit: () -> Void
    let onPin: () -> Void
    let onStash: () -> Void
    let onOCR: () -> Void
    let onClose: () -> Void

    @State private var hovered = false

    var body: some View {
        AirFloatingChrome(cornerRadius: 15, padding: 10) {
            VStack(spacing: 8) {
                ZStack(alignment: .topTrailing) {
                    ZStack(alignment: .bottomLeading) {
                        DraggableThumbnailView(image: image, fileURL: fileURL)
                            .frame(height: 118)
                            .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 9, style: .continuous)
                                    .strokeBorder(hovered ? AirTheme.glacialBlue.opacity(0.65) : Color.primary.opacity(0.12), lineWidth: 1)
                            )

                        if hovered {
                            Label("拖出发送", systemImage: "arrow.up.forward.app")
                                .font(.system(size: 10.5, weight: .semibold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 3)
                                .background(Color.black.opacity(0.62), in: Capsule())
                                .padding(6)
                                .allowsHitTesting(false)
                                .transition(.opacity)
                        }
                    }

                    Button(action: onClose) {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 17))
                            .symbolRenderingMode(.palette)
                            .foregroundStyle(.white, .black.opacity(0.55))
                    }
                    .buttonStyle(AirPressButtonStyle())
                    .padding(6)
                    .help("关闭")
                }

                HStack(spacing: 4) {
                    Text(subtitle)
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Spacer()
                    AirIconButton(icon: "slider.horizontal.3", title: "编辑", size: CGSize(width: 26, height: 26), action: onEdit)
                    AirIconButton(icon: "pin", title: "置顶", size: CGSize(width: 26, height: 26), action: onPin)
                    AirIconButton(icon: "tray.and.arrow.down", title: "收纳到晾衣架", size: CGSize(width: 26, height: 26), action: onStash)
                    AirIconButton(icon: "text.viewfinder", title: "识别文字", size: CGSize(width: 26, height: 26), action: onOCR)
                }
            }
        }
        .frame(width: 280, height: 196)
        .onHover { flag in
            withAnimation(AirTheme.gentleEase) { hovered = flag }
            onHoverChanged(flag)
        }
    }
}

/// AppKit NSDraggingSource thumbnail enabling direct file drag into browsers, IM, Finder, or Terminal.
private struct DraggableThumbnailView: NSViewRepresentable {
    let image: CGImage
    let fileURL: URL

    func makeNSView(context: Context) -> DraggableImageNSView {
        DraggableImageNSView(image: image, fileURL: fileURL)
    }

    func updateNSView(_ nsView: DraggableImageNSView, context: Context) {
        nsView.update(image: image, fileURL: fileURL)
    }
}

@MainActor
private final class DraggableImageNSView: NSView, NSDraggingSource {
    private var cgImage: CGImage
    private var fileURL: URL
    private var dragStart: CGPoint?

    init(image: CGImage, fileURL: URL) {
        self.cgImage = image
        self.fileURL = fileURL
        super.init(frame: .zero)
        toolTip = "拖动缩略图可直接发送到浏览器、聊天软件或终端"
    }

    required init?(coder: NSCoder) { nil }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    func update(image: CGImage, fileURL: URL) {
        self.cgImage = image
        self.fileURL = fileURL
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.black.withAlphaComponent(0.14).setFill()
        bounds.fill()
        let imgW = CGFloat(cgImage.width)
        let imgH = CGFloat(cgImage.height)
        let fit = min(bounds.width / max(1, imgW), bounds.height / max(1, imgH))
        let drawW = imgW * fit
        let drawH = imgH * fit
        let rect = CGRect(x: bounds.midX - drawW / 2, y: bounds.midY - drawH / 2, width: drawW, height: drawH)
        NSImage(cgImage: cgImage, size: rect.size).draw(in: rect)
    }

    override func mouseDown(with event: NSEvent) {
        dragStart = convert(event.locationInWindow, from: nil)
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start = dragStart else { return }
        let current = convert(event.locationInWindow, from: nil)
        guard hypot(current.x - start.x, current.y - start.y) >= 4 else { return }
        dragStart = nil

        let draggingItem = NSDraggingItem(pasteboardWriter: fileURL as NSURL)
        let preview = NSImage(cgImage: cgImage, size: bounds.size)
        draggingItem.setDraggingFrame(bounds, contents: preview)
        beginDraggingSession(with: [draggingItem], event: event, source: self)
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        .copy
    }
}
