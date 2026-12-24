import BambooCore
import Foundation
import Testing
@testable import BambooKit

private let shape = TableShape(database: "shop", table: "people", columns: ["id", "name"], key: [0], editable: [true, true])
private func text(_ v: String) -> Cell { .text(value: v, truncated: false) }
private let one = EditRow.existing([text("1"), text("one")])
private let two = EditRow.existing([text("2"), .null])
private func value(_ column: String, _ v: String?) -> ColumnValue { ColumnValue(column: column, value: v) }
private func buffer() -> EditBuffer { EditBuffer(database: "shop", table: "people") }

@Test func editBackToOriginalIsNoChange() {
    var b = buffer()
    b.set(row: one, column: 1, value: "x", in: shape)
    b.set(row: one, column: 1, value: "one", in: shape)
    #expect(b.changes.isEmpty)
}

@Test func twoEditsSameRowMakeOneUpdate() {
    var b = buffer()
    b.set(row: one, column: 1, value: "x", in: shape)
    b.set(row: one, column: 0, value: "9", in: shape)
    #expect(b.changes == [.update(database: "shop", table: "people", key: [value("id", "1")],
                                  old: [value("name", "one"), value("id", "1")],
                                  new: [value("name", "x"), value("id", "9")])])
}

@Test func editThenDeleteIsOneDelete() {
    var b = buffer()
    b.set(row: one, column: 1, value: "x", in: shape)
    b.delete(rows: [one], in: shape)
    #expect(b.changes == [.delete(database: "shop", table: "people", key: [value("id", "1")],
                                  old: [value("id", "1"), value("name", "one")])])
}

@Test func deletingNewRowDropsIt() {
    var b = buffer()
    b.addRow()
    b.set(row: .draft(b.drafts[0].id), column: 1, value: "new", in: shape)
    #expect(b.changes == [.insert(database: "shop", table: "people", values: [value("name", "new")])])
    b.delete(rows: [.draft(b.drafts[0].id)], in: shape)
    #expect(b.changes.isEmpty)
}

@Test func emptyAndNullAreDifferentChanges() {
    var b = buffer()
    b.set(row: one, column: 1, value: "", in: shape)
    b.set(row: two, column: 1, value: "", in: shape)
    #expect(b.changes.count == 2)
    b.set(row: two, column: 1, value: nil, in: shape)
    #expect(b.changes.count == 1)
    b.set(row: one, column: 1, value: nil, in: shape)
    #expect(b.changes.count == 1)
}

@Test func changesSurviveReorder() {
    var b = buffer()
    b.set(row: one, column: 1, value: "x", in: shape)
    // The same table seen with its columns the other way round.
    let swapped = TableShape(database: "shop", table: "people", columns: ["name", "id"], key: [1], editable: [true, true])
    let row = EditRow.existing([text("one"), text("1")])
    #expect(b.pending(row: row, column: 0, in: swapped) == .some("x"))
    #expect(b.pending(row: row, column: 1, in: swapped) == nil)
}

@Test func truncatedBinaryAndReadOnlyCellsCannotBeEdited() {
    var b = buffer()
    let long = EditRow.existing([text("1"), .text(value: "abc", truncated: true)])
    b.set(row: long, column: 1, value: "abc", in: shape)
    b.set(row: .existing([text("1"), .binary(bytes: 3)]), column: 1, value: "x", in: shape)
    var readOnly = shape
    readOnly.editable = [true, false]
    b.set(row: one, column: 1, value: "x", in: readOnly)
    #expect(b.changes.isEmpty)
    b.delete(rows: [long], in: shape)
    #expect(b.changes == [.delete(database: "shop", table: "people", key: [value("id", "1")], old: [value("id", "1")])])
}

@MainActor private func editing(confirms: Bool) async -> (FakeMaria, TabSession) {
    let fake = FakeMaria()
    let session = await connectedSession(fake, confirms: confirms)
    await session.select(table: "people")
    return (fake, session)
}

@Test @MainActor func immediateModeAppliesOnCommit() async throws {
    let (fake, session) = await editing(confirms: false)
    session.set(row: one, column: 1, value: "x", in: shape)
    await session.flush()
    #expect(fake.log.withLock { $0.applied.count } == 1)
    #expect(session.pendingCount == 0)
    // Loaded again to see what the server stored.
    #expect(fake.log.withLock { $0.browses.count } == 2)
}

@Test @MainActor func newRowStaysADraftInImmediateMode() async {
    let (fake, session) = await editing(confirms: false)
    session.addRow(in: shape)
    let draft = session.buffer(for: shape).drafts[0].id
    session.set(row: .draft(draft), column: 1, value: "new", in: shape)
    await session.flush()
    #expect(fake.log.withLock { $0.applied.isEmpty })
    #expect(await session.apply(shape, confirmed: 2))
    #expect(fake.log.withLock { $0.applied.count } == 1)
}

@Test @MainActor func confirmModeHoldsUntilApply() async {
    let (fake, session) = await editing(confirms: true)
    session.set(row: one, column: 1, value: "x", in: shape)
    session.delete(rows: [two], in: shape, confirmed: 2)
    await session.flush()
    #expect(fake.log.withLock { $0.applied.isEmpty })
    #expect(session.pendingCount == 2)
    #expect(await session.apply(shape, confirmed: 2))
    #expect(fake.log.withLock { $0.applied.map(\.count) } == [2])
    #expect(session.pendingCount == 0)
}

@Test @MainActor func failedApplyKeepsChanges() async {
    let (fake, session) = await editing(confirms: false)
    fake.failure.withLock { $0 = .Conflict(message: "changed") }
    session.set(row: one, column: 1, value: "x", in: shape)
    await session.flush()
    await session.flush()
    #expect(session.pendingCount == 1)
    #expect(session.applyFailure == ApplyFailure(message: "changed", isConflict: true))
}

@Test @MainActor func refreshAfterConflictKeepsTheEditOnTheNewValue() async {
    let (fake, session) = await editing(confirms: true)
    session.set(row: one, column: 1, value: "x", in: shape)
    fake.result.withLock { $0.rows[0][1] = text("theirs") }
    await session.refreshAfterConflict(shape)
    #expect(session.buffer(for: shape).changes == [.update(
        database: "shop", table: "people", key: [value("id", "1")],
        old: [value("name", "theirs")], new: [value("name", "x")])])
}

@Test @MainActor func closingATabWithPendingChangesAsks() async throws {
    let fake = FakeMaria()
    let model = AppModel(store: temporaryStore(), secrets: InMemorySecretStore(), maria: fake.connector)
    var group = UUID()
    model.mutate { group = $0.addGroup(name: "Prod", colorHex: "#E5534B") }
    let connection = Connection(groupID: group, name: "shop", engine: .mariadb, host: "h", port: 3306, user: "u")
    model.save(connection, password: nil)
    var tab = UUID()
    model.mutate { tab = $0.openTab(connection.id)! }
    let session = try #require(model.session(for: tab))
    await session.connect()
    session.set(row: one, column: 1, value: "x", in: shape)

    model.requestClose(tab)
    #expect(model.tabAwaitingClose == tab && model.workspace.tabs.count == 1)
    #expect(model.pendingChanges(connection: connection.id) == 1)
    model.confirmClose()
    #expect(model.workspace.tabs.isEmpty && model.tabAwaitingClose == nil)
}
