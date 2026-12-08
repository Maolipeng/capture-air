import AppKit
import CaptureAirCore
import SwiftUI

@MainActor
final class LibraryWindowController {
    private var window: NSWindow?
    let viewModel: LibraryViewModel

    var isVisible: Bool { window?.isVisible == true }

    init(viewModel: LibraryViewModel) {
        self.viewModel = viewModel
    }

    /// Refreshes the Library UI only when its window is actually on screen; otherwise defers until `present`.
    func reloadIfVisible() {
        guard isVisible else { return }
        viewModel.reloadAll()
    }

    func present(tab: LibraryTab? = nil) {
        if let tab { viewModel.activeTab = tab }
        viewModel.reloadAll()
        if window == nil {
            let win = NSWindow(contentViewController: NSHostingController(rootView: LibraryRootView(vm: viewModel)))
            win.title = "\(L10n.appName) · \(L10n.t("资料库", "Library"))"
            win.styleMask = [.titled, .closable, .resizable, .miniaturizable]
            win.isReleasedWhenClosed = false
            win.setContentSize(NSSize(width: 1040, height: 680))
            AirTheme.styleWindow(win, unifiedToolbar: true, level: AirTheme.WindowPriority.workspace)
            win.center()
            window = win
        }
        if let window {
            AirTheme.presentWindow(window, level: AirTheme.WindowPriority.workspace)
        }
    }
}
