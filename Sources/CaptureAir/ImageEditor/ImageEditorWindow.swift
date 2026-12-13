import AppKit
import CaptureAirCore
import SwiftUI

@MainActor
final class ImageEditorWindowManager: NSObject, NSWindowDelegate {
    let drafts: ImageEditorDraftStore
    private var sessions: [UUID: Session] = [:]

    private struct Checkpoint {
        let version: Int
        let state: ImageDocument.State
        let source: CGImage
        let hasPixelMutation: Bool

        init(_ document: ImageDocument) {
            version = document.version
            state = document.state
            source = document.sourceImage
            hasPixelMutation = document.hasPixelMutation
        }
    }

    @MainActor
    private final class Session {
        let window: NSWindow
        let model: ImageEditorModel
        let preferences: AppPreferences?
        let title: String
        var sourceAssetID: UUID?
        var checkpoint: Checkpoint
        var recoveredDraft: Bool
        var autosave: Task<Void, Never>?

        init(window: NSWindow, model: ImageEditorModel, preferences: AppPreferences?, title: String,
             sourceAssetID: UUID?, recoveredDraft: Bool) {
            self.window = window
            self.model = model
            self.preferences = preferences
            self.title = title
            self.sourceAssetID = sourceAssetID
            self.recoveredDraft = recoveredDraft
            checkpoint = Checkpoint(model.document)
        }

        var mayAutosave: Bool { recoveredDraft || preferences?.historyEnabled == true }
        var hasChanges: Bool {
            let current = model.document
            return current.state != checkpoint.state || current.sourceImage !== checkpoint.source
                || current.hasPixelMutation != checkpoint.hasPixelMutation
        }
    }

    init(drafts: ImageEditorDraftStore = ImageEditorDraftStore()) {
        self.drafts = drafts
    }

    @discardableResult
    func focus(documentID: UUID) -> Bool {
        guard let session = sessions[documentID] else { return false }
        AirTheme.presentWindow(session.window, level: AirTheme.WindowPriority.workspace)
        return true
    }

    func open(model: ImageEditorModel, title: String = L10n.t("\(L10n.appName) · 图片编辑器", "\(L10n.appName) · Image Editor"),
              preferences: AppPreferences? = nil, sourceAssetID: UUID? = nil, recoveredDraft: Bool = false) {
        let id = model.document.id
        guard !focus(documentID: id) else { return }
        let view = ImageEditorView(model: model, preferences: preferences, onDocumentChanged: { [weak self] in
            self?.documentChanged(id)
        })
        let win = NSWindow(contentViewController: NSHostingController(rootView: view))
        win.title = title
        win.styleMask = [.titled, .closable, .resizable, .miniaturizable]
        win.isReleasedWhenClosed = false
        win.acceptsMouseMovedEvents = true
        win.setContentSize(NSSize(width: 1160, height: 760))
        AirTheme.styleWindow(win, unifiedToolbar: true, level: AirTheme.WindowPriority.workspace)
        win.center()
        win.delegate = self
        sessions[id] = Session(window: win, model: model, preferences: preferences, title: title,
                               sourceAssetID: sourceAssetID, recoveredDraft: recoveredDraft)
        AirTheme.presentWindow(win, level: AirTheme.WindowPriority.workspace)
    }

    func close(documentID: UUID) {
        guard let session = sessions.removeValue(forKey: documentID) else { return }
        session.autosave?.cancel()
        session.window.orderOut(nil)
        session.window.close()
        drafts.releaseSource(documentID)
    }

    func markDelivered(_ document: ImageDocument, sourceAssetID: UUID?) {
        guard let session = sessions[document.id], document.version >= session.checkpoint.version else { return }
        session.checkpoint = Checkpoint(document)
        session.sourceAssetID = sourceAssetID
        session.recoveredDraft = false
        documentChanged(document.id)
    }

    func discardDraft(_ id: UUID) throws {
        sessions[id]?.autosave?.cancel()
        do {
            try drafts.discard(id)
            close(documentID: id)
        } catch {
            documentChanged(id)
            throw error
        }
    }

    func saveOpenDrafts() {
        for session in sessions.values where session.mayAutosave {
            session.autosave?.cancel()
            if session.hasChanges || (session.recoveredDraft && session.model.document.version != session.checkpoint.version) {
                try? persist(session)
            } else if !session.recoveredDraft {
                try? drafts.discard(session.model.document.id)
            }
        }
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        guard let session = sessions.values.first(where: { $0.window === sender }) else { return true }
        if !session.hasChanges && !session.recoveredDraft {
            session.autosave?.cancel()
            try? drafts.discard(session.model.document.id)
            return true
        }
        if !session.hasChanges && session.model.document.version == session.checkpoint.version { return true }
        if !session.mayAutosave {
            let alert = NSAlert()
            alert.messageText = L10n.t("保留这次编辑的草稿？", "Keep a Draft of These Edits?")
            alert.informativeText = L10n.t("选择保留草稿后，可从菜单栏的「编辑草稿」继续。", "You can resume saved drafts from Editor Drafts in the menu bar.")
            alert.addButton(withTitle: L10n.t("保留草稿", "Keep Draft"))
            alert.addButton(withTitle: L10n.t("取消", "Cancel"))
            alert.addButton(withTitle: L10n.t("丢弃改动", "Discard Changes"))
            switch AirTheme.runAlert(alert) {
            case .alertFirstButtonReturn: break
            case .alertThirdButtonReturn: return true
            default: return false
            }
        }
        session.autosave?.cancel()
        do {
            try persist(session)
            return true
        } catch {
            CaptureFeedback.showAlert(L10n.t("无法保存编辑草稿", "Couldn't Save Editor Draft"), error.localizedDescription)
            return false
        }
    }

    func windowWillClose(_ notification: Notification) {
        guard let win = notification.object as? NSWindow,
              let id = sessions.first(where: { $0.value.window === win })?.key,
              let session = sessions.removeValue(forKey: id) else { return }
        session.model.exportJob.cancel()
        session.autosave?.cancel()
        drafts.releaseSource(id)
    }

    private func persist(_ session: Session) throws {
        try drafts.save(session.model.document, title: session.title, sourceAssetID: session.sourceAssetID)
    }

    private func documentChanged(_ id: UUID) {
        guard let session = sessions[id] else { return }
        session.autosave?.cancel()
        session.window.isDocumentEdited = session.hasChanges
        if !session.hasChanges && !session.recoveredDraft {
            do { try drafts.discard(id) }
            catch { session.model.statusMessage = error.localizedDescription }
            return
        }
        guard session.mayAutosave else { return }
        session.autosave = Task { [weak self, weak session] in
            try? await Task.sleep(for: .milliseconds(750))
            guard !Task.isCancelled, let self, let session, session.mayAutosave else { return }
            let document = session.model.document
            drafts.enqueueSave(document, title: session.title, sourceAssetID: session.sourceAssetID) { [weak session] error in
                guard let session, session.model.document.version == document.version else { return }
                session.model.statusMessage = L10n.t("草稿保存失败：\(error.localizedDescription)",
                                                     "Draft save failed: \(error.localizedDescription)")
            }
        }
    }
}
