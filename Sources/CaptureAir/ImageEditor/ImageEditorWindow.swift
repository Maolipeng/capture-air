import AppKit
import CaptureAirCore
import SwiftUI

@MainActor
final class ImageEditorWindowManager: NSObject, NSWindowDelegate {
    private var windows: [UUID: NSWindow] = [:]

    func open(model: ImageEditorModel, title: String = L10n.t("\(L10n.appName) · 图片编辑器", "\(L10n.appName) · Image Editor")) {
        let id = model.document.id
        let view = ImageEditorView(model: model)
        let win = NSWindow(contentViewController: NSHostingController(rootView: view))
        win.title = title
        win.styleMask = [.titled, .closable, .resizable, .miniaturizable]
        win.isReleasedWhenClosed = false
        win.acceptsMouseMovedEvents = true
        win.setContentSize(NSSize(width: 1160, height: 760))
        AirTheme.styleWindow(win, unifiedToolbar: true, level: AirTheme.WindowPriority.workspace)
        win.center()
        win.delegate = self
        windows[id] = win
        AirTheme.presentWindow(win, level: AirTheme.WindowPriority.workspace)
    }

    func close(documentID: UUID) {
        guard let win = windows.removeValue(forKey: documentID) else { return }
        win.orderOut(nil)
        win.close()
    }

    func windowWillClose(_ notification: Notification) {
        guard let win = notification.object as? NSWindow,
              let key = windows.first(where: { $0.value === win })?.key else { return }
        windows.removeValue(forKey: key)
    }
}
