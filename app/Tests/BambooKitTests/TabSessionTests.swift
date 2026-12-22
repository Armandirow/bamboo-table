import BambooCore
import Foundation
import Testing
@testable import BambooKit

@Test @MainActor func connectingListsDatabasesAndSkipsSystemOnes() async {
    let session = await connectedSession(FakeMaria())
    #expect(session.state == .ready)
    #expect(session.database == "shop")
    #expect(session.tables.map(\.name) == ["people"])
}

@Test @MainActor func failedConnectShowsMessage() async {
    let fake = FakeMaria()
    fake.failure.withLock { $0 = .Auth(message: "Access denied") }
    let session = await connectedSession(fake)
    #expect(session.state == .failed("Access denied"))
}

@Test @MainActor func connectionLostOffersReconnectWithoutRetrying() async {
    let fake = FakeMaria()
    let session = await connectedSession(fake)
    fake.failure.withLock { $0 = .ConnectionLost(message: "gone") }
    await session.select(table: "people")
    #expect(session.state == .failed("Connection lost: gone"))
    #expect(fake.log.withLock { $0.connects } == 1)
    #expect(fake.log.withLock { $0.closes } == 1)

    fake.failure.withLock { $0 = nil }
    await session.reconnect()
    #expect(session.state == .ready)
    #expect(session.table == "people")
}

@Test @MainActor func databaseErrorKeepsSessionReady() async {
    let fake = FakeMaria()
    let session = await connectedSession(fake)
    fake.failure.withLock { $0 = .Database(message: "nope") }
    await session.select(table: "people")
    #expect(session.state == .ready)
    #expect(session.errorMessage == "nope")
}

@Test @MainActor func selectingATableLoadsItsContentAndReportsIt() async {
    let fake = FakeMaria()
    let session = await connectedSession(fake)
    var saved: [String?] = []
    session.onViewChange = { saved = [$0, $1, $2.rawValue] }
    await session.select(table: "people")
    #expect(session.content?.rows.count == 2)
    #expect(saved == ["shop", "people", "content"])
    session.mode = .query
    #expect(saved == ["shop", "people", "query"])
}

@Test @MainActor func savedViewIsRestored() async {
    let fake = FakeMaria()
    let session = TabSession(config: testConfig, connector: fake.connector, confirmsWrites: { false })
    session.restore(database: "shop", table: "people", mode: .structure)
    await session.connect()
    #expect(session.table == "people" && session.mode == .structure)
}

@Test @MainActor func scrollingLoadsNextPageOnlyAfterAFullOne() async {
    let fake = FakeMaria()
    let row = FakeMaria.people.rows[0]
    fake.result.withLock { $0.rows = Array(repeating: row, count: 500) }
    let session = await connectedSession(fake)
    await session.select(table: "people")
    await session.loadMore()
    #expect(fake.log.withLock { $0.browses.map(\.offset) } == [0, 500])
    #expect(session.content?.rows.count == 1000)

    fake.result.withLock { $0.rows = [row] }
    await session.reloadContent()
    await session.loadMore()
    #expect(fake.log.withLock { $0.browses.count } == 3)
}

@MainActor private func model(_ fake: FakeMaria) -> (AppModel, Connection, UUID) {
    let model = AppModel(store: temporaryStore(), secrets: InMemorySecretStore(), maria: fake.connector)
    var group = UUID()
    model.mutate { group = $0.addGroup(name: "Local", colorHex: "#6FB35A") }
    let connection = Connection(groupID: group, name: "shop", engine: .mariadb, host: "h", port: 3306, user: "u")
    model.save(connection, password: "pw")
    var tab = UUID()
    model.mutate { tab = $0.openTab(connection.id)! }
    return (model, connection, tab)
}

@Test @MainActor func sessionIsKeptPerTabAndClosedWithIt() async throws {
    let fake = FakeMaria()
    let (model, _, tab) = model(fake)
    let session = try #require(model.session(for: tab))
    #expect(model.session(for: tab) === session)
    #expect(session.config.password == "pw")
    await session.connect()
    model.mutate { $0.closeTab(tab) }
    await model.sessionsClosed()
    #expect(fake.log.withLock { $0.closes } == 1)
}

@Test @MainActor func editingConnectionClosesSession() async throws {
    let fake = FakeMaria()
    var (model, connection, tab) = model(fake)
    let session = try #require(model.session(for: tab))
    await session.connect()
    connection.host = "other"
    model.save(connection, password: nil)
    await model.sessionsClosed()
    #expect(fake.log.withLock { $0.closes } == 1)
    let new = try #require(model.session(for: tab))
    #expect(new !== session && new.config.host == "other")

    model.save(connection, password: "changed")
    let third = try #require(model.session(for: tab))
    #expect(third !== new && third.config.password == "changed")
}

@Test @MainActor func selectionIsSaved() async throws {
    let fake = FakeMaria()
    let (model, _, tab) = model(fake)
    let session = try #require(model.session(for: tab))
    await session.connect()
    await session.select(table: "people")
    let saved = try #require(model.workspace.activeTab)
    #expect(saved.database == "shop" && saved.table == "people" && saved.mode == .content)
}

@Test func shellWorkspaceStillLoads() throws {
    let old = #"{"version":1,"groups":[],"connections":[],"tabs":[{"id":"6F1B1C1E-0000-0000-0000-000000000000","connectionID":"6F1B1C1E-0000-0000-0000-000000000001","title":"a","text":""}]}"#
    let workspace = try JSONDecoder().decode(Workspace.self, from: Data(old.utf8))
    #expect(workspace.tabs.first?.table == nil)
}

@Test @MainActor func testLoginReportsAndCloses() async {
    let fake = FakeMaria()
    let (model, connection, _) = model(fake)
    #expect(await model.testLogin(connection, password: "x") == "Connected")
    #expect(fake.log.withLock { $0.closes } == 1)
    fake.failure.withLock { $0 = .Tunnel(message: "no key") }
    #expect(await model.testLogin(connection, password: "x") == "SSH tunnel: no key")
}
