import BambooCore
import Foundation
import Testing
@testable import BambooKit

private let start = NSRange(location: 0, length: 0)

@Test @MainActor func namesAreLoadedAfterConnecting() async {
    let session = await connectedSession(FakeMaria())
    await session.namesLoaded()
    #expect(session.schema == SQLSchema(tables: ["people"], columns: ["people": ["id", "name"]]))
}

@Test @MainActor func onlySchemaStatementsLoadNamesAgain() async {
    let fake = FakeMaria()
    let session = await connectedSession(fake)
    await session.namesLoaded()
    await session.run(sql: "SELECT 1", selection: start)
    await session.namesLoaded()
    #expect(fake.log.withLock { $0.columnLoads } == 1)
    await session.run(sql: "-- new\ncreate table x (a int)", selection: start)
    await session.namesLoaded()
    #expect(fake.log.withLock { $0.columnLoads } == 2)
}

@Test @MainActor func failedNameLoadIsQuiet() async {
    let fake = FakeMaria()
    fake.columnsHook.withLock { $0 = { _ in throw CoreError.Database(message: "no") } }
    let session = await connectedSession(fake)
    await session.namesLoaded()
    #expect(session.errorMessage == nil && session.state == .ready)
    #expect(session.schema.tables == ["people"] && session.schema.columns.isEmpty)
}

@Test @MainActor func namesOfTheLeftDatabaseAreDropped() async {
    let fake = FakeMaria()
    let (gate, release) = AsyncStream.makeStream(of: Void.self)
    fake.columnsHook.withLock {
        $0 = { database in
            if database == "shop" { for await _ in gate { break } }
            return [TableColumns(table: "people", columns: [database])]
        }
    }
    let session = await connectedSession(fake)
    let first = session.namesTask
    await session.select(database: "information_schema")
    await session.namesLoaded()
    release.yield()
    await first?.value
    #expect(session.schema.columns == ["people": ["information_schema"]])
}

@Test func highlightsByKindInUTF16() {
    let found = highlights("SELECT 'é', 12 -- x")
    #expect(found.map(\.style) == [.keyword, .string, .number, .comment])
    #expect(found.map(\.range) == [NSRange(location: 0, length: 6), NSRange(location: 7, length: 3),
                                   NSRange(location: 12, length: 2), NSRange(location: 15, length: 4)])
}
