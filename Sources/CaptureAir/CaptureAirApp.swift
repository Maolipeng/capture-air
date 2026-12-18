import AppKit
import CaptureAirCore
import SwiftUI

@MainActor
final class CaptureAirDelegate: NSObject, NSApplicationDelegate {
    let controller = CaptureController()

    func applicationDidFinishLaunching(_ notification: Notification) {
        controller.desktopIcons.restoreIfLeftHiddenFromPreviousRun()
        controller.preferences.applyAppearance()
        installStandardEditMenu()
        controller.shortcuts.start { [weak controller] in controller?.handleShortcut($0) }
        controller.showOnboardingIfNeeded()
    }

    func applicationWillTerminate(_ notification: Notification) {
        controller.desktopIcons.restoreImmediatelyOnTerminate()
        controller.shortcuts.stop()
        controller.flushScreenshotArchive()
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        AirTheme.finishWindowPresentation()
    }

    func applicationDidChangeScreenParameters(_ notification: Notification) {
        controller.handleScreenChange()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !controller.isCapturing { controller.showSettings() }
        return false
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    /// Installs a minimal Edit menu so ⌘C/⌘V/⌘X/⌘A/⌘Z work inside text fields and save panels in an LSUIElement app.
    private func installStandardEditMenu() {
        let mainMenu = NSApp.mainMenu ?? NSMenu()
        let editMenuItem = NSMenuItem()
        let editMenu = NSMenu(title: L10n.t("编辑", "Edit"))
        editMenu.addItem(withTitle: L10n.t("撤销", "Undo"), action: Selector(("undo:")), keyEquivalent: "z")
        editMenu.addItem(withTitle: L10n.t("重做", "Redo"), action: Selector(("redo:")), keyEquivalent: "Z")
        editMenu.addItem(.separator())
        editMenu.addItem(withTitle: L10n.t("剪切", "Cut"), action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: L10n.t("拷贝", "Copy"), action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: L10n.t("粘贴", "Paste"), action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: L10n.t("全选", "Select All"), action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editMenuItem.submenu = editMenu
        mainMenu.addItem(editMenuItem)
        NSApp.mainMenu = mainMenu
    }
}

@main
struct CaptureAirApp: App {
    @NSApplicationDelegateAdaptor(CaptureAirDelegate.self) private var delegate

    var body: some Scene {
        let symbol = delegate.controller.recording.isActive ? "record.circle.fill"
            : delegate.controller.isScrolling ? "scroll"
            : delegate.controller.isWhiteboardActive ? "scribble.variable"
            : delegate.controller.isMirrorActive ? "rectangle.on.rectangle" : "viewfinder"
        MenuBarExtra {
            CaptureMenu(controller: delegate.controller)
        } label: {
            Image(nsImage: MenuBarIconCache.fixedTemplateIcon(symbolName: symbol))
                .accessibilityLabel(AppEdition.appName)
        }
    }
}

/// Renders SF Symbols into a constant 20×18 pt template NSImage so macOS's
/// NSStatusItem never changes width and shifts neighboring menu bar icons.
@MainActor
private enum MenuBarIconCache {
    private static var cache: [String: NSImage] = [:]

    static func fixedTemplateIcon(symbolName: String) -> NSImage {
        if let cached = cache[symbolName] { return cached }
        let canvas = NSSize(width: 20, height: 18)
        let config = NSImage.SymbolConfiguration(pointSize: 13.5, weight: .medium)
        let symbolImage = NSImage(systemSymbolName: symbolName, accessibilityDescription: L10n.appName)?
            .withSymbolConfiguration(config)

        let image = NSImage(size: canvas, flipped: false) { rect in
            guard let symbolImage else { return false }
            let src = symbolImage.size
            let scale = min((rect.width - 2) / max(src.width, 1), (rect.height - 2) / max(src.height, 1), 1.0)
            let drawSize = NSSize(width: src.width * scale, height: src.height * scale)
            let origin = NSPoint(
                x: ((rect.width - drawSize.width) / 2).rounded(),
                y: ((rect.height - drawSize.height) / 2).rounded()
            )
            symbolImage.draw(in: NSRect(origin: origin, size: drawSize))
            return true
        }
        image.isTemplate = true
        cache[symbolName] = image
        return image
    }
}
