import BambooCore
import Foundation
import Synchronization
@testable import BambooKit

/// Records calls and answers from canned data.
final class FakeMaria: MariaService {
    struct Log: Sendable {
        var connects = 0
        var columnLoads = 0
        var closes = 0
        var runs: [(String, Access)] = []
        var browses: [(table: String, filter: String?, sort: Sort?, offset: Int)] = []
        var applied: [[RowChange]] = []
    }

    let log = Mutex(Log())
    let failure = Mutex<CoreError?>(nil)
    /// Answers the column request instead, and may wait or throw.
    let columnsHook = Mutex<(@Sendable (String) async throws -> [TableColumns])?>(nil)
    let result = Mutex(FakeMaria.people)
    /// When set, browsing answers pages of a table this long.
    let tableSize = Mutex<Int?>(nil)

    static let people = QueryResult(
        columns: ["id", "name"].map { ResultColumn(name: $0, typeName: "var_string", source: nil) },
        rows: [[.text(value: "1", truncated: false), .text(value: "one", truncated: false)],
               [.text(value: "2", truncated: false), .null]],
        capped: false, affectedRows: 0, elapsedMs: 1,
        target: .editable(database: "shop", table: "people", key: [0], editable: [true, true]))

    var connector: MariaConnector {
        { [self] _ in
            log.withLock { $0.connects += 1 }
            try check()
            return self
        }
    }

    private func check() throws {
        if let error = failure.withLock({ $0 }) { throw error }
    }

    func databases() async throws -> [String] { try check(); return ["information_schema", "shop"] }
    func tables(_ database: String) async throws -> [TableInfo] {
        try check()
        return [TableInfo(name: "people", kind: .table, engine: "InnoDB", approxRows: 2)]
    }
    func structure(database: String, table: String) async throws -> TableStructure {
        try check()
        return TableStructure(columns: [], indexes: [])
    }
    func columns(_ database: String) async throws -> [TableColumns] {
        log.withLock { $0.columnLoads += 1 }
        try check()
        if let hook = columnsHook.withLock({ $0 }) { return try await hook(database) }
        return [TableColumns(table: "people", columns: ["id", "name"])]
    }
    func run(_ sql: String, access: Access) async throws -> QueryResult {
        log.withLock { $0.runs.append((sql, access)) }
        try check()
        return result.withLock { $0 }
    }
    func browse(database: String, table: String, filter: String?, sort: Sort?, offset: Int) async throws -> QueryResult {
        log.withLock { $0.browses.append((table, filter, sort, offset)) }
        try check()
        var page = result.withLock { $0 }
        if let size = tableSize.withLock({ $0 }) {
            page.rows = Array(repeating: page.rows[0], count: max(0, min(500, size - offset)))
        }
        return page
    }
    func count(database: String, table: String, filter: String?) async throws -> UInt64 {
        try check()
        return UInt64(tableSize.withLock { $0 } ?? result.withLock { $0.rows.count })
    }
    func cancel() async {}
    func apply(_ changes: [RowChange]) async throws {
        try check()
        log.withLock { $0.applied.append(changes) }
    }
    func close() async { log.withLock { $0.closes += 1 } }
}

let testConfig = MariaConfig(host: "h", port: 3306, user: "u", password: nil, database: nil, tls: false, tunnel: nil)

/// `confirms` asks once before changes; `levels` says it in full.
@MainActor func connectedSession(_ fake: FakeMaria, confirms: Bool = false,
                                 levels: ConfirmationLevels? = nil) async -> TabSession {
    let levels = levels ?? ConfirmationLevels(reads: .none, changes: confirms ? .once : .none)
    let session = TabSession(config: testConfig, connector: fake.connector, levels: { levels })
    await session.connect()
    return session
}
