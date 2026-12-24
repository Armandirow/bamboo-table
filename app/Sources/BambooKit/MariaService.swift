@preconcurrency import BambooCore
import Foundation

/// A finished result, with whether and how its rows can be edited.
public struct QueryResult: Sendable {
    public var columns: [ResultColumn]
    public var rows: [[Cell]]
    public var capped: Bool
    public var affectedRows: UInt64
    public var elapsedMs: UInt64
    public var target: EditTarget

    public init(columns: [ResultColumn], rows: [[Cell]], capped: Bool, affectedRows: UInt64,
                elapsedMs: UInt64, target: EditTarget) {
        self.columns = columns
        self.rows = rows
        self.capped = capped
        self.affectedRows = affectedRows
        self.elapsedMs = elapsedMs
        self.target = target
    }
}

/// What a tab needs from a MariaDB connection.
public protocol MariaService: Sendable {
    func databases() async throws -> [String]
    func tables(_ database: String) async throws -> [TableInfo]
    func structure(database: String, table: String) async throws -> TableStructure
    func columns(_ database: String) async throws -> [TableColumns]
    func run(_ sql: String, access: Access) async throws -> QueryResult
    func browse(database: String, table: String, filter: String?, sort: Sort?, offset: Int) async throws -> QueryResult
    func count(database: String, table: String, filter: String?) async throws -> UInt64
    /// Whether a transaction is open, which closing the connection would undo.
    func holdsTransaction() async throws -> Bool
    func cancel() async throws
    func apply(_ changes: [RowChange]) async throws
    func close() async
}

public typealias MariaConnector = @Sendable (MariaConfig) async throws -> any MariaService

/// The real thing, backed by the Rust core.
public struct RustMaria: MariaService {
    private let session: MariaSession

    public static let connect: MariaConnector = { config in
        RustMaria(session: try await MariaSession.connect(config: config))
    }

    public func databases() async throws -> [String] { try await session.databases() }

    public func tables(_ database: String) async throws -> [TableInfo] {
        try await session.tables(database: database)
    }

    public func structure(database: String, table: String) async throws -> TableStructure {
        try await session.structure(database: database, table: table)
    }

    public func columns(_ database: String) async throws -> [TableColumns] {
        try await session.columns(database: database)
    }

    public func run(_ sql: String, access: Access) async throws -> QueryResult {
        try await value(of: session.run(sql: sql, access: access))
    }

    public func browse(database: String, table: String, filter: String?, sort: Sort?,
                       offset: Int) async throws -> QueryResult {
        try await value(of: session.browse(database: database, table: table, filter: filter, sort: sort,
                                           offset: UInt64(offset)))
    }

    public func count(database: String, table: String, filter: String?) async throws -> UInt64 {
        try await session.count(database: database, table: table, filter: filter)
    }

    public func holdsTransaction() async throws -> Bool {
        let answer = try await session.run(sql: "SELECT @@in_transaction", access: .readWrite)
        return answer.rows(offset: 0, limit: 1).first?.first != .text(value: "0", truncated: false)
    }

    public func cancel() async throws { try await session.cancel() }

    public func apply(_ changes: [RowChange]) async throws {
        _ = try await session.apply(changes: changes)
    }

    public func close() async { await session.close() }

    private func value(of result: ResultSet) async throws -> QueryResult {
        let columns = result.columns()
        let target: EditTarget
        if columns.isEmpty {
            target = .readOnly(reason: "The statement returned no rows.")
        } else {
            target = try await session.editTarget(result: result)
        }
        return QueryResult(columns: columns, rows: result.rows(offset: 0, limit: result.rowCount()),
                           capped: result.capped(), affectedRows: result.affectedRows(),
                           elapsedMs: result.elapsedMs(), target: target)
    }
}

public func mariaConfig(_ connection: Connection, password: String?) -> MariaConfig {
    return MariaConfig(host: connection.host, port: UInt16(exactly: connection.port) ?? 0,
                       user: connection.user ?? "", password: password, database: connection.database,
                       tls: connection.usesTLS, tunnel: tunnelConfig(connection))
}

/// Text to show for a failure.
public func message(of error: any Error) -> String {
    switch error {
    case let error as CoreError:
        switch error {
        case .Unreachable(let message): "Unreachable: \(message)"
        case .Timeout: "No answer from the server in time."
        case .InvalidInput(let message), .Auth(let message), .Database(let message), .Conflict(let message): message
        case .ConnectionLost(let message): "Connection lost: \(message)"
        case .Tunnel(let message): "SSH tunnel: \(message)"
        }
    default:
        error.localizedDescription
    }
}
