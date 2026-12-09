import AppKit
import CaptureAirCore
import SwiftUI

@MainActor
final class SuperActionsWindowController {
    let viewModel = SuperActionsViewModel()
    private var window: NSWindow?

    func present(with document: ImageDocument? = nil) {
        if let document {
            viewModel.activeDocument = document
            viewModel.stepResults = []
        }
        if window == nil {
            let win = NSWindow(contentViewController: NSHostingController(rootView: SuperActionsView(vm: viewModel)))
            win.title = "\(L10n.appName) · \(L10n.t("超级动作", "Super Actions"))"
            win.styleMask = [.titled, .closable, .resizable, .miniaturizable]
            win.isReleasedWhenClosed = false
            win.setContentSize(NSSize(width: 900, height: 600))
            AirTheme.styleWindow(win, unifiedToolbar: true, level: AirTheme.WindowPriority.workspace)
            win.center()
            window = win
        }
        if let window {
            AirTheme.presentWindow(window, level: AirTheme.WindowPriority.workspace)
        }
    }
}
