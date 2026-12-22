import BambooKit
import SwiftUI

struct MainView: View {
    @Environment(AppModel.self) private var model
    @Environment(UIState.self) private var ui

    var body: some View {
        @Bindable var ui = ui
        let group = model.workspace.activeGroup
        let accent = group.map { Color(RGB.of($0)) }

        VStack(spacing: 0) {
            titleBar(group)
                .background((accent ?? .gray).opacity(accent == nil ? 0.08 : 0.26))
            if let group, group.showsBanner {
                GroupBanner(group: group)
            }
            if model.workspace.groups.isEmpty {
                emptyState
            } else {
                HStack(spacing: 0) {
                    SidebarView()
                        .frame(width: 240)
                    Divider()
                    if let tab = model.workspace.activeTab {
                        TabContentView(tab: tab).id(tab.id)
                    } else {
                        ContentUnavailableView("No tab open", systemImage: "rectangle.stack",
                                               description: Text("Use ＋ on a group to open one."))
                    }
                }
            }
        }
        .background((accent ?? .clear).opacity(Tint.window))
        .background(Color(nsColor: .windowBackgroundColor))
        .overlay { Rectangle().strokeBorder(accent ?? .clear, lineWidth: 2).allowsHitTesting(false) }
        .ignoresSafeArea()
        .overlay(alignment: .top) {
            if ui.showsQuickJump {
                ZStack(alignment: .top) {
                    Color.black.opacity(0.2).onTapGesture { ui.showsQuickJump = false }
                    QuickJumpView().padding(.top, 70)
                }
                .ignoresSafeArea()
            }
        }
        .sheet(item: $ui.sheet) { route in
            switch route {
            case .groupSettings(let group): GroupSettingsSheet(group: group)
            case .connection(let draft, let isNew): ConnectionSheet(draft: draft, isNew: isNew)
            }
        }
        .confirmationDialog(deleteTitle, isPresented: Binding(get: { ui.pendingDelete != nil },
                                                              set: { if !$0 { ui.pendingDelete = nil } }),
                            presenting: ui.pendingDelete) { pending in
            Button("Delete", role: .destructive) {
                switch pending {
                case .group(let group): model.deleteGroup(group.id)
                case .connection(let connection): model.deleteConnection(connection.id)
                }
            }
        } message: { pending in
            switch pending {
            case .group(let group):
                Text(deleteWarning(openTabs: model.openTabCount(group: group.id), pending: model.pendingChanges(group: group.id),
                                   "Its connections and saved passwords are removed."))
            case .connection(let connection):
                Text(deleteWarning(openTabs: model.openTabCount(connection: connection.id), pending: model.pendingChanges(connection: connection.id),
                                   "Its saved password is removed."))
            }
        }
        .alert("Close the tab and lose its changes?",
               isPresented: Binding(get: { model.tabAwaitingClose != nil }, set: { _ in })) {
            Button("Close tab", role: .destructive) { model.confirmClose() }
            Button("Cancel", role: .cancel) { model.tabAwaitingClose = nil }
        } message: {
            Text("Some rows were edited but not written to the database.")
        }
        .alert("BambooTable", isPresented: Binding(get: { model.notice != nil }, set: { if !$0 { model.notice = nil } })) {
            Button("OK") {}
        } message: {
            Text(model.notice ?? "")
        }
    }

    private var deleteTitle: String {
        switch ui.pendingDelete {
        case .group(let group): "Delete group “\(group.name)”?"
        case .connection(let connection): "Delete connection “\(connection.name)”?"
        case nil: ""
        }
    }

    private func titleBar(_ group: ConnectionGroup?) -> some View {
        HStack {
            Text("🎋 BambooTable").fontWeight(.bold)
            if let group, let tab = model.workspace.activeTab {
                Text("\(group.name) / \(tab.title)").foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer()
        }
        .padding(.leading, 80) // clear of the window buttons
        .padding(.trailing, 12)
        .frame(height: 38)
    }

    private var emptyState: some View {
        ContentUnavailableView {
            Label("Welcome to BambooTable", systemImage: "leaf")
        } description: {
            Text("Groups keep your connections and tabs apart, for example Local and Production.")
        } actions: {
            Button("New group") {
                model.mutate { $0.addGroup(name: "Local", colorHex: Palette.groupColors[0]) }
            }
            .buttonStyle(.borderedProminent)
        }
        .frame(maxHeight: .infinity)
    }
}
