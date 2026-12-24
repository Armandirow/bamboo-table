import BambooCore
import Foundation
import Synchronization
@testable import BambooKit

/// Records calls and answers from canned data.
final class FakeMaria: MariaService {
    struct Log: Sendable {
        var connects = 0
        var passwords: [String?] = []
        var columnLoads = 0
        var closes = 0
        var cancels = 0
        var runs: [(String, Access)] = []
        var browses: [(table: String, filter: String?, sort: Sort?, offset: Int)] = []
        var applied: [[RowChange]] = []
    }

    let log = Mutex(Log())
    let failure = Mutex<CoreError?>(nil)
    /// Answers the column request instead, and may wait or throw.
    let columnsHook = Mutex<(@Sendable (String) async throws -> [TableColumns])?>(nil)
    let result = Mutex(FakeMaria.people)
    /// Run before a statement or a close is answered, and may wait or throw.
    let runHook = Mutex<(@Sendable (String) async throws -> Void)?>(nil)
    let cancelHook = Mutex<(@Sendable () async throws -> Void)?>(nil)
    let closeHook = Mutex<(@Sendable () async -> Void)?>(nil)
    let tablesHook = Mutex<(@Sendable () async -> Void)?>(nil)
    /// Nil when the server cannot say.
    let inTransaction = Mutex<Bool?>(false)
    /// When set, browsing answers pages of a table this long.
    let tableSize = Mutex<Int?>(nil)

    static let people = QueryResult(
        columns: ["id", "name"].map { ResultColumn(name: $0, typeName: "var_string", source: nil) },
        rows: [[.text(value: "1", truncated: false), .text(value: "one", truncated: false)],
               [.text(value: "2", truncated: false), .null]],
        capped: false, affectedRows: 0, elapsedMs: 1,
        target: .editable(database: "shop", table: "people", key: [0], editable: [true, true]))

    var connector: MariaConnector {
        { [self] config in
            log.withLock { $0.connects += 1; $0.passwords.append(config.password) }
            try check()
            return self
        }
    }

    private func check() throws {
        if let error = failure.withLock({ $0 }) { throw error }
    }

    func databases() async throws -> [String] { try check(); return ["information_schema", "shop"] }
    func tables(_ database: String) async throws -> [TableInfo] {
        if let hook = tablesHook.withLock({ $0 }) { await hook() }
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
        if let hook = runHook.withLock({ $0 }) { try await hook(sql) }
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
    func holdsTransaction() async throws -> Bool {
        guard let answer = inTransaction.withLock({ $0 }) else { throw CoreError.Timeout }
        return answer
    }
    func cancel() async throws {
        log.withLock { $0.cancels += 1 }
        if let hook = cancelHook.withLock({ $0 }) { try await hook() }
    }
    func apply(_ changes: [RowChange]) async throws {
        try check()
        log.withLock { $0.applied.append(changes) }
    }
    func close() async {
        log.withLock { $0.closes += 1 }
        if let hook = closeHook.withLock({ $0 }) { await hook() }
    }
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

/// Something a test holds back, then lets go.
final class Turnstile: Sendable {
    private let arrivals = AsyncStream.makeStream(of: Void.self)
    private let exits = AsyncStream.makeStream(of: Void.self)

    /// Called by what is held back.
    func pass() async {
        arrivals.continuation.yield()
        for await _ in exits.stream { break }
    }
    func reached() async { for await _ in arrivals.stream { break } }
    func open() { exits.continuation.finish() }
}
