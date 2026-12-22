import BambooKit
import SwiftUI

struct GroupCard: View {
    let group: ConnectionGroup
    @Environment(AppModel.self) private var model
    @Environment(UIState.self) private var ui
    @Environment(\.colorScheme) private var scheme

    private var isActive: Bool { model.workspace.activeGroup?.id == group.id }
    private var color: RGB { .of(group) }
    private var headerText: Color {
        Color(isActive ? color.readableText : color.legible(on: .window(scheme)))
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            if !group.isCollapsed {
                VStack(spacing: 2) {
                    ForEach(model.workspace.tabs(in: group.id)) { tab in
                        TabRow(tab: tab, color: color)
                    }
                }
                .padding(5)
            }
        }
        .background(Color(color).opacity(isActive ? Tint.activeCard : 0))
        .clipShape(.rect(cornerRadius: 12))
        .overlay {
            RoundedRectangle(cornerRadius: 12)
                .strokeBorder(Color(color).opacity(isActive ? 1 : 0.4), lineWidth: isActive ? 2.5 : 1.5)
        }
    }

    private var header: some View {
        HStack(spacing: 6) {
            Button {
                model.mutate { $0.toggleCollapsed(group.id) }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: group.isCollapsed ? "chevron.right" : "chevron.down").frame(width: 12)
                    Text(group.name).font(.system(size: 15, weight: .heavy)).lineLimit(1)
                    Spacer()
                    Text("\(model.openTabCount(group: group.id))").font(.caption).opacity(0.75)
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            addMenu
        }
        .foregroundStyle(headerText)
        .padding(.horizontal, 10)
        .padding(.vertical, 10)
        .background(isActive ? Color(color) : .clear)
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
    let color: RGB
    @Environment(\.colorScheme) private var scheme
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
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            Button {
                model.mutate { $0.closeTab(tab.id) }
            } label: {
                Image(systemName: "xmark").font(.caption2)
            }
            .buttonStyle(.plain)
            .opacity(hovering || isSelected ? 0.6 : 0)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .foregroundStyle(isSelected ? Color(color.selectedRow(on: .window(scheme)).readableText) : .primary)
        .background(Color(color).opacity(isSelected ? Tint.selectedRow : 0), in: .rect(cornerRadius: 7))
        .onHover { hovering = $0 }
        .contextMenu {
            Button("Close tab") { model.mutate { $0.closeTab(tab.id) } }
            if let connection = model.workspace.connection(tab.connectionID) {
                Button("Edit connection…") { ui.sheet = .connection(ConnectionDraft(connection), isNew: false) }
                Button("Delete connection…") { ui.pendingDelete = .connection(connection) }
            }
        }
    }
}
