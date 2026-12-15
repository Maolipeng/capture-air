import AppKit
import CaptureAirCore
import Observation

@MainActor
@Observable
final class ScrollingCaptureWorkflow {
    @ObservationIgnored private var scrolling: ScrollingCapture?
    private(set) var isActive = false

    var hasFrames: Bool { (scrolling?.state.progress.frames ?? 0) > 0 }

    func start(
        in session: CaptureSession, entry: CaptureSession.DisplayEntry, region: CGRect,
        onFinish: @escaping () -> Void, onCancel: @escaping () -> Void
    ) {
        guard scrolling == nil else { return }
        let snapshot = entry.snapshot
        let screenFrame = snapshot.screenFrame
        let aligned = CaptureRegion(region, snapshot: snapshot)
        let visible = NSScreen.screens.first(where: { $0.frame == screenFrame })?.visibleFrame ?? screenFrame
        do {
            let capture = try ScrollingCapture(
                displayID: snapshot.displayID,
                scaleFactor: snapshot.scaleFactor,
                region: aligned.rect,
                screenFrame: screenFrame,
                visibleFrame: visible,
                pixelSize: aligned.pixelSize,
                onFinish: onFinish,
                onCancel: onCancel
            )
            scrolling = capture
            isActive = true
            session.orderOutAll()
            if NSApp.isActive { session.previousApp?.activate() }
            Task { @MainActor [weak self, weak session] in
                guard self?.scrolling === capture, session != nil else { return }
                do {
                    try await capture.start()
                } catch {
                    guard let self, let session, self.scrolling === capture else { return }
                    capture.cancel()
                    self.scrolling = nil
                    self.isActive = false
                    entry.canvas.show(L10n.t("无法开始长截图。\(error.localizedDescription)", "Couldn't start scrolling capture. \(error.localizedDescription)"))
                    session.present()
                }
            }
        } catch {
            entry.canvas.show(L10n.t("无法准备长截图。\(error.localizedDescription)", "Couldn't prepare scrolling capture. \(error.localizedDescription)"))
        }
    }

    func complete(onImage: @escaping (CGImage, CGFloat, Bool) -> Void) {
        guard let active = scrolling, !active.state.isFinishing else { return }
        Task { @MainActor [weak self] in
            guard let self, scrolling === active else { return }
            do {
                let output = try await active.result()
                guard scrolling === active else { return }
                scrolling = nil
                isActive = false
                onImage(output.image, active.scaleFactor, output.didSuppressStationaryOverlays)
            } catch {
                // Progress panel retains accepted segments so the user can retry or undo.
            }
        }
    }

    func cancel() {
        scrolling?.cancel()
        scrolling = nil
        isActive = false
    }
}
