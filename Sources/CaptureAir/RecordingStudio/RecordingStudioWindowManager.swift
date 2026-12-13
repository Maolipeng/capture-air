import AppKit
import CaptureAirCore
import SwiftUI

@MainActor
final class RecordingStudioWindowManager: NSObject, NSWindowDelegate {
    private var windows: [UUID: (window: NSWindow, exportJob: ExportJob)] = [:]

    func open(
        media: RecordedMedia,
        onSaveToLibrary: @escaping (URL, Int, Int, Double, CGImage?, String?) -> Void,
        onArchiveEvidence: @escaping (URL, Bool, String?, Date?, Date?) -> Void = { _, _, _, _, _ in }
    ) {
        let id = UUID()
        let win: NSWindow
        let exportJob: ExportJob
        switch media.payload {
        case .mp4(let url, let duration, let width, let height, let markers, let clickEvents):
            let model = MP4StudioModel(
                url: url, duration: duration, width: width, height: height,
                markers: markers, clickEvents: clickEvents,
                sourceAppName: media.sourceAppName, thumbnail: media.thumbnail,
                isPartialRecovery: media.isPartialRecovery,
                capturedAt: media.capturedAt,
                captureEndedAt: media.captureEndedAt,
                onSaveToLibrary: onSaveToLibrary,
                onArchiveEvidence: onArchiveEvidence
            )
            win = NSWindow(contentViewController: NSHostingController(rootView: MP4StudioView(model: model)))
            exportJob = model.exportJob
            win.title = L10n.t("\(L10n.appName) · 录屏交付（\(width) × \(height)）", "\(L10n.appName) · Recording Studio (\(width) × \(height))")
            win.setContentSize(NSSize(width: 1040, height: 700))

        case .gif(let frames, let width, let height):
            let model = GIFStudioModel(frames: frames, width: width, height: height)
            win = NSWindow(contentViewController: NSHostingController(rootView: GIFStudioView(model: model)))
            exportJob = model.exportJob
            win.title = L10n.t("\(L10n.appName) · GIF 导出（\(frames.count) 帧）", "\(L10n.appName) · GIF Studio (\(frames.count) frames)")
            win.setContentSize(NSSize(width: 780, height: 560))
        }

        win.styleMask = [.titled, .closable, .resizable, .miniaturizable]
        win.isReleasedWhenClosed = false
        AirTheme.styleWindow(win, unifiedToolbar: true, level: AirTheme.WindowPriority.workspace)
        win.center()
        win.delegate = self
        windows[id] = (win, exportJob)
        AirTheme.presentWindow(win, level: AirTheme.WindowPriority.workspace)
    }

    func windowWillClose(_ notification: Notification) {
        guard let win = notification.object as? NSWindow,
              let key = windows.first(where: { $0.value.window === win })?.key else { return }
        windows.removeValue(forKey: key)?.exportJob.cancel()
    }
}
