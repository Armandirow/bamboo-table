@preconcurrency import BambooCore
import Foundation

/// What Claude can do with a database: look, read and, where it can, change what the user accepts.
public protocol DatabaseTools: Sendable {
    var canChange: Bool { get }
    /// Where a statement proposed now would run, for the user to know what they accept.
    @MainActor var place: String? { get }
    /// Runs one statement the user has accepted, once, on the place they were shown. Never one that removes data.
    func change(sql: String, on place: String?) async throws -> QueryResult
    func tables() async throws -> String
    func describe(table: String) async throws -> String
    func run(sql: String, on place: String?) async throws -> QueryResult
    /// Whether closing the connection would undo something. Yes when in doubt.
    func holdsTransaction() async -> Bool
    func cancel() async
    func close() async
}

/// A read refused before it reaches the server.
struct ToolRefusal: LocalizedError {
    let errorDescription: String?
}

/// Removing data is for the user alone. The words are enough to refuse, wherever they stand: better one
/// harmless statement too many.
func removalRefusal(_ sql: String) -> ToolRefusal? {
    guard namesRemoval(sql: sql) || reviewSql(sql: sql).kind == .removal else { return nil }
    return ToolRefusal(errorDescription:
        "Removing data is never run from here. Write the SQL in a ```sql block for the user to run.")
}

/// Why a statement cannot be proposed as a change, if it cannot.
func changeRefusal(_ sql: String) -> ToolRefusal? {
    if let refusal = removalRefusal(sql) { return refusal }
    if namesDynamicSql(sql: sql) {
        return ToolRefusal(errorDescription: "PREPARE and EXECUTE are never run from here. Write the statement itself.")
    }
    if splitStatements(sql: sql).count != 1 { return ToolRefusal(errorDescription: "Only a single statement can be run.") }
    if reviewSql(sql: sql).kind == .read { return ToolRefusal(errorDescription: "This only reads: use run_query.") }
    if usedDatabase(sql: sql) != nil {
        return ToolRefusal(errorDescription: "The database is the one the tab shows. Qualify the table's name instead.")
    }
    return lockRefusal(sql)
}

/// Locks would hold up the server's writers, and a named one outlasts the statement.
func lockRefusal(_ sql: String) -> ToolRefusal? {
    guard sql.firstMatch(of: /(?i)\b(lock|get_lock)\b/) != nil else { return nil }
    return ToolRefusal(errorDescription: "Statements that take locks are not run.")
}

/// A list too long for Claude to take in is cut, rather than lost.
func clipped(_ text: String) -> String {
    let limit = 40_000
    guard text.count > limit else { return text }
    return text.prefix(limit) + "\n… the list is cut. Query information_schema or system.tables with a filter for the rest."
}

/// A MariaDB connection of Claude's own, so that the tab's is left alone.
public actor MariaTools: DatabaseTools {
    private let config: MariaConfig
    private let connector: MariaConnector
    private let database: @MainActor @Sendable () -> String?
    private var service: (any MariaService)?
    private var used: String?
    private var cancels = 0
    private var running = false

    public init(config: MariaConfig, connector: @escaping MariaConnector,
                database: @escaping @MainActor @Sendable () -> String?) {
        self.config = config
        self.connector = connector
        self.database = database
    }

    @MainActor public var place: String? { database() ?? config.database }

    /// Runs on the connection, on that database or the one the tab is looking at. A lost connection is opened
    /// again next time.
    private func connected<T: Sendable>(on place: String? = nil, _ work: (any MariaService, String) async throws -> T) async throws -> T {
        do {
            if service == nil { service = try await connector(config) }
            let service = service!
            var name = place ?? ""
            if name.isEmpty { name = await self.place ?? "" }
            guard !name.isEmpty else {
                throw ToolRefusal(errorDescription: "No database is chosen in the tab.")
            }
            if used != name {
                _ = try await service.run("USE `\(name.replacingOccurrences(of: "`", with: "``"))`", access: .readWrite)
                used = name
            }
            return try await work(service, name)
        } catch CoreError.ConnectionLost(let message) {
            await close()
            throw CoreError.ConnectionLost(message: message)
        } catch CoreError.Unreachable(let message) {
            await close()
            throw CoreError.Unreachable(message: message)
        }
    }

    public func tables() async throws -> String {
        try await connected { service, name in
            let tables = try await service.tables(name)
            return clipped("Database \(name):\n" + tables.map { table in
                table.name + (table.kind == .view ? " (view)" : table.approxRows.map { " (about \($0) rows)" } ?? "")
            }.joined(separator: "\n"))
        }
    }

    public func describe(table: String) async throws -> String {
        try await connected { service, name in
            let structure = try await service.structure(database: name, table: table)
            let columns = structure.columns.map {
                "\($0.name) \($0.typeName)\($0.nullable ? "" : " not null") \($0.extra)"
            }
            let indexes = structure.indexes.map {
                "\($0.unique ? "unique index" : "index") \($0.name) (\($0.columns.joined(separator: ", ")))"
            }
            return clipped((columns + indexes).joined(separator: "\n"))
        }
    }

    public nonisolated var canChange: Bool { true }

    public func change(sql: String, on place: String?) async throws -> QueryResult {
        if let refusal = changeRefusal(sql) { throw refusal }
        return try await send(sql, on: place, access: .readWrite)
    }

    public func run(sql: String, on place: String?) async throws -> QueryResult {
        if let refusal = removalRefusal(sql) { throw refusal }
        // A read-only transaction still lets KILL and SET GLOBAL through, so the statement is checked too.
        guard classify(sql: sql) == .read else {
            throw ToolRefusal(errorDescription: "Only a single statement that reads can be run.")
        }
        if let refusal = lockRefusal(sql) { throw refusal }
        return try await send("SET STATEMENT max_statement_time = 30 FOR \(sql)", on: place, access: .readOnly)
    }

    private func send(_ sql: String, on place: String?, access: Access) async throws -> QueryResult {
        let asked = cancels
        return try await connected(on: place) { service, _ in
            // Stopped while connecting: there was nothing to kill yet, so do not start.
            guard asked == cancels else { throw ToolRefusal(errorDescription: "Cancelled.") }
            running = true
            defer { running = false }
            return try await service.run(sql, access: access)
        }
    }

    public func cancel() async {
        cancels += 1
        // One that fails leaves the query to its time limit.
        if running { try? await service?.cancel() }
    }

    public func holdsTransaction() async -> Bool {
        guard let service else { return false }
        return (try? await service.holdsTransaction()) ?? true
    }

    public func close() async {
        let closing = service
        service = nil
        used = nil
        await closing?.close()
    }
}

/// The same for ClickHouse, where the core checks every statement.
public actor ClickHouseTools: DatabaseTools {
    private let config: ClickHouseConfig
    private let connector: ClickHouseConnector
    private var service: (any ClickHouseService)?
    private var running: String?
    private var cancels = 0

    public init(config: ClickHouseConfig, connector: @escaping ClickHouseConnector) {
        self.config = config
        self.connector = connector
    }

    private func connected() async throws -> any ClickHouseService {
        if service == nil { service = try await connector(config) }
        return service!
    }

    public func tables() async throws -> String {
        clipped(try await connected().tables().map { table in
            "\(table.database).\(table.name) \(table.engine)\(table.rows.map { " (\($0) rows)" } ?? "")"
        }.joined(separator: "\n"))
    }

    public func describe(table: String) async throws -> String {
        let service = try await connected()
        let parts = table.split(separator: ".", maxSplits: 1).map(String.init)
        let database = parts.count == 2 ? parts[0] : config.database ?? "default"
        let columns = try await service.columns(database: database, table: parts.last ?? table)
        guard !columns.isEmpty else { throw ToolRefusal(errorDescription: "There is no table \(table).") }
        return clipped(columns.map { "\($0.name) \($0.kind)\($0.key ? " (sorting key)" : "")" }.joined(separator: "\n"))
    }

    public nonisolated var canChange: Bool { false }

    @MainActor public var place: String? { config.database }

    public func holdsTransaction() async -> Bool { false }

    public func change(sql: String, on place: String?) async throws -> QueryResult {
        throw ToolRefusal(errorDescription: "ClickHouse is read only here.")
    }

    public func run(sql: String, on place: String?) async throws -> QueryResult {
        if let refusal = removalRefusal(sql) { throw refusal }
        let asked = cancels
        let service = try await connected()
        guard asked == cancels else { throw ToolRefusal(errorDescription: "Cancelled.") }
        // Elsewhere a table function could send what Claude has read to another server.
        guard service.confined else {
            throw ToolRefusal(errorDescription: "This account is not limited to readonly=1 (its profile says "
                + "readonly=2), so queries from Claude are not run. Write the SQL for the user to run.")
        }
        let id = UUID().uuidString
        running = id
        defer { running = nil }
        let answer = try await service.query(sql: sql, id: id)
        return QueryResult(columns: answer.columns, rows: answer.rows, capped: answer.capped, affectedRows: 0,
                           elapsedMs: answer.elapsedMs, target: .readOnly(reason: ""))
    }

    public func cancel() async {
        cancels += 1
        if let running { service?.cancel(id: running) }
    }

    public func close() async {
        await cancel()
        await service?.close()
        service = nil
    }
}
