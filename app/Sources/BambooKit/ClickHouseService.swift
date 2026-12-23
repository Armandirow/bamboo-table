@preconcurrency import BambooCore
import Foundation

/// What a tab needs from a ClickHouse server. Everything here only reads.
public protocol ClickHouseService: Sendable {
    /// Whether statements cannot reach beyond the server.
    var confined: Bool { get }
    func tables() async throws -> [ChTable]
    func columns(database: String, table: String) async throws -> [ChColumn]
    func query(sql: String, id: String) async throws -> ChAnswer
    func cancel(id: String)
    func close() async
}

public typealias ClickHouseConnector = @Sendable (ClickHouseConfig) async throws -> any ClickHouseService

/// The real thing, backed by the Rust core.
public struct RustClickHouse: ClickHouseService {
    private let session: ClickHouseSession

    public static let connect: ClickHouseConnector = { config in
        RustClickHouse(session: try await ClickHouseSession.connect(config: config))
    }

    public var confined: Bool { session.confined() }

    public func tables() async throws -> [ChTable] { try await session.tables() }

    public func columns(database: String, table: String) async throws -> [ChColumn] {
        try await session.columns(database: database, table: table)
    }

    public func query(sql: String, id: String) async throws -> ChAnswer { try await session.query(sql: sql, id: id) }
    public func cancel(id: String) { session.cancel(id: id) }
    public func close() async {}
}

public func clickHouseConfig(_ connection: Connection, password: String?) -> ClickHouseConfig {
    ClickHouseConfig(host: connection.host, port: UInt16(exactly: connection.port) ?? 0, user: connection.user,
                     password: password, database: connection.database, tls: connection.usesTLS,
                     tunnel: tunnelConfig(connection))
}

/// A result's numbers against its labels.
public struct ChartData: Equatable, Sendable {
    public struct Point: Equatable, Sendable {
        public let x: String
        public let y: Double
    }

    public static let limit = 500
    public let label: String
    public let value: String
    /// The columns that could be charted.
    public let values: [String]
    /// The labels are dates or times, so a line says more than bars.
    public let overTime: Bool
    public let points: [Point]
}

/// Labels from the first column that is not a number (else the first), values from `value` or the first number.
/// Nil when there is nothing to chart.
public func chartData(columns: [ResultColumn], rows: [[Cell]], value: String?) -> ChartData? {
    let numbers = columns.indices.filter { isNumericType(columns[$0].typeName) }
    let label = columns.indices.first { !numbers.contains($0) } ?? 0
    let values = numbers.filter { $0 != label }
    guard let y = values.first(where: { columns[$0].name == value }) ?? values.first else { return nil }
    var points: [ChartData.Point] = []
    for row in rows where row.indices.contains(y) && row.indices.contains(label) {
        guard case .text(let text, _) = row[y], let number = Double(text), number.isFinite else { continue }
        let x = if case .text(let text, _) = row[label] { text } else { "NULL" }
        points.append(ChartData.Point(x: x, y: number))
        if points.count == ChartData.limit { break }
    }
    guard !points.isEmpty else { return nil }
    return ChartData(label: columns[label].name, value: columns[y].name, values: values.map { columns[$0].name },
                     overTime: unwrapped(columns[label].typeName).hasPrefix("Date"), points: points)
}

/// The type inside `Nullable(…)` and `LowCardinality(…)`.
private func unwrapped(_ type: String) -> Substring {
    var type = Substring(type)
    for wrapper in ["LowCardinality(", "Nullable("] where type.hasPrefix(wrapper) {
        type = type.dropFirst(wrapper.count).dropLast()
    }
    return type
}

/// ClickHouse's number types; MariaDB's are listed in the copy formats.
func isNumericType(_ type: String) -> Bool {
    let type = unwrapped(type)
    return ["Int", "UInt", "Float", "Decimal"].contains { type.hasPrefix($0) } && !type.hasPrefix("Interval")
}
