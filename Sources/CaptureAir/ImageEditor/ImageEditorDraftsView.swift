import CaptureAirCore
import SwiftUI

struct ImageEditorDraftsView: View {
    let store: ImageEditorDraftStore
    let open: (ImageEditorDraftStore.Entry) throws -> Void
    let discard: (UUID) throws -> Void

    @State private var drafts: [ImageEditorDraftStore.Entry] = []
    @State private var entryToDiscard: ImageEditorDraftStore.Entry?
    @State private var confirmDiscard = false
    @State private var failure: String?

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 9) {
                AirWorkspaceIcon(symbol: "doc.badge.clock", size: 28)
                Text(L10n.t("编辑草稿", "Editor Drafts")).font(AirType.windowTitle)
                Spacer()
            }
            .padding(12)
            .airGlassBar()
            Divider()
            if drafts.isEmpty {
                ContentUnavailableView(L10n.t("暂无编辑草稿", "No Editor Drafts"), systemImage: "doc.badge.clock")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 7) {
                        ForEach(drafts) { entry in
                            HStack(spacing: 10) {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(entry.title).font(AirType.rowTitle).lineLimit(1)
                                    Text(entry.modifiedAt.formatted(date: .abbreviated, time: .shortened))
                                        .font(AirType.caption)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                Button(L10n.t("丢弃草稿", "Discard Draft"), role: .destructive) {
                                    entryToDiscard = entry
                                    confirmDiscard = true
                                }
                                .controlSize(.small)
                                AirPrimaryCTA(title: L10n.t("继续编辑", "Resume Editing"), icon: "pencil", height: 26, compact: true) {
                                    do { try open(entry) }
                                    catch { failure = error.localizedDescription }
                                }
                            }
                            .padding(9)
                            .airWorkspaceCard(cornerRadius: 9)
                        }
                    }
                    .padding(12)
                }
            }
            if let failure {
                Text(failure)
                    .font(AirType.caption)
                    .foregroundStyle(AirTheme.adaptiveAmber)
                    .padding(8)
            }
        }
        .frame(minWidth: 470, minHeight: 310)
        .airWorkspace()
        .onAppear { drafts = store.entries() }
        .alert(L10n.t("丢弃这份草稿？", "Discard This Draft?"),
               isPresented: $confirmDiscard, presenting: entryToDiscard) { entry in
            Button(L10n.t("取消", "Cancel"), role: .cancel) {}
            Button(L10n.t("丢弃", "Discard"), role: .destructive) {
                do {
                    try discard(entry.id)
                    drafts = store.entries()
                } catch { failure = error.localizedDescription }
            }
        } message: { entry in
            Text(L10n.t("「\(entry.title)」的草稿和未交付改动将被删除。", "The draft and undelivered edits for “\(entry.title)” will be deleted."))
        }
    }
}
