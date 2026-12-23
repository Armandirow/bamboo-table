@preconcurrency import BambooCore
import Foundation

/// What Claude can do with a database: look and read.
public protocol DatabaseTools: Sendable {
    func tables() async throws -> String
    func describe(table: String) async throws -> String
    func run(sql: String) async throws -> QueryResult
    func cancel() async
    func close() async
}

/// A read refused before it reaches the server.
struct ToolRefusal: LocalizedError {
    let errorDescription: String?
}

/// A MariaDB connection of Claude's own, so that the tab's is left alone.
public actor MariaTools: DatabaseTools {
    private let config: MariaConfig
    private let connector: MariaConnector
    private let database: @MainActor @Sendable () -> String?
    private var service: (any MariaService)?
    private var used: String?

    public init(config: MariaConfig, connector: @escaping MariaConnector,
                database: @escaping @MainActor @Sendable () -> String?) {
        self.config = config
        self.connector = connector
        self.database = database
    }

    /// The connection, on the database the tab is looking at.
    private func connected() async throws -> (any MariaService, String) {
        if service == nil { service = try await connector(config) }
        let service = service!
        guard let name = await database() ?? config.database, !name.isEmpty else {
            throw ToolRefusal(errorDescription: "No database is chosen in the tab.")
        }
        if used != name {
            _ = try await service.run("USE `\(name.replacingOccurrences(of: "`", with: "``"))`", access: .readWrite)
            used = name
        }
        return (service, name)
    }

    public func tables() async throws -> String {
        let (service, name) = try await connected()
        let tables = try await service.tables(name)
        return "Database \(name):\n" + tables.map { table in
            table.name + (table.kind == .view ? " (view)" : table.approxRows.map { " (about \($0) rows)" } ?? "")
        }.joined(separator: "\n")
    }

    public func describe(table: String) async throws -> String {
        let (service, name) = try await connected()
        let structure = try await service.structure(database: name, table: table)
        let columns = structure.columns.map {
            "\($0.name) \($0.typeName)\($0.nullable ? "" : " not null") \($0.extra)"
        }
        let indexes = structure.indexes.map {
            "\($0.unique ? "unique index" : "index") \($0.name) (\($0.columns.joined(separator: ", ")))"
        }
        return (columns + indexes).joined(separator: "\n")
    }

    public func run(sql: String) async throws -> QueryResult {
        // A read-only transaction still lets KILL and SET GLOBAL through, so the statement is checked too.
        guard classify(sql: sql) == .read else {
            throw ToolRefusal(errorDescription: "Only a single statement that reads can be run.")
        }
        let (service, _) = try await connected()
        return try await service.run("SET STATEMENT max_statement_time = 30 FOR \(sql)", access: .readOnly)
    }

    public func cancel() async { await service?.cancel() }

    public func close() async {
        await service?.close()
        service = nil
        used = nil
    }
}

/// The same for ClickHouse, where the core checks every statement.
public actor ClickHouseTools: DatabaseTools {
    private let config: ClickHouseConfig
    private let connector: ClickHouseConnector
    private var service: (any ClickHouseService)?
    private var running: String?

    public init(config: ClickHouseConfig, connector: @escaping ClickHouseConnector) {
        self.config = config
        self.connector = connector
    }

    private func connected() async throws -> any ClickHouseService {
        if service == nil { service = try await connector(config) }
        return service!
    }

    public func tables() async throws -> String {
        try await connected().tables().map { table in
            "\(table.database).\(table.name) \(table.engine)\(table.rows.map { " (\($0) rows)" } ?? "")"
        }.joined(separator: "\n")
    }

    public func describe(table: String) async throws -> String {
        let service = try await connected()
        let parts = table.split(separator: ".", maxSplits: 1).map(String.init)
        let database = parts.count == 2 ? parts[0] : config.database ?? "default"
        let columns = try await service.columns(database: database, table: parts.last ?? table)
        guard !columns.isEmpty else { throw ToolRefusal(errorDescription: "There is no table \(table).") }
        return columns.map { "\($0.name) \($0.kind)\($0.key ? " (sorting key)" : "")" }.joined(separator: "\n")
    }

    public func run(sql: String) async throws -> QueryResult {
        let service = try await connected()
        let id = UUID().uuidString
        running = id
        defer { running = nil }
        let answer = try await service.query(sql: sql, id: id)
        return QueryResult(columns: answer.columns, rows: answer.rows, capped: answer.capped, affectedRows: 0,
                           elapsedMs: answer.elapsedMs, target: .readOnly(reason: ""))
    }

    public func cancel() async {
        if let running { service?.cancel(id: running) }
    }

    public func close() async {
        await cancel()
        await service?.close()
        service = nil
    }
}
