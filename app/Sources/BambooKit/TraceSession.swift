@preconcurrency import BambooCore
import Foundation
import Observation

/// A connection that Trace looks in, and how to open it.
struct TraceSource: Sendable {
    enum Server: Sendable {
        case mariadb(@Sendable () async throws -> any MariaService)
        case clickhouse(@Sendable () async throws -> any ClickHouseService)
        case redis(@Sendable () async throws -> any RedisService)
    }

    let connection: Connection
    let server: Server

    init(_ connection: Connection, _ server: Server) {
        self.connection = connection
        self.server = server
    }

    /// Redis is searched by job id, the others only where the user said ids are.
    var isSearchable: Bool {
        if case .redis = server { true } else { connection.hints?.traced.isEmpty == false }
    }
}

/// Rows of one table that hold a traced value.
public struct TraceRows: Identifiable, Sendable {
    public let id = UUID()
    public let connection: Connection
    public let table: String
    public let column: String
    public let value: String
    public let columns: [ResultColumn]
    public let rows: [[Cell]]
    /// There were more rows than are kept.
    public let hasMore: Bool
}

public struct TraceJob: Identifiable, Sendable {
    public let id = UUID()
    public let connection: Connection
    public let queue: String
    public let job: JobDetail
}

/// Something that was not searched, and why.
public struct TraceNote: Identifiable, Sendable {
    public let id = UUID()
    public let connection: Connection
    public let text: String
}

/// Follows one id through the connections of a group. It only reads, and keeps no connection between searches.
@MainActor @Observable
public final class TraceSession: LiveSession {
    static let rowsPerTable = 20
    /// Other ids found on the way that are searched too, for each connection.
    static let valuesFollowed = 10
    static let secondsPerTable = 10

    public private(set) var rows: [TraceRows] = []
    public private(set) var jobs: [TraceJob] = []
    public private(set) var notes: [TraceNote] = []
    public private(set) var isSearching = false
    /// What the results are for.
    public private(set) var searched: String?

    public var searchedNames: [String] { sources.filter(\.isSearchable).map(\.connection.name) }
    /// Whether some table can be searched, and not just queues.
    public var searchesTables: Bool { sources.contains { $0.connection.hints?.traced.isEmpty == false } }

    var pendingCount: Int { 0 }
    @ObservationIgnored let idle = IdleClock()
    @ObservationIgnored private let sources: [TraceSource]
    // Bumped when what is wanted changes, so that older searches stop and close.
    @ObservationIgnored private var asked = 0
    @ObservationIgnored private var closers: [UUID: @Sendable () async -> Void] = [:]
    @ObservationIgnored var patience = Duration.seconds(TraceSession.secondsPerTable)

    init(sources: [TraceSource]) { self.sources = sources }

    func sleep() async {}

    public func close() async {
        asked += 1
        isSearching = false
        await stop()
    }

    private func stop() async {
        let open = closers.values
        closers = [:]
        for close in open { await close() }
    }

    public func search(_ text: String) async {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return }
        asked += 1
        let asked = asked
        (rows, jobs, notes, searched, isSearching) = ([], [], [], value, true)
        await stop()
        guard asked == self.asked else { return }
        let looks = sources.filter(\.isSearchable).map { source in Task { await look(in: source, for: value, asked) } }
        for look in looks { await look.value }
        if asked == self.asked { isSearching = false }
    }

    private func note(_ source: TraceSource, _ text: String, _ asked: Int) {
        if asked == self.asked { notes.append(TraceNote(connection: source.connection, text: text)) }
    }

    private func look(in source: TraceSource, for value: String, _ asked: Int) async {
        do {
            switch source.server {
            case .mariadb(let connect):
                let service = try await connect()
                try await using(asked, close: {
                    try? await service.cancel()
                    await service.close()
                }, done: { await service.close() }) {
                    try await search(service, source, value, asked)
                }
            case .clickhouse(let connect):
                let service = try await connect()
                try await using(asked, close: { await service.close() }, done: { await service.close() }) {
                    try await search(service, source, value, asked)
                }
            case .redis(let connect):
                let service = try await connect()
                try await using(asked, close: { await service.close() }, done: { await service.close() }) {
                    try await search(service, source, value, asked)
                }
            }
        } catch {
            note(source, message(of: error), asked)
        }
    }

    /// Closes the connection when the work ends, or as soon as the search is no longer wanted.
    private func using(_ asked: Int, close: @escaping @Sendable () async -> Void, done: () async -> Void,
                       _ work: () async throws -> Void) async throws {
        guard asked == self.asked else { return await done() }
        let id = UUID()
        closers[id] = close
        let result: Result<Void, any Error>
        do { result = .success(try await work()) } catch { result = .failure(error) }
        // Gone when it was closed from outside.
        if closers.removeValue(forKey: id) != nil { await done() }
        try result.get()
    }

    // MARK: Tables

    /// A column that can hold the ids, as the server describes it.
    private struct Place {
        let database: String
        let table: String
        let column: String
        let type: String
        var name: String { "\(database).\(table)" }
    }

    /// Searches the value everywhere, then each other id found in the rows, in the columns of the same name.
    private func follow(_ value: String, in places: [Place], hints: DataHints, _ asked: Int,
                        read: (Place, String) async throws -> TraceRows?) async throws {
        var waiting: [(column: String?, value: String)] = [(nil, value)]
        var seen: Set<String> = [value]
        // A row can hold several traced ids; it is listed once.
        var listed: [String: [[Cell]]] = [:]
        while !waiting.isEmpty {
            let (column, value) = waiting.removeFirst()
            for place in places where column == nil || place.column.lowercased() == column {
                guard asked == self.asked else { return }
                guard let answer = try await read(place, value), asked == self.asked else { continue }
                let new = answer.rows.filter { listed[place.name]?.contains($0) != true }
                guard !new.isEmpty else { continue }
                listed[place.name, default: []] += new
                let found = TraceRows(connection: answer.connection, table: answer.table, column: answer.column,
                                      value: answer.value, columns: answer.columns, rows: new, hasMore: answer.hasMore)
                rows.append(found)
                for (index, other) in found.columns.enumerated() where hints.traces(column: other.name, table: found.table) {
                    for row in found.rows {
                        guard case .text(let next, false) = row[index], !next.isEmpty, seen.count <= Self.valuesFollowed,
                              seen.insert(next).inserted else { continue }
                        waiting.append((other.name.lowercased(), next))
                    }
                }
            }
        }
    }

    /// Nil when nothing was found.
    private func found(_ source: TraceSource, _ table: String, _ place: Place, _ value: String,
                       _ columns: [ResultColumn], _ rows: [[Cell]]) -> TraceRows? {
        rows.isEmpty ? nil : TraceRows(connection: source.connection, table: table, column: place.column, value: value,
                                       columns: columns, rows: Array(rows.prefix(Self.rowsPerTable)),
                                       hasMore: rows.count > Self.rowsPerTable)
    }

    /// The names to ask the server about: `userId` for both `userId` and `orders.userId`.
    private func columnNames(_ hints: DataHints) -> [String] {
        Set(hints.traced.map { $0.split(separator: ".").last.map(String.init) ?? $0 }).sorted()
    }

    private func texts(_ row: [Cell]) -> [String] {
        row.map { if case .text(let value, _) = $0 { value } else { "" } }
    }

    private func search(_ service: any MariaService, _ source: TraceSource, _ value: String, _ asked: Int) async throws {
        let hints = source.connection.hints ?? DataHints()
        let names = columnNames(hints).map(mariaText).joined(separator: ", ")
        let scope = source.connection.database.map { "= \(mariaText($0))" }
            ?? "NOT IN ('information_schema', 'performance_schema', 'mysql', 'sys')"
        let columns = try await service.run("""
            SELECT TABLE_SCHEMA, TABLE_NAME, COLUMN_NAME, DATA_TYPE FROM information_schema.COLUMNS \
            WHERE TABLE_SCHEMA \(scope) AND COLUMN_NAME IN (\(names)) ORDER BY TABLE_SCHEMA, TABLE_NAME, ORDINAL_POSITION
            """, access: .readOnly)
        let indexes = try await service.run("""
            SELECT TABLE_SCHEMA, TABLE_NAME, COLUMN_NAME FROM information_schema.STATISTICS \
            WHERE TABLE_SCHEMA \(scope) AND COLUMN_NAME IN (\(names)) AND SEQ_IN_INDEX = 1
            """, access: .readOnly)
        let indexed = Set(indexes.rows.map { texts($0).prefix(3).joined(separator: "\n") })
        var places: [Place] = [], slow: [String] = []
        for row in columns.rows.map(texts) where row.count == 4 && hints.traces(column: row[2], table: row[1]) {
            // Reading a whole table to find one id could weigh on a live server.
            if indexed.contains(row.prefix(3).joined(separator: "\n")) {
                places.append(Place(database: row[0], table: row[1], column: row[2], type: row[3].lowercased()))
            } else {
                slow.append("\(row[1]).\(row[2])")
            }
        }
        if !slow.isEmpty { note(source, "Not searched, as no index starts with it: \(slow.joined(separator: ", "))", asked) }
        if places.isEmpty, slow.isEmpty { note(source, "No table has the traced columns.", asked) }
        try await follow(value, in: places, hints: hints, asked) { place, value in
            guard Self.canHold(value, mariaType: place.type) else { return nil }
            let sql = "SET STATEMENT max_statement_time = \(Self.secondsPerTable) FOR SELECT * FROM "
                + "\(mariaName(place.database)).\(mariaName(place.table)) WHERE "
                + "\(rowFilter(column: place.column, value: value)) LIMIT \(Self.rowsPerTable + 1)"
            do {
                let answer = try await service.run(sql, access: .readOnly)
                return found(source, place.table, place, value, answer.columns, answer.rows)
            } catch CoreError.Database(let reason) {
                note(source, "\(place.name): \(reason)", asked)
                return nil
            }
        }
    }

    /// Compared with a number, the server would read any other text as 0 and find rows that do not hold it.
    nonisolated static func canHold(_ value: String, mariaType type: String) -> Bool {
        switch type {
        case "tinyint", "smallint", "mediumint", "int", "bigint": Int64(value) != nil
        case "uuid": UUID(uuidString: value) != nil
        case "char", "varchar", "tinytext", "text", "mediumtext", "longtext", "enum": true
        default: false
        }
    }

    private func search(_ service: any ClickHouseService, _ source: TraceSource, _ value: String, _ asked: Int) async throws {
        let hints = source.connection.hints ?? DataHints()
        let names = columnNames(hints).map(Self.clickHouseText).joined(separator: ", ")
        // Tables that keep rows: reading a queue engine would take messages out of it.
        let answer = try await service.query(sql: """
            SELECT database, table, name, type FROM system.columns WHERE name IN (\(names)) \
            AND (database, table) IN (SELECT database, name FROM system.tables \
            WHERE engine LIKE '%MergeTree' OR engine IN ('Distributed', 'Memory')) \
            AND database NOT IN ('system', 'INFORMATION_SCHEMA', 'information_schema') ORDER BY database, table, position
            """, id: UUID().uuidString)
        let places = answer.rows.map(texts).filter { row in
            row.count == 4 && (hints.traces(column: row[2], table: row[1])
                               || hints.traces(column: row[2], table: "\(row[0]).\(row[1])"))
        }.map { Place(database: $0[0], table: $0[1], column: $0[2], type: $0[3]) }
        if places.isEmpty { note(source, "No table has the traced columns.", asked) }
        try await follow(value, in: places, hints: hints, asked) { place, value in
            guard let literal = Self.clickHouseLiteral(value, type: place.type) else { return nil }
            func name(_ text: String) -> String {
                "`\(text.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "`", with: "\\`"))`"
            }
            let id = UUID().uuidString
            let late = Task { [patience] in
                try await Task.sleep(for: patience)
                service.cancel(id: id)
                return true
            }
            defer { late.cancel() }
            do {
                let answer = try await service.query(
                    sql: "SELECT * FROM \(name(place.database)).\(name(place.table)) WHERE \(name(place.column)) = \(literal) "
                        + "LIMIT \(Self.rowsPerTable + 1)", id: id)
                return found(source, place.table, place, value, answer.columns, answer.rows)
            } catch CoreError.Database(let reason) {
                note(source, "\(place.name): \(reason == "Cancelled" ? "stopped, it took too long" : reason)", asked)
                return nil
            }
        }
    }

    private nonisolated static func clickHouseText(_ value: String) -> String {
        "'\(value.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "'", with: "\\'"))'"
    }

    /// The value as the column's type takes it. Nil when it cannot hold it.
    nonisolated static func clickHouseLiteral(_ value: String, type: String) -> String? {
        if type.contains("UUID") { return UUID(uuidString: value) == nil ? nil : clickHouseText(value) }
        if type.contains("String"), !type.contains("(String,"), !type.hasPrefix("Array") { return clickHouseText(value) }
        guard type.contains("Int"), !type.hasPrefix("Array"), !type.contains(",") else { return nil }
        return Int64(value).map(String.init)
    }

    // MARK: Jobs

    private func search(_ service: any RedisService, _ source: TraceSource, _ value: String, _ asked: Int) async throws {
        // A job's key is its queue's name and its id, so some ids would name the queue's own keys.
        let own: Set<String> = ["id", "meta", "wait", "waiting", "active", "delayed", "completed", "failed", "paused",
                                "prioritized", "waiting-children", "events", "stalled", "stalled-check", "limiter",
                                "priority", "repeat", "marker", "pc", "de"]
        guard !own.contains(value), !value.contains(":") else { return }
        let prefix = source.connection.queuePrefix ?? "bull"
        var names: Set<String> = []
        var cursor: UInt64 = 0
        repeat {
            let page = try await service.scanQueues(prefix: prefix, cursor: cursor)
            guard asked == self.asked else { return }
            names.formUnion(page.names)
            cursor = page.cursor
        } while cursor != 0
        for name in names.sorted() {
            let job = try await service.job(prefix: prefix, queue: name, id: value)
            guard asked == self.asked else { return }
            if let job { jobs.append(TraceJob(connection: source.connection, queue: name, job: job)) }
        }
    }
}
