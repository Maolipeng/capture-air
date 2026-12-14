import AppKit
import SwiftUI

@MainActor
final class ResultWindow: NSWindow, NSWindowDelegate {
    private let didClose: (ResultWindow) -> Void

    init<Content: View>(title: String, focused: Bool = true, size: CGSize, content: Content,
                        didClose: @escaping (ResultWindow) -> Void) {
        self.didClose = didClose
        super.init(contentRect: CGRect(origin: .zero, size: size), styleMask: [.titled, .closable, .resizable],
                   backing: .buffered, defer: false)
        self.title = title
        isReleasedWhenClosed = false
        minSize = CGSize(width: 360, height: 240)
        contentView = NSHostingView(rootView: content)
        delegate = self
        center()
        if focused {
            NSApp.activate()
            makeKeyAndOrderFront(nil)
        }
    }

    func windowWillClose(_ notification: Notification) { didClose(self) }
}
