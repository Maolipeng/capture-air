import AppKit
import CaptureAirCore

@MainActor
final class CaptureLibraryPanels {
    private let window: LibraryWindowController
    private let floating: ClipboardFloatingController
    private let monitor: ClipboardMonitor
    private let preferences: AppPreferences

    init(
        store: LibraryStore, monitor: ClipboardMonitor, preferences: AppPreferences,
        pasteboard: CapturePasteboard, editor: CaptureEditorDelivery, pins: PinManager,
        ocrPanel: OCRPanelController, feedback: CaptureFeedback,
        onActiveProjectKitChanged: @escaping (UUID?) -> Void, onProjectKitsMutated: @escaping () -> Void
    ) {
        self.monitor = monitor
        self.preferences = preferences

        let viewModel = LibraryViewModel(store: store, preferences: preferences, clipboardMonitor: monitor)
        let window = LibraryWindowController(viewModel: viewModel)
        let floating = ClipboardFloatingController(store: store, preferences: preferences, monitor: monitor)
        self.window = window
        self.floating = floating

        let copyImage: (CGImage) -> Void = { try? pasteboard.copyImageToClipboard($0) }
        let copyText: (String) -> Void = { [weak feedback] text in
            do {
                try pasteboard.copyTextToClipboard(text)
            } catch {
                feedback?.showToast(error.localizedDescription)
            }
        }
        let openImage: (CGImage, CGFloat, String?) -> Void = { [weak editor] image, scale, appName in
            editor?.openEditor(document: ImageDocument(sourceImage: image, sourceScale: scale, sourceAppName: appName))
        }
        let pin: (CGImage, CGFloat) -> Void = { [weak pins] image, scale in
            pins?.addPin(image: image, scale: scale, near: NSEvent.mouseLocation)
        }

        viewModel.onCopyImage = copyImage
        viewModel.onCopyText = copyText
        viewModel.onOpenEditor = openImage
        viewModel.onPinImage = pin
        viewModel.onOpenEditableDocument = { [weak editor] doc, assetID in
            editor?.openEditor(document: doc, title: L10n.t("拾屏 · 复改标注", "Capture Air · Re-edit Annotations"), sourceAssetID: assetID)
        }
        viewModel.onRecognizeImage = { [weak ocrPanel, weak window] image, assetID in
            ocrPanel?.presentForImage(image) { text in
                if let assetID {
                    try? store.updateAssetOCR(id: assetID, text: text)
                    window?.reloadIfVisible()
                }
            }
        }
        viewModel.onSaveCollage = { [weak window, weak feedback] image in
            _ = try? store.recordImageAsset(
                image: image, kind: .collage, title: L10n.t("多图对比拼图", "Comparison Collage"), sourceApp: L10n.appName
            )
            window?.reloadIfVisible()
            feedback?.showToast(L10n.t("已生成并复制多图拼图", "Collage created and copied"))
        }
        viewModel.onOpenFloatingClipboard = { [weak floating] in floating?.toggle() }
        viewModel.onActiveProjectKitChanged = onActiveProjectKitChanged
        viewModel.onProjectKitsMutated = onProjectKitsMutated

        floating.model.onCopyImage = copyImage
        floating.model.onCopyText = pasteboard.copyTextToClipboard
        floating.model.onOpenEditor = openImage
        floating.model.onPinImage = pin
        floating.model.onRecognizeImage = { [weak ocrPanel] in ocrPanel?.presentForImage($0) }
        floating.model.onStashNote = { [weak window] title, text in
            _ = try? store.stashNote(title: title, text: text)
            window?.reloadIfVisible()
        }
        floating.model.onDataChanged = { [weak window] in window?.reloadIfVisible() }

        monitor.onUpdated = { [weak window, weak floating] in
            window?.reloadIfVisible()
            floating?.reloadIfVisible()
        }
        syncMonitoring()
    }

    func open(tab: LibraryTab?) { window.present(tab: tab) }
    func reloadLibraryIfVisible() { window.reloadIfVisible() }
    func toggleFloatingClipboard() { floating.toggle() }

    func syncMonitoring() {
        monitor.skipSensitiveTypes = preferences.skipSensitiveClipboard
        monitor.setEnabled(preferences.clipboardHistoryEnabled)
    }
}
