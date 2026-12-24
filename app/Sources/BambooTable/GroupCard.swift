import BambooKit
import SwiftUI

struct GroupCard: View {
    let group: ConnectionGroup
    @Environment(AppModel.self) private var model
    @Environment(UIState.self) private var ui
    @Environment(\.theme) private var theme

    /// The colours of this group, which may not be the active one.
    private var own: Theme { Theme(dark: theme.dark, accentHex: group.colorHex) }

    var body: some View {
        VStack(spacing: 2) {
            header
            if !group.isCollapsed {
                ForEach(model.workspace.tabs(in: group.id)) { tab in
                    TabRow(tab: tab, own: own)
                }
            }
        }
    }

    private var header: some View {
        HStack(spacing: 6) {
            Button {
                model.mutate { $0.toggleCollapsed(group.id) }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: group.isCollapsed ? "chevron.right" : "chevron.down")
                        .font(.system(size: 9, weight: .bold)).frame(width: 10)
                    Text(group.name.uppercased()).font(.system(size: 11, weight: .bold)).tracking(1.5).lineLimit(1)
                    Spacer()
                    Text("\(model.openTabCount(group: group.id))").font(.caption).opacity(0.75)
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            addMenu
        }
        .foregroundStyle(Color(own.accent))
        .padding(.horizontal, 8)
        .padding(.top, 10)
        .padding(.bottom, 4)
        .contextMenu { groupActions }
    }

    private var addMenu: some View {
        Menu {
            ForEach(connections) { connection in
                Button("\(connection.engine.badge)  \(connection.name)") {
                    model.mutate { _ = $0.openTab(connection.id) }
                }
            }
            if !connections.isEmpty { Divider() }
            groupActions
        } label: {
            Image(systemName: "plus")
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
    }

    private var connections: [Connection] {
        model.workspace.connections.filter { $0.groupID == group.id }
    }

    @ViewBuilder private var groupActions: some View {
        Button("New connection…") {
            ui.sheet = .connection(ConnectionDraft(groupID: group.id), isNew: true)
        }
        if !connections.isEmpty {
            Menu("Edit connection") {
                ForEach(connections) { connection in
                    Button(connection.name) { ui.sheet = .connection(ConnectionDraft(connection), isNew: false) }
                }
            }
            Menu("Delete connection") {
                ForEach(connections) { connection in
                    Button(connection.name) { ui.pendingDelete = .connection(connection) }
                }
            }
        }
        Divider()
        Button("Group settings…") { ui.sheet = .groupSettings(group) }
        Button("Delete group…") { ui.pendingDelete = .group(group) }
    }
}

struct TabRow: View {
    let tab: WorkspaceTab
    let own: Theme
    @Environment(\.theme) private var theme
    @Environment(AppModel.self) private var model
    @Environment(UIState.self) private var ui
    @State private var hovering = false

    private var isSelected: Bool { model.workspace.activeTabID == tab.id }

    var body: some View {
        HStack(spacing: 7) {
            Button {
                model.mutate { $0.selectTab(tab.id) }
            } label: {
                HStack(spacing: 7) {
                    if let engine = model.workspace.connection(tab.connectionID)?.engine {
                        EngineBadge(engine: engine)
                    }
                    Text(tab.title).fontWeight(isSelected ? .bold : .regular).lineLimit(1)
                    Spacer()
                    LinkDot(link: model.link(tab.id))
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            Button {
                model.requestClose(tab.id)
            } label: {
                Image(systemName: "xmark").font(.caption2)
            }
            .buttonStyle(.plain)
            .opacity(hovering || isSelected ? 0.6 : 0)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(Color(theme.field, isSelected ? 1 : 0), in: .rect(cornerRadius: 8))
        .overlay {
            RoundedRectangle(cornerRadius: 8).strokeBorder(Color(own.accent, isSelected ? 0.55 : 0))
        }
        .onHover { hovering = $0 }
        .contextMenu {
            Button("Close tab") { model.requestClose(tab.id) }
            if let connection = model.workspace.connection(tab.connectionID) {
                Button("Edit connection…") { ui.sheet = .connection(ConnectionDraft(connection), isNew: false) }
                Button("Delete connection…") { ui.pendingDelete = .connection(connection) }
            }
        }
    }
}

/// How a tab's connection is.
private struct LinkDot: View {
    let link: TabLink

    var body: some View {
        let (color, text): (Color, String) = switch link {
        case .open: (.green, "Connected")
        case .closed: (.gray, "Disconnected")
        case .failed: (.red, "Connection failed")
        }
        Circle().fill(color).frame(width: 7, height: 7).help(text).accessibilityLabel(text)
    }
}
