import CaptureAirCore
import SwiftUI

struct ProjectKitWorkbenchView: View {
    @Bindable var vm: LibraryViewModel
    @Environment(\.colorScheme) private var scheme
    @State private var state = ProjectKitWorkbenchState()

    var body: some View {
        let visibleKits = state.visibleKits(in: vm)
        let selectedKit = state.selectedKit(in: vm)
        HSplitView {
            ProjectKitListView(vm: vm, state: state, kits: visibleKits, selectedID: selectedKit?.id)
                .frame(minWidth: 224, idealWidth: 244, maxWidth: 280)
                .background(Color.primary.opacity(scheme == .dark ? 0.03 : 0.018))

            ProjectKitDetailView(vm: vm, state: state, selectedKit: selectedKit)
                .frame(minWidth: 500, maxWidth: .infinity, maxHeight: .infinity)
        }
        .onAppear { state.syncSelectedKitDrafts(in: vm) }
        .onChange(of: vm.selectedProjectKitID) { _, _ in
            state.syncSelectedKitDrafts(in: vm)
        }
    }
}
