import AppKit
import BambooCore
import BambooKit
import SwiftUI
import Testing
@testable import BambooTable

private struct StubClickHouse: ClickHouseService {
    var confined: Bool { true }
    func tables() async throws -> [ChTable] {
        [ChTable(database: "default", name: "events", engine: "MergeTree", rows: 3, bytes: 2048)]
    }
    func columns(database: String, table: String) async throws -> [ChColumn] { [] }
    func query(sql: String, id: String) async throws -> ChAnswer {
        ChAnswer(columns: [ResultColumn(name: "country", typeName: "String", source: nil),
                           ResultColumn(name: "visits", typeName: "UInt64", source: nil)],
                 rows: [[.text(value: "Portugal", truncated: false), .text(value: "42", truncated: false)]],
                 capped: false, elapsedMs: 7, rowsRead: 9, bytesRead: 100)
    }
    func cancel(id: String) {}
    func close() async {}
}

/// Choosing a table shows its rows; a query's result shows with its statistics, and as a chart.
@Test @MainActor func clickHouseTabShowsTablesRowsAndAChart() async throws {
    let store = WorkspaceStore(url: FileManager.default.temporaryDirectory.appending(path: "ch-\(UUID()).json"))
    let model = AppModel(store: store, secrets: InMemorySecretStore())
    let connection = Connection(groupID: UUID(), name: "c", engine: .clickhouse, host: "h", port: 8123)
    let session = ClickHouseTabSession(config: clickHouseConfig(connection, password: nil), connector: { _ in StubClickHouse() },
                                       levels: { ConfirmationLevels(reads: .none, changes: .none) })
    await session.connect()
    await session.select(table: "events")

    let host = NSHostingView(rootView: ClickHouseTabView(session: session, tabID: UUID()).environment(model))
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 960, height: 720), styleMask: [.titled],
                          backing: .buffered, defer: false)
    window.contentView = host
    settle()
    var text = try drawnText(in: host).joined(separator: "\n")
    for expected in ["events", "MergeTree", "Portugal", "Page 1"] {
        #expect(text.contains(expected), "\(expected) in:\n\(text)")
    }

    session.view = .query
    await session.run(sql: "SELECT 1", selection: NSRange())
    settle()
    text = try drawnText(in: host).joined(separator: "\n")
    #expect(text.contains("read 9 rows"), "\(text)")
    session.showsChart = true
    settle()
    text = try drawnText(in: host).joined(separator: "\n")
    #expect(text.contains("by country") && text.contains("visits"), "\(text)")
}

/// A month of dates: only a few are written, and in full.
@Test @MainActor func chartDatesStayReadable() throws {
    let rows = (1...21).map { day in
        [Cell.text(value: String(format: "2026-12-%02d", day), truncated: false),
         .text(value: "\(day)", truncated: false)]
    }
    let result = ChAnswer(columns: [ResultColumn(name: "day", typeName: "Date", source: nil),
                                    ResultColumn(name: "n", typeName: "UInt64", source: nil)],
                          rows: rows, capped: false, elapsedMs: 1, rowsRead: 21, bytesRead: 1)
    let host = NSHostingView(rootView: ResultChart(result: result))
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 620, height: 320), styleMask: [.titled],
                          backing: .buffered, defer: false)
    window.contentView = host
    settle()
    let text = try drawnText(in: host).joined(separator: " ")
    #expect(text.contains("2026-12-01"), "\(text)")
}
