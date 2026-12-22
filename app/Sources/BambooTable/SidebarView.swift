import BambooKit
import SwiftUI

struct SidebarView: View {
    @Environment(AppModel.self) private var model
    @Environment(UIState.self) private var ui

    var body: some View {
        ScrollView {
            VStack(spacing: 8) {
                ForEach(model.workspace.groups) { group in
                    GroupCard(group: group)
                }
                Button("＋ New group") {
                    let color = Palette.groupColors[model.workspace.groups.count % Palette.groupColors.count]
                    model.mutate { $0.addGroup(name: "New group", colorHex: color) }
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
    }
}
