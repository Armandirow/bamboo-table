import Foundation
import Testing
@testable import BambooKit

private func fixture() -> (Fixture, UUIDs) {
    var f = Fixture()
    let shop = f.ws.openTab(f.localDB.id)!
    let orders = f.ws.openTab(f.prodDB.id)!
    return (f, UUIDs(shop: shop, orders: orders))
}

private struct UUIDs { let shop, orders: UUID }

@Test func emptyQueryListsEverything() {
    let (f, id) = fixture()
    #expect(jumpItems(f.ws, query: "  ").map(\.target) == [.group(f.local), .tab(id.shop), .group(f.prod), .tab(id.orders)])
}

@Test func wordsMatchAcrossTitleAndGroup() {
    let (f, id) = fixture()
    #expect(jumpItems(f.ws, query: "prod ORD").map(\.target) == [.tab(id.orders)])
}

@Test func prefixMatchesFirst() {
    var (f, id) = fixture()
    let reorder = f.ws.addGroup(name: "Reorders", colorHex: "#000000")
    #expect(jumpItems(f.ws, query: "ord").map(\.target) == [.tab(id.orders), .group(reorder)])
}

@Test func accentsIgnored() {
    var ws = Workspace()
    ws.addGroup(name: "École", colorHex: "#000000")
    #expect(jumpItems(ws, query: "ecole").map(\.title) == ["École"])
}

@Test func noMatchIsEmpty() {
    let (f, _) = fixture()
    #expect(jumpItems(f.ws, query: "zzz").isEmpty)
}

@Test func jumpingToGroupSelectsItsFirstTab() {
    var (f, id) = fixture()
    f.ws.jump(to: .group(f.local))
    #expect(f.ws.activeTabID == id.shop)
}

@Test func jumpingToEmptyGroupOnlyExpandsIt() {
    var (f, id) = fixture()
    let empty = f.ws.addGroup(name: "Empty", colorHex: "#000000")
    f.ws.toggleCollapsed(empty)
    f.ws.jump(to: .group(empty))
    #expect(f.ws.groups.last?.isCollapsed == false)
    #expect(f.ws.activeTabID == id.orders)
}

@Test func matchingTablesComeFirstAndAllFollowWhenNothingIsTyped() {
    var workspace = Workspace()
    let group = workspace.addGroup(name: "Local", colorHex: "#6FB35A")
    let connection = Connection(groupID: group, name: "custom shop", engine: .mariadb, host: "h", port: 3306)
    workspace.saveConnection(connection)
    workspace.openTab(connection.id)
    let tables = ["customers", "orders"]

    let typed = jumpItems(workspace, query: "cus", tables: tables, database: "shop")
    #expect(typed.map(\.title) == ["customers", "custom shop"])
    #expect(typed.first?.target == .table("customers") && typed.first?.subtitle == "shop")
    let all = jumpItems(workspace, query: "", tables: tables, database: "shop")
    #expect(all.map(\.title) == ["Local", "custom shop", "customers", "orders"])
    #expect(jumpItems(workspace, query: "").map(\.title) == ["Local", "custom shop"])
}
