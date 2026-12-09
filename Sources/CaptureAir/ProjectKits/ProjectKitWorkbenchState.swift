import AppKit
import CaptureAirCore
import Observation
import UniformTypeIdentifiers

@MainActor
@Observable
final class ProjectKitWorkbenchState {
    var showArchived = false
    var newKitName = ""
    var showNewKitPopover = false
    var renameDraft = ""
    var customTemplateDraft = ""
    var exportLayout: ProjectKitExportLayout = .flat
    var includeMarkdown = true

    func beginCreatingKit() {
        let formatter = DateFormatter()
        formatter.dateFormat = "MMdd"
        let date = formatter.string(from: .now)
        newKitName = L10n.t("项目物料-\(date)", "ProjectKit-\(date)")
        showNewKitPopover = true
    }

    func visibleKits(in vm: LibraryViewModel) -> [ProjectKit] {
        let base = showArchived ? vm.projectKits : vm.projectKits.filter { !$0.isArchived }
        let q = vm.searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return base }
        return base.filter { $0.name.lowercased().contains(q) }
    }

    func selectedKit(in vm: LibraryViewModel) -> ProjectKit? {
        if let id = vm.selectedProjectKitID, let match = vm.projectKits.first(where: { $0.id == id }) {
            return match
        }
        return visibleKits(in: vm).first
    }

    func createKit(in vm: LibraryViewModel) {
        let name = newKitName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        vm.createAndActivateProjectKit(name: name)
        showNewKitPopover = false
    }

    func syncSelectedKitDrafts(in vm: LibraryViewModel) {
        if let kit = selectedKit(in: vm) {
            renameDraft = kit.name
            customTemplateDraft = kit.customTemplate
            if vm.selectedProjectKitID != kit.id {
                vm.selectProjectKit(kit.id)
            }
        }
    }

    func sampleFilenamePreview(for kit: ProjectKit, in vm: LibraryViewModel) -> String {
        if let first = vm.selectedKitItems.first {
            return ProjectKitExporter.formatFilename(kit: kit, item: first, position: 1, totalCount: vm.selectedKitItems.count)
        }
        let dummyAsset = LibraryAsset(kind: .screenshot, title: L10n.t("示例", "Sample"), fileName: "sample.png", width: 1200, height: 800, byteSize: 0, sourceApp: "Safari")
        let dummyItem = ProjectKitItem(kitID: kit.id, assetID: dummyAsset.id, sortOrder: 1, label: L10n.t("首页导航", "Navbar"), asset: dummyAsset)
        return ProjectKitExporter.formatFilename(kit: kit, item: dummyItem, position: 1)
    }

    func importDroppedFiles(_ providers: [NSItemProvider], into kitID: UUID, using vm: LibraryViewModel) -> Bool {
        var accepted = false
        for provider in providers where provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
            accepted = true
            provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { data, _ in
                let url: URL?
                if let d = data as? Data {
                    url = URL(dataRepresentation: d, relativeTo: nil)
                } else {
                    url = data as? URL
                }
                guard let url else { return }
                Task { @MainActor in
                    vm.importExternalURLs([url], into: kitID)
                }
            }
        }
        return accepted
    }
}
