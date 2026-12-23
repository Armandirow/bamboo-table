import BambooKit
import SwiftUI

struct SidebarView: View {
    @Environment(AppModel.self) private var model
    @Environment(UIState.self) private var ui
    @Environment(\.theme) private var theme

    var body: some View {
        ScrollView {
            VStack(spacing: 8) {
                ForEach(model.workspace.groups) { group in
                    GroupCard(group: group)
                }
                Button("＋ New group") {
                    model.mutate { $0.addGroup(name: "New group", colorHex: Palette.shoot) }
                    if let group = model.workspace.groups.last { ui.sheet = .groupSettings(group) }
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
            }
            .padding(8)
        }
        // Behind the tabs, so it can neither cover nor block them.
        .background(alignment: .bottomLeading) {
            Image(nsImage: Artwork.grove(theme.accent))
                .resizable()
                .frame(width: 162, height: 250)
                .opacity(theme.dark ? 0.17 : 0.16)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
        .background(Color(theme.sidebar))
    }
}
