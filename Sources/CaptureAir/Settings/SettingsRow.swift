import SwiftUI

struct SettingsRow<Content: View>: View {
    let label: String
    let trailing: Content

    init(_ label: String, @ViewBuilder trailing: () -> Content) {
        self.label = label
        self.trailing = trailing()
    }

    var body: some View {
        HStack {
            Text(label).font(AirType.rowTitle)
            Spacer()
            trailing
        }
    }
}
