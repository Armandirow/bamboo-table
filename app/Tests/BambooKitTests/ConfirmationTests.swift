import BambooCore
import Foundation
import Testing
@testable import BambooKit

private let start = NSRange(location: 0, length: 0)
private let quiet = ConfirmationLevels(reads: .none, changes: .none)

/// Statements sent, without the `USE` that picks the database.
private func sent(_ fake: FakeMaria) -> [String] {
    fake.log.withLock { $0.runs.map(\.0).filter { !$0.hasPrefix("USE `shop`") } }
}

@Test func theTableOfLevels() {
    for level in [Confirmations.none, .once, .twice] {
        let levels = ConfirmationLevels(reads: level, changes: level)
        #expect(levels.confirmations(for: .read, by: .user) == level.rawValue)
        #expect(levels.confirmations(for: .change, by: .user) == level.rawValue)
        #expect(levels.confirmations(for: .read, by: .agent) == level.rawValue)
        #expect(levels.confirmations(for: .change, by: .agent) == max(level.rawValue, 1))
        #expect(levels.confirmations(for: .unknown, by: .agent) == (level == .twice ? 2 : 1))
        for kind in [SqlKind.wideUpdate, .removal, .unknown] {
            #expect(levels.confirmations(for: kind, by: .user) == 2)
        }
        #expect(levels.confirmations(for: .wideUpdate, by: .agent) == 2)
        #expect(levels.confirmations(for: .removal, by: .agent) == nil)
    }
}

@Test func oldGroupsLoad() throws {
    func group(_ confirms: Bool) throws -> ConnectionGroup {
        let old = ##"{"id":"6F1B1C1E-0000-0000-0000-000000000000","name":"a","colorHex":"#6FB35A","showsBanner":false,"confirmsWrites":\##(confirms),"isCollapsed":false}"##
        return try JSONDecoder().decode(ConnectionGroup.self, from: Data(old.utf8))
    }
    #expect(try group(true).levels == ConfirmationLevels(reads: .none, changes: .once))
    #expect(try group(false).levels == quiet)
    #expect(try group(false).agent == ConfirmationLevels(reads: .none, changes: .once))
}

@Test func levelsAreSavedAndToldToOlderVersions() throws {
    var group = ConnectionGroup(name: "a", colorHex: "#6FB35A")
    group.levels = ConfirmationLevels(reads: .once, changes: .twice)
    group.agent = quiet
    #expect(group.confirmsWrites)
    // The agent's changes are never without a question.
    #expect(group.agent.changes == .once)
    #expect(try JSONDecoder().decode(ConnectionGroup.self, from: JSONEncoder().encode(group)) == group)
    group.levels.changes = .none
    #expect(!group.confirmsWrites)
}

@Test @MainActor func aDeleteAsksTwiceEvenWithNoLevels() async {
    let fake = FakeMaria()
    let session = await connectedSession(fake, levels: quiet)
    await session.run(sql: "DELETE FROM people", selection: start)
    #expect(sent(fake).isEmpty && session.confirmation?.total == 2)
    await session.confirm()
    #expect(sent(fake).isEmpty && session.confirmation?.given == 1)
    await session.confirm()
    #expect(sent(fake) == ["DELETE FROM people"] && session.confirmation == nil)
    await session.confirm()
    #expect(sent(fake).count == 1)
}

@Test @MainActor func decliningSendsNothing() async {
    let fake = FakeMaria()
    let session = await connectedSession(fake, levels: quiet)
    await session.run(sql: "DELETE FROM people", selection: start)
    await session.confirm()
    session.decline()
    await session.confirm()
    #expect(sent(fake).isEmpty && session.confirmation == nil)
}

@Test @MainActor func aDropWantsItsName() async {
    let fake = FakeMaria()
    let session = await connectedSession(fake, levels: quiet)
    await session.run(sql: "DROP TABLE people", selection: start)
    #expect(session.confirmation?.nameToType == nil)
    await session.confirm()
    #expect(session.confirmation?.nameToType == "people")
    await session.confirm(typed: "peple")
    #expect(sent(fake).isEmpty && session.confirmation?.given == 1)
    await session.confirm(typed: "people")
    #expect(sent(fake) == ["DROP TABLE people"])
    await session.run(sql: "DROP TABLE a, b", selection: start)
    await session.confirm()
    #expect(session.confirmation?.nameToType == "DROP")
}

@Test @MainActor func readsCanAsk() async {
    let fake = FakeMaria()
    let session = await connectedSession(fake, levels: ConfirmationLevels(reads: .once, changes: .none))
    await session.run(sql: "SELECT 1", selection: start)
    #expect(sent(fake).isEmpty)
    await session.confirm()
    #expect(sent(fake) == ["SELECT 1"] && fake.log.withLock { $0.runs.last?.1 } == .readOnly)
}

@Test @MainActor func clickHouseReadsCanAsk() async {
    let fake = FakeClickHouse()
    let connection = Connection(groupID: UUID(), name: "c", engine: .clickhouse, host: "h", port: 8123)
    let session = ClickHouseTabSession(config: clickHouseConfig(connection, password: nil), connector: fake.connector,
                                       levels: { ConfirmationLevels(reads: .twice, changes: .none) })
    await session.connect()
    await session.run(sql: "SELECT 1", selection: start)
    await session.confirm()
    #expect(fake.calls.withLock { !$0.contains("SELECT 1") } && session.confirmation?.given == 1)
    await session.confirm()
    #expect(fake.calls.withLock { $0.last } == "SELECT 1" && session.confirmation == nil)
}

/// A function that writes must not slip through as a read.
@Test @MainActor func readsAlwaysRunReadOnly() async {
    let fake = FakeMaria()
    let session = await connectedSession(fake, levels: quiet)
    await session.run(sql: "SELECT 1", selection: start)
    #expect(fake.log.withLock { $0.runs.last?.1 } == .readOnly)
}

@Test @MainActor func useNeverAsks() async {
    let fake = FakeMaria()
    let session = await connectedSession(fake, levels: ConfirmationLevels(reads: .twice, changes: .twice))
    await session.run(sql: "USE `information_schema`", selection: start)
    #expect(session.confirmation == nil && session.database == "information_schema")
    #expect(fake.log.withLock { $0.runs.last?.1 } == .readWrite)
}

@Test @MainActor func levelsAreFixedWhenAsked() async {
    let fake = FakeMaria()
    var levels = ConfirmationLevels(reads: .none, changes: .twice)
    let session = TabSession(config: testConfig, connector: fake.connector, levels: { levels })
    await session.connect()
    await session.run(sql: "INSERT INTO people VALUES (3)", selection: start)
    levels = quiet
    await session.confirm()
    #expect(sent(fake).isEmpty)
    await session.confirm()
    #expect(sent(fake).count == 1)
}
