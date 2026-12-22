import Foundation

/// Everything that is saved: groups, connections and open tabs.
/// A tab belongs to the group of its connection.
public struct Workspace: Codable, Equatable, Sendable {
    public static let currentVersion = 1

    public var version = Workspace.currentVersion
    public private(set) var groups: [ConnectionGroup] = []
    public private(set) var connections: [Connection] = []
    public private(set) var tabs: [WorkspaceTab] = []
    public private(set) var activeTabID: UUID?
    /// Newest last. Optional so that files saved without it still load.
    private var closedTabs: [WorkspaceTab]?
    private static let closedTabLimit = 20

    public init() {}

    public var activeTab: WorkspaceTab? { tabs.first { $0.id == activeTabID } }

    public var activeGroup: ConnectionGroup? {
        guard let tab = activeTab, let groupID = connection(tab.connectionID)?.groupID else { return nil }
        return groups.first { $0.id == groupID }
    }

    public func connection(_ id: UUID) -> Connection? { connections.first { $0.id == id } }

    public func tabs(in groupID: UUID) -> [WorkspaceTab] {
        tabs.filter { connection($0.connectionID)?.groupID == groupID }
    }

    // MARK: Groups

    @discardableResult
    public mutating func addGroup(name: String, colorHex: String) -> UUID {
        let group = ConnectionGroup(name: name, colorHex: colorHex)
        groups.append(group)
        return group.id
    }

    public mutating func updateGroup(_ group: ConnectionGroup) {
        guard let index = groups.firstIndex(where: { $0.id == group.id }) else { return }
        groups[index] = group
    }

    public mutating func deleteGroup(_ id: UUID) {
        removeConnections(Set(connections.filter { $0.groupID == id }.map(\.id)))
        groups.removeAll { $0.id == id }
    }

    public mutating func toggleCollapsed(_ id: UUID) {
        guard let index = groups.firstIndex(where: { $0.id == id }) else { return }
        groups[index].isCollapsed.toggle()
    }

    // MARK: Connections

    public mutating func saveConnection(_ connection: Connection) {
        guard groups.contains(where: { $0.id == connection.groupID }) else { return }
        if let index = connections.firstIndex(where: { $0.id == connection.id }) {
            let oldName = connections[index].name
            connections[index] = connection
            for i in tabs.indices where tabs[i].connectionID == connection.id && tabs[i].title == oldName {
                tabs[i].title = connection.name
            }
        } else {
            connections.append(connection)
        }
    }

    public mutating func deleteConnection(_ id: UUID) {
        removeConnections([id])
    }

    // MARK: Tabs

    @discardableResult
    public mutating func openTab(_ connectionID: UUID) -> UUID? {
        guard let connection = connection(connectionID) else { return nil }
        let tab = WorkspaceTab(connectionID: connectionID, title: connection.name)
        tabs.append(tab)
        selectTab(tab.id)
        return tab.id
    }

    public mutating func selectTab(_ id: UUID) {
        guard tabs.contains(where: { $0.id == id }) else { return }
        activeTabID = id
        if let groupID = activeGroup?.id, let index = groups.firstIndex(where: { $0.id == groupID }) {
            groups[index].isCollapsed = false
        }
    }

    public mutating func closeTab(_ id: UUID) {
        guard let tab = tabs.first(where: { $0.id == id }) else { return }
        closedTabs = Array(((closedTabs ?? []) + [tab]).suffix(Self.closedTabLimit))
        removeTabs { $0.id == id }
    }

    public var canReopenTab: Bool { closedTabs?.isEmpty == false }

    public mutating func reopenClosedTab() {
        guard let tab = closedTabs?.popLast() else { return }
        if closedTabs?.isEmpty == true { closedTabs = nil }
        tabs.append(tab)
        selectTab(tab.id)
    }

    public mutating func setText(_ text: String, tab id: UUID) {
        guard let index = tabs.firstIndex(where: { $0.id == id }) else { return }
        tabs[index].text = text
    }

    public mutating func setView(database: String?, table: String?, mode: ViewMode, tab id: UUID) {
        guard let index = tabs.firstIndex(where: { $0.id == id }) else { return }
        tabs[index].database = database
        tabs[index].table = table
        tabs[index].mode = mode
    }

    // MARK: Removal

    private mutating func removeConnections(_ ids: Set<UUID>) {
        removeTabs { ids.contains($0.connectionID) }
        closedTabs?.removeAll { ids.contains($0.connectionID) }
        connections.removeAll { ids.contains($0.id) }
    }

    /// Removes tabs. If the active one goes, selects the next tab of its group,
    /// else the previous one there, else any remaining tab.
    private mutating func removeTabs(where shouldRemove: (WorkspaceTab) -> Bool) {
        var replacement: UUID?
        let losesActive = activeTab.map(shouldRemove) ?? false
        if losesActive, let groupID = activeGroup?.id {
            let siblings = tabs(in: groupID)
            if let index = siblings.firstIndex(where: { $0.id == activeTabID }) {
                let next = siblings[(index + 1)...].first { !shouldRemove($0) }
                let previous = siblings[..<index].last { !shouldRemove($0) }
                replacement = (next ?? previous)?.id
            }
        }
        tabs.removeAll(where: shouldRemove)
        guard losesActive else { return }
        activeTabID = nil
        if let id = replacement ?? tabs.first?.id { selectTab(id) }
    }
}
