import BambooKit
import SwiftUI

struct MainView: View {
    @Environment(AppModel.self) private var model
    @Environment(UIState.self) private var ui
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        @Bindable var ui = ui
        let group = model.workspace.activeGroup
        let theme = Theme(dark: scheme == .dark, accentHex: group?.colorHex)

        VStack(spacing: 0) {
            titleBar(group, theme)
                .background(TitleBarArea())
                .background(LinearGradient(stops: [.init(color: Color(theme.accent, 0.22), location: 0),
                                                   .init(color: .clear, location: 0.55)],
                                           startPoint: .leading, endPoint: .trailing))
            if let group, group.showsBanner {
                GroupBanner(group: group)
            }
            HStack(spacing: 0) {
                if ui.showsLeft {
                    SidebarView()
                        .frame(width: 240)
                    BambooRule(vertical: true)
                }
                if let tab = model.workspace.activeTab {
                    TabContentView(tab: tab).id(tab.id)
                    if ui.showsRight, model.hasRightPanel {
                        BambooRule(vertical: true)
                        SidePanel(tabID: tab.id)
                            // Narrower in a small window.
                            .frame(minWidth: 260, maxWidth: ui.isRightWide ? RowPanel.fieldsWidth * 2 : RowPanel.fieldsWidth)
                            .environment(\.rowContext, ui.rowContext(tab, in: model))
                            .id(tab.id)
                    }
                } else if model.workspace.connections.isEmpty {
                    welcome
                } else {
                    ContentUnavailableView("No tab open", systemImage: "rectangle.stack",
                                           description: Text("Use ＋ on a group to open one."))
                }
            }
        }
        .background(Color(theme.background))
        .ignoresSafeArea()
        .overlay(alignment: .top) {
            if ui.showsQuickJump {
                ZStack(alignment: .top) {
                    Color.black.opacity(0.3).onTapGesture { ui.showsQuickJump = false }
                    QuickJumpView().padding(.top, 70)
                }
                .ignoresSafeArea()
            }
        }
        .themed(group)
        .sheet(item: $ui.sheet) { route in
            switch route {
            case .groupSettings(let group): GroupSettingsSheet(group: group)
            case .connection(let draft, let isNew): ConnectionSheet(draft: draft, isNew: isNew)
            case .trace(let session, let group, let text): TraceSheet(session: session, group: group, text: text).themedSheet(group)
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

    private func titleBar(_ group: ConnectionGroup?, _ theme: Theme) -> some View {
        HStack(spacing: 8) {
            barButton("sidebar.left", ui.showsLeft ? "Hide the left panel" : "Show the left panel", .leftPanel) { ui.showsLeft.toggle() }
            Image(nsImage: Artwork.mark(dark: true)).resizable().frame(width: 24, height: 24)
                .accessibilityHidden(true)
                .allowsHitTesting(false)
            Text("bamboo\(Text("table").foregroundStyle(Color(theme.accent)))")
                .font(.system(size: 16, weight: .heavy))
                .tracking(-0.3)
                .fixedSize()
                .allowsHitTesting(false)
            if let group, let tab = model.workspace.activeTab {
                Text("\(group.name) / \(tab.title)").foregroundStyle(.secondary).lineLimit(1).allowsHitTesting(false)
            }
            Spacer()
            SettingsLink { Image(systemName: "gearshape") }
                .buttonStyle(.bambooIcon)
                .help("Settings and keyboard shortcuts (⌘,)")
                .accessibilityLabel("Settings")
            if model.hasRightPanel {
                barButton("sidebar.right", ui.showsRight ? "Hide the right panel" : "Show the right panel", .rightPanel) { ui.showsRight.toggle() }
            }
        }
        .padding(.leading, 80) // clear of the window buttons
        .padding(.trailing, 12)
        .frame(height: 38)
    }

    private func barButton(_ symbol: String, _ title: String, _ action: ShortcutAction, press: @escaping () -> Void) -> some View {
        Button(action: press) { Image(systemName: symbol) }
            .buttonStyle(.bambooIcon)
            .help("\(title) (\(Shortcuts.shared.label(action)))")
            .accessibilityLabel(title)
    }

    private var welcome: some View {
        EmptyArt(title: "Plant your first connection", message: "MariaDB, ClickHouse, Redis or Elasticsearch") {
            Button("New connection") {
                let draft = model.firstConnectionDraft()
                ui.sheet = .connection(draft, isNew: true)
            }
            .buttonStyle(.bamboo)
        }
    }
}
