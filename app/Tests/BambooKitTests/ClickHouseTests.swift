import BambooCore
import Foundation
import Synchronization
import Testing
@testable import BambooKit

func chAnswer(_ names: [(String, String)], _ rows: [[String?]]) -> ChAnswer {
    ChAnswer(columns: names.map { ResultColumn(name: $0.0, typeName: $0.1, source: nil) },
             rows: rows.map { $0.map { $0.map { .text(value: $0, truncated: false) } ?? .null } },
             capped: false, elapsedMs: 3, rowsRead: 10, bytesRead: 2048)
}

final class FakeClickHouse: ClickHouseService {
    let calls = Mutex<[String]>([])
    let cancelled = Mutex<[String]>([])
    let failure = Mutex<CoreError?>(nil)
    let hook = Mutex<(@Sendable (String) async throws -> Void)?>(nil)
    let previewRows = Mutex(101)
    let isConfined = Mutex(true)
    var confined: Bool { isConfined.withLock { $0 } }
    let closes = Mutex(0)

    var connector: ClickHouseConnector {
        { [self] _ in
            if let error = failure.withLock({ $0 }) { throw error }
            return self
        }
    }

    private func called(_ call: String) async throws {
        calls.withLock { $0.append(call) }
        if let hook = hook.withLock({ $0 }) { try await hook(call) }
        if let error = failure.withLock({ $0 }) { throw error }
    }

    func tables() async throws -> [ChTable] {
        try await called("tables")
        return [("default", "events"), ("default", "users"), ("other", "logs")].map {
            ChTable(database: $0.0, name: $0.1, engine: "MergeTree", rows: 5, bytes: 100)
        }
    }

    func columns(database: String, table: String) async throws -> [ChColumn] {
        try await called("columns \(database).\(table)")
        return [ChColumn(name: "id", kind: "UInt64", key: true)]
    }

    func query(sql: String, id: String) async throws -> ChAnswer {
        try await called(sql)
        if sql.contains("system.columns") { return chAnswer([("table", "String"), ("name", "String")], [["events", "id"]]) }
        let rows = previewRows.withLock { $0 }
        return chAnswer([("id", "UInt64")], (0..<rows).map { ["\($0)"] })
    }

    func cancel(id: String) { cancelled.withLock { $0.append(id) } }
    func close() async { closes.withLock { $0 += 1 } }
}

@MainActor private func connected(_ fake: FakeClickHouse) async -> ClickHouseTabSession {
    let connection = Connection(groupID: UUID(), name: "c", engine: .clickhouse, host: "h", port: 8123)
    let session = ClickHouseTabSession(config: clickHouseConfig(connection, password: nil), connector: fake.connector,
                                       levels: { ConfirmationLevels(reads: .none, changes: .none) })
    await session.connect()
    return session
}

private func calls(_ fake: FakeClickHouse) -> [String] { fake.calls.withLock { $0 } }

@Test @MainActor func clickHouseListsTablesByNameWithOtherDatabasesQualified() async {
    let session = await connected(FakeClickHouse())
    #expect(session.state == .ready)
    #expect(session.tables.map { session.label($0) } == ["events", "users", "other.logs"])
    session.filter = "LOG"
    #expect(session.shownTables.map(\.name) == ["logs"])
    #expect(session.schema.tables == ["events", "users", "other.logs"])
    #expect(session.schema.columns["events"] == ["id"])
}

@Test @MainActor func clickHousePreviewsSortsAndPages() async {
    let fake = FakeClickHouse()
    let session = await connected(fake)
    await session.select(table: "events")
    #expect(calls(fake).contains("SELECT * FROM `default`.`events` LIMIT 101 OFFSET 0"))
    #expect(session.preview?.rows.count == 100 && session.hasNextPage)
    #expect(session.columns.map(\.name) == ["id"])
    await session.sort(by: "i`d\\")
    await session.sort(by: "i`d\\")
    await session.show(page: 1)
    #expect(calls(fake).contains("SELECT * FROM `default`.`events` ORDER BY `i\\`d\\\\` DESC, _part, _part_offset LIMIT 101 OFFSET 100"))
    fake.previewRows.withLock { $0 = 7 }
    await session.show(page: 2)
    #expect(session.preview?.rows.count == 7 && !session.hasNextPage)
}

@Test @MainActor func clickHouseRunsTheStatementAtTheCursorAndRecordsIt() async {
    let fake = FakeClickHouse()
    let session = await connected(fake)
    var recorded: [String] = []
    session.onRun = { recorded.append($0) }
    await session.run(sql: "SELECT 1;\nSELECT 2", selection: NSRange(location: 12, length: 0))
    #expect(calls(fake).last == "SELECT 2" && recorded == ["SELECT 2"])
    #expect(session.queryResult?.rowsRead == 10 && !session.isRunning)
    fake.failure.withLock { $0 = .Database(message: "Unknown column") }
    await session.run(sql: "SELECT x", selection: NSRange(location: 0, length: 0))
    #expect(session.queryError == "Unknown column" && session.queryResult == nil && session.state == .ready)
}

@Test @MainActor func clickHouseCancelStopsTheQueryAndIgnoresItsAnswer() async {
    let fake = FakeClickHouse()
    let session = await connected(fake)
    let (stream, open) = AsyncStream.makeStream(of: Void.self)
    let (arrived, arrive) = AsyncStream.makeStream(of: Void.self)
    fake.hook.withLock {
        $0 = { call in
            guard call == "SELECT slow" else { return }
            arrive.yield()
            for await _ in stream { break }
            throw CoreError.Database(message: "Cancelled")
        }
    }
    let work = Task { await session.run(sql: "SELECT slow", selection: NSRange()) }
    for await _ in arrived { break }
    #expect(session.isRunning)
    session.cancel()
    session.cancel()
    #expect(session.running?.isStopping == true && fake.cancelled.withLock { $0.count } == 1)
    open.yield()
    await work.value
    #expect(session.queryError == nil && session.queryResult == nil && session.state == .ready)
    #expect(session.wasStopped && !session.isRunning)
    fake.hook.withLock { $0 = nil }
    await session.run(sql: "SELECT 1", selection: NSRange())
    #expect(!session.wasStopped && session.queryResult != nil)
}

@Test @MainActor func clickHouseTabsLiveKeepHistoryAndClose() async throws {
    let fake = FakeClickHouse()
    let model = AppModel(store: temporaryStore(), secrets: InMemorySecretStore(), clickhouse: fake.connector)
    var group = UUID()
    model.mutate { group = $0.addGroup(name: "Local", colorHex: "#6FB35A") }
    let connection = Connection(groupID: group, name: "c", engine: .clickhouse, host: "h", port: 8123)
    model.save(connection, password: "pw")
    var tab = UUID()
    model.mutate { tab = $0.openTab(connection.id)! }
    #expect(await model.testLogin(connection, password: "pw") == "Connected")
    let session = try #require(model.clickHouseSession(for: tab))
    #expect(model.clickHouseSession(for: tab) === session)
    await session.connect()
    await session.run(sql: "SELECT 1", selection: NSRange())
    #expect(model.library[connection: connection.id].history == ["SELECT 1"])
    model.mutate { $0.closeTab(tab) }
    await model.sessionsClosed()
    #expect(fake.closes.withLock { $0 } == 2)
}

@Test func aChartTakesALabelAndTheNumbers() {
    let result = chAnswer([("day", "Date"), ("who", "String"), ("n", "UInt64"), ("p", "Nullable(Float64)")],
                          [["2026-01-01", "a", "3", "1.5"], ["2026-01-02", "b", "4", nil]])
    let chart = chartData(columns: result.columns, rows: result.rows, value: nil)
    #expect(chart?.label == "day" && chart?.value == "n" && chart?.overTime == true)
    #expect(chart?.values == ["n", "p"])
    #expect(chart?.points.map(\.y) == [3, 4])
    let other = chartData(columns: result.columns, rows: result.rows, value: "p")
    #expect(other?.points.map(\.x) == ["2026-01-01"])
    #expect(chartData(columns: [result.columns[1]], rows: [[.null]], value: nil) == nil)
}

@Test func clickHouseNumbersStayNumbersInJSON() {
    let columns = ["UInt64", "Nullable(Decimal(18, 4))", "LowCardinality(String)"].enumerated().map {
        ResultColumn(name: "c\($0.offset)", typeName: $0.element, source: nil)
    }
    let json = copyText(.json, columns: columns,
                        rows: [["1", "2.5", "3"].map { .text(value: $0, truncated: false) }])
    #expect(json.text.contains("\"c0\": 1, \"c1\": 2.5, \"c2\": \"3\""), "\(json.text)")
}

@Test @MainActor func clickHouseSortsMergeTreePagesWithoutTies() async {
    let fake = FakeClickHouse()
    let session = await connected(fake)
    await session.select(table: "events")
    await session.sort(by: "id")
    #expect(calls(fake).contains("SELECT * FROM `default`.`events` ORDER BY `id`, _part, _part_offset LIMIT 101 OFFSET 0"))
}

@Test @MainActor func clickHouseKeepsTheRowsWhenASortFails() async {
    let fake = FakeClickHouse()
    let session = await connected(fake)
    await session.select(table: "events")
    fake.failure.withLock { $0 = .Database(message: "Memory limit exceeded") }
    await session.sort(by: "id")
    #expect(session.errorMessage == "Memory limit exceeded")
    #expect(session.preview?.rows.count == 100 && session.sortColumn == nil && session.hasNextPage)
}

@Test @MainActor func clickHouseCancelsASlowPreview() async {
    let fake = FakeClickHouse()
    let session = await connected(fake)
    await session.select(table: "events")
    let (stream, open) = AsyncStream.makeStream(of: Void.self)
    let (arrived, arrive) = AsyncStream.makeStream(of: Void.self)
    fake.hook.withLock {
        $0 = { call in
            guard call.contains("ORDER BY") else { return }
            arrive.yield()
            for await _ in stream { break }
        }
    }
    let slow = Task { await session.sort(by: "id") }
    for await _ in arrived { break }
    session.cancelPreview()
    #expect(!session.isLoading && fake.cancelled.withLock { !$0.isEmpty })
    open.yield()
    await slow.value
    #expect(session.sortColumn == nil && session.preview?.rows.count == 100)
}
