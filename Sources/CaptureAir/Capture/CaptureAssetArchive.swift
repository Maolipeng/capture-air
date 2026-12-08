import AppKit
import CaptureAirCore

@MainActor
final class CaptureAssetArchive {
    let libraryStore: LibraryStore?
    private let preferences: AppPreferences
    private let feedback: CaptureFeedback
    private let currentKit: () -> ProjectKit?
    private let onKitChanged: () -> Void
    let onArchiveChanged: () -> Void

    init(
        store: LibraryStore?, preferences: AppPreferences, feedback: CaptureFeedback,
        currentKit: @escaping () -> ProjectKit?, onKitChanged: @escaping () -> Void,
        onArchiveChanged: @escaping () -> Void
    ) {
        libraryStore = store
        self.preferences = preferences
        self.feedback = feedback
        self.currentKit = currentKit
        self.onKitChanged = onKitChanged
        self.onArchiveChanged = onArchiveChanged
    }

    var activeKit: ProjectKit? { currentKit() }

    func saveStudioRecording(
        sourceURL: URL, width: Int, height: Int, duration: Double, thumbnail: CGImage?,
        sourceApp: String?, replacingKitAssetID: UUID?
    ) -> UUID? {
        guard let store = libraryStore else { return nil }
        defer { onArchiveChanged() }
        let title = ImageDocument.formatFilename(
            template: L10n.t("拾屏录屏-{date}-{time}", "CaptureAir-Rec-{date}-{time}"), appName: sourceApp
        )
        guard let asset = try? store.recordVideoAsset(
            sourceURL: sourceURL, title: title, width: width, height: height,
            durationSeconds: duration, sourceApp: sourceApp, thumbnailImage: thumbnail
        ), let kit = activeKit else { return nil }
        _ = try? store.addAssetToProjectKit(kitID: kit.id, assetID: asset.id, replacingAssetID: replacingKitAssetID)
        onKitChanged()
        return asset.id
    }

    func didArchive(in kit: ProjectKit?) {
        if kit != nil { onKitChanged() }
        onArchiveChanged()
    }

    func recordCaptureAsset(
        _ image: CGImage,
        kind: AssetKind,
        appName: String?,
        replacingKitAssetID: UUID? = nil,
        editableDocument: ImageDocument? = nil
    ) -> (asset: LibraryAsset?, kitItem: ProjectKitItem?) {
        guard (preferences.historyEnabled || activeKit != nil), let store = libraryStore else {
            return (nil, nil)
        }
        let title = ImageDocument.formatFilename(template: preferences.filenameTemplate, appName: appName)
        let kit = activeKit
        guard let result = try? ScreenshotOutput.archive(
            image, kind: kind, title: title, appName: appName, document: editableDocument,
            store: store, kitID: kit?.id, replacingKitAssetID: replacingKitAssetID
        ) else {
            return (nil, nil)
        }
        didArchive(in: kit)
        return (result.asset, result.kitItem)
    }

    func autoCollectRecordedMediaIntoActiveKit(_ media: RecordedMedia) -> UUID? {
        guard let kit = activeKit, let store = libraryStore else { return nil }
        switch media.payload {
        case .mp4(let url, let duration, let width, let height, _, _):
            let title = ImageDocument.formatFilename(template: L10n.t("拾屏录屏-{date}-{time}", "CaptureAir-Rec-{date}-{time}"), appName: media.sourceAppName)
            guard let asset = try? store.recordVideoAsset(
                sourceURL: url, title: title, width: width, height: height,
                durationSeconds: duration, sourceApp: media.sourceAppName, thumbnailImage: media.thumbnail
            ) else { return nil }
            _ = try? store.addAssetToProjectKit(kitID: kit.id, assetID: asset.id)
            onKitChanged()
            onArchiveChanged()
            feedback.showToast(L10n.t("录屏已自动归入「\(kit.name)」", "Recording added to \"\(kit.name)\""))
            return asset.id

        case .gif(let frames, let width, let height):
            guard !frames.isEmpty else { return nil }
            let kitID = kit.id
            let kitName = kit.name
            let appName = media.sourceAppName
            let thumb = media.thumbnail
            let title = ImageDocument.formatFilename(template: L10n.t("拾屏动图-{date}-{time}", "CaptureAir-GIF-{date}-{time}"), appName: appName)
            Task.detached(priority: .utility) { [weak self] in
                let tmp = FileManager.default.temporaryDirectory.appending(path: "capture-air-kit-\(UUID().uuidString).gif")
                defer { try? FileManager.default.removeItem(at: tmp) }
                do {
                    try MediaExporter.exportGIF(frames: frames, maxLongEdge: 960, loopCount: 0, to: tmp)
                    let asset = try store.recordVideoAsset(
                        sourceURL: tmp, title: title, width: width, height: height,
                        durationSeconds: Double(frames.count) / 10.0, sourceApp: appName, thumbnailImage: thumb
                    )
                    try store.addAssetToProjectKit(kitID: kitID, assetID: asset.id)
                } catch { return }
                await MainActor.run { [weak self] in
                    self?.onKitChanged()
                    self?.onArchiveChanged()
                    self?.feedback.showToast(L10n.t("GIF 已自动归入「\(kitName)」", "GIF added to \"\(kitName)\""))
                }
            }
            return nil
        }
    }
}
