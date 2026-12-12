import AppKit
import CaptureAirCore
import EvidenceCore
import SwiftUI

@MainActor
final class CaptureEditorDelivery {
    private let preferences: AppPreferences
    private let archive: CaptureAssetArchive
    private let pasteboard: CapturePasteboard
    private let pins: PinManager
    private let ocrPanel: OCRPanelController
    private let aiPanel: AIPanelController
    private let superActions: SuperActionsWindowController
    private let editorManager = ImageEditorWindowManager()
    private var draftsWindow: NSWindow?
    private var diffBaseline: DiffBaseline?
    var onPresentQuickOverlay: ((_ image: CGImage, _ document: ImageDocument, _ savedURL: URL?, _ asset: LibraryAsset?, _ kitItem: ProjectKitItem?, _ subtitle: String) -> Void)?
    var onArchiveEvidenceImage: ((_ image: CGImage, _ title: String, _ source: EvidenceSourceKind, _ sourceApp: String?, _ capturedAt: Date?) -> Void)?

    init(
        preferences: AppPreferences, archive: CaptureAssetArchive, pasteboard: CapturePasteboard,
        pins: PinManager, ocrPanel: OCRPanelController, aiPanel: AIPanelController,
        superActions: SuperActionsWindowController
    ) {
        self.preferences = preferences
        self.archive = archive
        self.pasteboard = pasteboard
        self.pins = pins
        self.ocrPanel = ocrPanel
        self.aiPanel = aiPanel
        self.superActions = superActions
    }

    func openEditor(document: ImageDocument, title: String = L10n.t("拾屏 · 图片编辑器", "Capture Air · Image Editor"),
                    sourceAssetID: UUID? = nil, recoveringDraft: Bool = false) {
        guard !editorManager.focus(documentID: document.id) else { return }
        if !recoveringDraft, let saved = try? editorManager.drafts.load(document.id) {
            openEditor(document: saved.document, title: saved.entry.title,
                       sourceAssetID: saved.entry.sourceAssetID, recoveringDraft: true)
            return
        }
        var trackedKitAssetID = sourceAssetID
        var lastPersistedVersion = -1
        weak var editorModelRef: ImageEditorModel?

        let persistEditedOutput: (CGImage, ImageDocument) -> (asset: LibraryAsset?, kitItem: ProjectKitItem?) = { [weak self] img, snapshot in
            guard let self, snapshot.version >= lastPersistedVersion else { return (nil, nil) }
            let shouldRecordKit = self.archive.activeKit != nil
            let shouldRecordEditableHistory = self.preferences.historyEnabled
                && (recoveringDraft || snapshot.hasNonDestructiveEdits || snapshot.state.cropRect != document.state.cropRect || snapshot.hasPixelMutation)
                && snapshot.version != lastPersistedVersion
            guard shouldRecordKit || shouldRecordEditableHistory else { return (nil, nil) }
            let result = self.archive.recordCaptureAsset(
                img,
                kind: .screenshot,
                appName: snapshot.sourceAppName,
                replacingKitAssetID: trackedKitAssetID,
                editableDocument: snapshot
            )
            if let newID = result.asset?.id {
                trackedKitAssetID = newID
                lastPersistedVersion = snapshot.version
            }
            return (result.asset, result.kitItem)
        }
        let model = ImageEditorModel(
            document: document,
            defaultScale: preferences.copyScale,
            defaultFormat: preferences.saveFormat,
            onCopyImage: { [pasteboard] img in
                try pasteboard.copyImageToClipboard(img)
            },
            onPinImage: { [weak self] img, scale in
                self?.pins.addPin(image: img, scale: scale, near: NSEvent.mouseLocation)
            },
            onQuickSave: { [weak self] img, format, quality, baseName in
                self?.quickSaveImage(img, format: format, appName: nil, jpegQuality: quality, baseName: baseName)
            },
            onRecognize: { [weak self] img in
                self?.ocrPanel.presentForImage(img)
            },
            onSendToAI: { [weak self] img in
                self?.aiPanel.present(image: img)
            },
            onOpenSuperActions: { [weak self] doc in
                self?.superActions.present(with: doc)
            },
            onSetBaseline: { [weak self] baseline in
                self?.diffBaseline = baseline
            },
            getBaseline: { [weak self] in
                self?.diffBaseline
            },
            resolveToolColor: { [weak self] tool in
                self?.preferences.preferredColor(for: tool) ?? tool.defaultColor
            },
            onToolColorChanged: { [weak self] tool, color in
                self?.preferences.setPreferredColor(color, for: tool)
            },
            onArchiveEvidence: { [weak self] image, source, appName, capturedAt in
                guard let self else { return }
                let title = ImageDocument.formatFilename(template: self.preferences.filenameTemplate, appName: appName)
                self.onArchiveEvidenceImage?(image, title, source, appName, capturedAt)
            },
            exportFilenameTemplate: { [preferences] in preferences.filenameTemplate },
            quickSaveDirectory: { [preferences] in preferences.quickSaveDirectoryURL },
            onDidExportImage: { [weak self] img, action, snapshot in
                guard let self else { return }
                let persisted = persistEditedOutput(img, snapshot)
                self.editorManager.markDelivered(snapshot, sourceAssetID: trackedKitAssetID)
                guard self.preferences.closeEditorAfterCopyOrSave, editorModelRef?.document.version == snapshot.version else { return }
                let savedURL: URL?
                let subtitle: String
                switch action {
                case .copy:
                    savedURL = nil
                    subtitle = L10n.t("已复制", "Copied")
                case .save(let url):
                    savedURL = url
                    subtitle = L10n.t("已保存", "Saved")
                case .markdownReference:
                    return
                }
                self.editorManager.close(documentID: document.id)
                self.onPresentQuickOverlay?(img, snapshot, savedURL, persisted.asset, persisted.kitItem, subtitle)
            }
        )
        editorModelRef = model
        editorManager.open(model: model, title: title, preferences: preferences,
                           sourceAssetID: sourceAssetID, recoveredDraft: recoveringDraft)
    }

    func showDrafts() {
        let view = ImageEditorDraftsView(store: editorManager.drafts, open: { [weak self] entry in
            guard let self else { return }
            if !editorManager.focus(documentID: entry.id) {
                let saved = try editorManager.drafts.load(entry.id)
                openEditor(document: saved.document, title: entry.title, sourceAssetID: entry.sourceAssetID, recoveringDraft: true)
            }
            draftsWindow?.orderOut(nil)
        }, discard: { [weak self] id in
            try self?.editorManager.discardDraft(id)
        })
        let host = NSHostingController(rootView: view)
        if let win = draftsWindow {
            win.contentViewController = host
            AirTheme.presentWindow(win)
            return
        }
        let win = NSWindow(contentViewController: host)
        win.title = L10n.t("拾屏 · 编辑草稿", "Capture Air · Editor Drafts")
        win.styleMask = [.titled, .closable, .resizable]
        win.isReleasedWhenClosed = false
        win.setContentSize(NSSize(width: 560, height: 420))
        AirTheme.styleWindow(win, unifiedToolbar: true)
        win.center()
        draftsWindow = win
        AirTheme.presentWindow(win)
    }

    func saveOpenDrafts() {
        editorManager.saveOpenDrafts()
    }

    @discardableResult
    func quickSaveImage(_ image: CGImage, format: ExportFormat, appName: String?,
                        jpegQuality: CGFloat = 0.88, baseName: String? = nil) -> URL? {
        guard let data = try? ImageDocument.encode(image, format: format, jpegQuality: jpegQuality) else { return nil }
        return try? ScreenshotOutput.save(
            data, in: preferences.quickSaveDirectoryURL,
            baseName: baseName ?? ImageDocument.formatFilename(template: preferences.filenameTemplate, appName: appName),
            extension: format.fileExtension
        )
    }
}
