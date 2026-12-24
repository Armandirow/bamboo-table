import BambooCore
import Foundation
import Testing
@testable import BambooKit

private let script = "SELECT 1;\nSELECT '🎋';\nDELETE FROM people;"
private func caret(_ location: Int, _ length: Int = 0) -> NSRange { NSRange(location: location, length: length) }

/// Statements run, without the `USE` that picks the database.
private func runs(_ fake: FakeMaria) -> [String] {
    fake.log.withLock { $0.runs.map(\.0).filter { !$0.hasPrefix("USE ") } }
}

@Test @MainActor func runsStatementAtCursor() async {
    let fake = FakeMaria()
    let session = await connectedSession(fake)
    await session.run(sql: script, selection: caret(14))
    await session.run(sql: script, selection: caret(0))
    await session.run(sql: script, selection: caret((script as NSString).length))
    await session.confirm()
    await session.confirm()
    #expect(runs(fake) == ["SELECT '🎋'", "SELECT 1", "DELETE FROM people"])
    #expect(session.queryResult?.rows.count == 2)
}

@Test @MainActor func runsSelection() async {
    let fake = FakeMaria()
    let session = await connectedSession(fake)
    await session.run(sql: "SELECT 1 + 2", selection: caret(0, 8))
    #expect(runs(fake) == ["SELECT 1"])
    await session.run(sql: script, selection: caret(0, (script as NSString).length))
    #expect(runs(fake).count == 1)
    #expect(session.queryError == "Run one statement at a time.")
}

@Test @MainActor func queriesUseTheDatabaseShown() async {
    let fake = FakeMaria()
    let session = await connectedSession(fake)
    await session.run(sql: "SELECT 1", selection: caret(0))
    await session.run(sql: "SELECT 2", selection: caret(0))
    #expect(fake.log.withLock { $0.runs.map(\.0) } == ["USE `shop`", "SELECT 1", "SELECT 2"])
}

@Test @MainActor func writeOnConfirmGroupWaitsForConfirmation() async {
    let fake = FakeMaria()
    let session = await connectedSession(fake, confirms: true)
    await session.run(sql: "INSERT INTO people VALUES (3)", selection: caret(0))
    #expect(runs(fake).isEmpty)
    #expect(session.confirmation?.statement == "INSERT INTO people VALUES (3)")
    await session.confirm()
    #expect(runs(fake) == ["INSERT INTO people VALUES (3)"])
    #expect(fake.log.withLock { $0.runs.last?.1 } == .readWrite)
    #expect(session.confirmation == nil)
}

@Test @MainActor func movingCursorDoesNotChangeWhatIsConfirmed() async {
    let fake = FakeMaria()
    let session = await connectedSession(fake, confirms: true)
    await session.run(sql: "DELETE FROM a; DELETE FROM b", selection: caret(0))
    await session.run(sql: "DELETE FROM a; DELETE FROM b", selection: caret(20))
    await session.confirm()
    await session.confirm()
    #expect(runs(fake) == ["DELETE FROM a"])
}

@Test @MainActor func readOnConfirmGroupRunsReadOnly() async {
    let fake = FakeMaria()
    let session = await connectedSession(fake, confirms: true)
    await session.run(sql: "SELECT 1", selection: caret(0))
    #expect(fake.log.withLock { $0.runs.last?.1 } == .readOnly)
}

@Test @MainActor func secondRunWhileRunningIsIgnored() async {
    let fake = FakeMaria()
    let session = await connectedSession(fake)
    async let first: Void = session.run(sql: "SELECT 1", selection: caret(0))
    async let second: Void = session.run(sql: "SELECT 2", selection: caret(0))
    _ = await (first, second)
    #expect(runs(fake).count == 1)
    #expect(!session.isRunning)
}

@Test @MainActor func queryFailureIsShownWithTheQuery() async {
    let fake = FakeMaria()
    let session = await connectedSession(fake)
    fake.failure.withLock { $0 = .Database(message: "syntax") }
    await session.run(sql: "SELECT FROM", selection: caret(0))
    #expect(session.queryError == "syntax" && session.state == .ready && !session.isRunning)
}

@Test @MainActor func typedUseMovesTheDatabaseShown() async {
    let fake = FakeMaria()
    let session = await connectedSession(fake)
    await session.run(sql: "-- switch\nUSE `information_schema`", selection: caret(0))
    #expect(session.database == "information_schema")
    await session.run(sql: "SELECT 2", selection: caret(0))
    // No USE of our own may follow and undo theirs.
    #expect(fake.log.withLock { $0.runs.map(\.0) } == ["USE `shop`", "-- switch\nUSE `information_schema`", "SELECT 2"])
}

@Test @MainActor func lostConnectionWhileWritingSaysItMayHaveHappened() async {
    let fake = FakeMaria()
    let session = await connectedSession(fake)
    await session.run(sql: "SELECT 0", selection: caret(0))
    fake.failure.withLock { $0 = .ConnectionLost(message: "gone") }
    await session.run(sql: "UPDATE t SET n = n + 1 WHERE id = 1", selection: caret(0))
    #expect(session.state == .failed("Connection lost: gone The statement may or may not have run: check before running it again."))

    fake.failure.withLock { $0 = nil }
    await session.reconnect()
    fake.failure.withLock { $0 = .ConnectionLost(message: "gone") }
    await session.run(sql: "SELECT 1", selection: caret(0))
    #expect(session.state == .failed("Connection lost: gone"))
}

@Test @MainActor func lostConnectionWhileApplyingKeepsAWarningOnTheChanges() async {
    let fake = FakeMaria()
    let session = await connectedSession(fake, confirms: true)
    let shape = TableShape(database: "shop", table: "people", columns: ["id", "name"], key: [0], editable: [true, true])
    session.addRow(in: shape)
    fake.failure.withLock { $0 = .ConnectionLost(message: "gone") }
    #expect(await session.apply(shape, confirmed: 2) == false)
    fake.failure.withLock { $0 = nil }
    await session.reconnect()
    #expect(session.pendingCount == 1)
    #expect(session.applyFailure?.message.contains("may already be written") == true)
}

@Test @MainActor func everyStatementSentIsReported() async {
    let fake = FakeMaria()
    let session = await connectedSession(fake, confirms: true)
    var sent: [String] = []
    session.onRun = { sent.append($0) }
    await session.run(sql: "INSERT INTO people VALUES (3)", selection: caret(0))
    #expect(sent.isEmpty)
    await session.confirm()
    fake.failure.withLock { $0 = .Database(message: "no") }
    await session.run(sql: "SELECT nope", selection: caret(0))
    #expect(sent == ["INSERT INTO people VALUES (3)", "SELECT nope"])
}
