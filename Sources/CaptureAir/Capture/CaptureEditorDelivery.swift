import AppKit
import CaptureAirCore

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
    private var diffBaseline: DiffBaseline?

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

    func openEditor(document: ImageDocument, title: String = L10n.t("拾屏 · 图片编辑器", "Capture Air · Image Editor"), sourceAssetID: UUID? = nil) {
        var trackedKitAssetID = sourceAssetID
        var lastPersistedVersion = -1
        weak var editorModelRef: ImageEditorModel?

        let persistEditedOutput: (CGImage) -> Void = { [weak self] img in
            guard let self else { return }
            let latestDoc = editorModelRef?.document ?? document
            let shouldRecordKit = self.archive.activeKit != nil
            let shouldRecordEditableHistory = self.preferences.historyEnabled
                && (latestDoc.hasNonDestructiveEdits || latestDoc.state.cropRect != document.state.cropRect)
                && latestDoc.version != lastPersistedVersion
            guard shouldRecordKit || shouldRecordEditableHistory else { return }
            let result = self.archive.recordCaptureAsset(
                img,
                kind: .screenshot,
                appName: latestDoc.sourceAppName,
                replacingKitAssetID: trackedKitAssetID,
                editableDocument: latestDoc
            )
            if let newID = result.asset?.id {
                trackedKitAssetID = newID
                lastPersistedVersion = latestDoc.version
            }
        }
        let model = ImageEditorModel(
            document: document,
            defaultScale: preferences.copyScale,
            onCopyImage: { [weak self] img in
                try? self?.pasteboard.copyImageToClipboard(img)
                persistEditedOutput(img)
            },
            onPinImage: { [weak self] img, scale in
                self?.pins.addPin(image: img, scale: scale, near: NSEvent.mouseLocation)
            },
            onQuickSave: { [weak self] img, format, appName in
                let url = self?.quickSaveImage(img, format: format, appName: appName)
                if url != nil { persistEditedOutput(img) }
                return url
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
            onDidExportImage: { img in
                persistEditedOutput(img)
            }
        )
        editorModelRef = model
        editorManager.open(model: model, title: title)
    }

    @discardableResult
    func quickSaveImage(_ image: CGImage, format: ExportFormat, appName: String?) -> URL? {
        guard let data = try? ImageDocument.encode(image, format: format) else { return nil }
        return try? ScreenshotOutput.save(
            data, in: preferences.quickSaveDirectoryURL,
            baseName: ImageDocument.formatFilename(template: preferences.filenameTemplate, appName: appName),
            extension: format.fileExtension
        )
    }
}
