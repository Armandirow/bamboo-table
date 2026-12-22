import Foundation
import Testing
@testable import BambooKit

/// A workspace with groups Local and Prod, one connection in each.
struct Fixture {
    var ws = Workspace()
    let local: UUID, prod: UUID
    var localDB: Connection, prodDB: Connection

    init() {
        local = ws.addGroup(name: "Local", colorHex: "#6FB35A")
        prod = ws.addGroup(name: "Prod", colorHex: "#E5534B")
        localDB = Connection(groupID: local, name: "shop", engine: .mariadb, host: "localhost", port: 3306)
        prodDB = Connection(groupID: prod, name: "orders", engine: .mariadb, host: "db", port: 3306)
        ws.saveConnection(localDB)
        ws.saveConnection(prodDB)
    }
}

@Test func newGroupDefaults() {
    let f = Fixture()
    let g = f.ws.groups[0]
    #expect(!g.showsBanner && !g.confirmsWrites && !g.isCollapsed)
}

@Test func openTabActivatesAndExpandsGroup() {
    var f = Fixture()
    f.ws.toggleCollapsed(f.prod)
    let tab = f.ws.openTab(f.prodDB.id)
    #expect(f.ws.activeTabID == tab)
    #expect(f.ws.activeTab?.title == "orders")
    #expect(f.ws.activeGroup?.id == f.prod)
    #expect(f.ws.activeGroup?.isCollapsed == false)
}

@Test func selectTabExpandsGroup() {
    var f = Fixture()
    let tab = f.ws.openTab(f.prodDB.id)!
    f.ws.toggleCollapsed(f.prod)
    f.ws.selectTab(tab)
    #expect(f.ws.activeGroup?.isCollapsed == false)
}

@Test func closingActiveSelectsNextThenPreviousInGroup() {
    var f = Fixture()
    let a = f.ws.openTab(f.localDB.id)!, b = f.ws.openTab(f.localDB.id)!, c = f.ws.openTab(f.localDB.id)!
    f.ws.selectTab(b)
    f.ws.closeTab(b)
    #expect(f.ws.activeTabID == c)
    f.ws.closeTab(c)
    #expect(f.ws.activeTabID == a)
}

@Test func closingLastTabOfGroupFallsBackToOtherGroup() {
    var f = Fixture()
    let other = f.ws.openTab(f.localDB.id)!
    let only = f.ws.openTab(f.prodDB.id)!
    f.ws.closeTab(only)
    #expect(f.ws.activeTabID == other)
}

@Test func closingOnlyTabLeavesNil() {
    var f = Fixture()
    let only = f.ws.openTab(f.localDB.id)!
    f.ws.closeTab(only)
    #expect(f.ws.activeTabID == nil)
    #expect(f.ws.activeGroup == nil)
}

@Test func closingInactiveTabKeepsSelection() {
    var f = Fixture()
    let a = f.ws.openTab(f.localDB.id)!, b = f.ws.openTab(f.localDB.id)!
    f.ws.closeTab(a)
    #expect(f.ws.activeTabID == b)
}

@Test func deletingActiveGroupRemovesConnectionsAndTabs() {
    var f = Fixture()
    let survivor = f.ws.openTab(f.localDB.id)!
    _ = f.ws.openTab(f.prodDB.id)
    f.ws.deleteGroup(f.prod)
    #expect(f.ws.groups.map(\.id) == [f.local])
    #expect(f.ws.connections.map(\.id) == [f.localDB.id])
    #expect(f.ws.tabs.map(\.id) == [survivor])
    #expect(f.ws.activeTabID == survivor)
}

@Test func deletingConnectionRemovesItsTabs() {
    var f = Fixture()
    _ = f.ws.openTab(f.localDB.id)
    f.ws.deleteConnection(f.localDB.id)
    #expect(f.ws.tabs.isEmpty)
    #expect(f.ws.activeTabID == nil)
}

@Test func movingConnectionMovesItsTabs() {
    var f = Fixture()
    let tab = f.ws.openTab(f.localDB.id)!
    f.localDB.groupID = f.prod
    f.ws.saveConnection(f.localDB)
    #expect(f.ws.tabs(in: f.prod).map(\.id) == [tab])
    #expect(f.ws.tabs(in: f.local).isEmpty)
    #expect(f.ws.connections.count == 2)
}

@Test func connectionForUnknownGroupIsIgnored() {
    var f = Fixture()
    f.ws.saveConnection(Connection(groupID: UUID(), name: "x", engine: .redis, host: "h", port: 1))
    #expect(f.ws.connections.count == 2)
}

@Test func openTabForUnknownConnectionReturnsNil() {
    var f = Fixture()
    #expect(f.ws.openTab(UUID()) == nil)
}

@Test func setTextChangesOnlyThatTab() {
    var f = Fixture()
    let a = f.ws.openTab(f.localDB.id)!, b = f.ws.openTab(f.localDB.id)!
    f.ws.setText("SELECT 1", tab: a)
    #expect(f.ws.tabs.first { $0.id == a }?.text == "SELECT 1")
    #expect(f.ws.tabs.first { $0.id == b }?.text == "")
}

@Test func defaultPorts() {
    #expect(Engine.mariadb.defaultPort(tls: false) == 3306)
    #expect(Engine.clickhouse.defaultPort(tls: false) == 8123)
    #expect(Engine.clickhouse.defaultPort(tls: true) == 8443)
    #expect(Engine.redis.defaultPort(tls: false) == 6379)
    #expect(Engine.elasticsearch.defaultPort(tls: false) == 9200)
    #expect(Engine.allCases.map(\.badge) == ["MDB", "CH", "RDS", "ES"])
}

@Test func codableRoundTrip() throws {
    var f = Fixture()
    f.localDB.tunnel = SSHTunnel(host: "bastion", user: "me", port: 2222)
    f.ws.saveConnection(f.localDB)
    _ = f.ws.openTab(f.localDB.id)
    let back = try JSONDecoder().decode(Workspace.self, from: JSONEncoder().encode(f.ws))
    #expect(back == f.ws)
}

@Test func renamingConnectionRenamesTabsStillCarryingItsName() {
    var f = Fixture()
    let tab = f.ws.openTab(f.localDB.id)!
    f.localDB.name = "shop2"
    f.ws.saveConnection(f.localDB)
    #expect(f.ws.tabs.first { $0.id == tab }?.title == "shop2")
}

@Test func closedTabCanBeReopenedWithItsText() {
    var f = Fixture()
    let tab = f.ws.openTab(f.prodDB.id)!
    f.ws.setText("SELECT 42", tab: tab)
    f.ws.closeTab(tab)
    f.ws.toggleCollapsed(f.prod)
    f.ws.reopenClosedTab()
    #expect(f.ws.activeTab?.id == tab)
    #expect(f.ws.activeTab?.text == "SELECT 42")
    #expect(f.ws.activeGroup?.isCollapsed == false)
    #expect(!f.ws.canReopenTab)
}

@Test func closedTabsReopenNewestFirstAndKeepOnlyTwenty() {
    var f = Fixture()
    let ids = (0..<25).map { _ in f.ws.openTab(f.localDB.id)! }
    ids.forEach { f.ws.closeTab($0) }
    var reopened: [UUID] = []
    while f.ws.canReopenTab {
        f.ws.reopenClosedTab()
        reopened.append(f.ws.activeTabID!)
    }
    #expect(reopened == ids.suffix(20).reversed())
}

@Test func deletingConnectionForgetsItsClosedTabs() {
    var f = Fixture()
    f.ws.closeTab(f.ws.openTab(f.localDB.id)!)
    f.ws.deleteConnection(f.localDB.id)
    #expect(!f.ws.canReopenTab)
}

@Test func closedTabsSurviveSaving() throws {
    var f = Fixture()
    f.ws.closeTab(f.ws.openTab(f.localDB.id)!)
    let back = try JSONDecoder().decode(Workspace.self, from: JSONEncoder().encode(f.ws))
    #expect(back == f.ws && back.canReopenTab)
}

@Test func workspaceSavedBeforeClosedTabsStillLoads() throws {
    let old = #"{"version":1,"groups":[],"connections":[],"tabs":[]}"#
    let workspace = try JSONDecoder().decode(Workspace.self, from: Data(old.utf8))
    #expect(!workspace.canReopenTab)
}
