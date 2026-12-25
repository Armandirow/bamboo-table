@preconcurrency import BambooCore
import Foundation
import Observation

/// What the right side of a ClickHouse tab shows.
public enum ClickHouseView: Sendable { case data, columns, query }

/// One tab's ClickHouse server and what it is looking at. Nothing here changes the server.
@MainActor @Observable
public final class ClickHouseTabSession: TabConnection {
    public enum State: Equatable {
        case connecting, ready
        case failed(String)
    }

    public static let rowsPerPage = 100

    public let config: ClickHouseConfig
    public private(set) var state = State.connecting {
        didSet { tellLink() }
    }
    /// Set when the connection was opened again after being closed for inactivity.
    public var closedForInactivity = false
    public var view = ClickHouseView.query
    public var errorMessage: String?
    public private(set) var tables: [ChTable] = []
    public var filter = ""
    /// The table being looked at, as `label` names it.
    public private(set) var table: String?
    public private(set) var columns: [ChColumn] = []
    public private(set) var preview: ChAnswer?
    public private(set) var page = 0
    public private(set) var sortColumn: String?
    public private(set) var sortDescending = false
    public private(set) var isLoading = false
    public private(set) var queryResult: ChAnswer?
    public var queryError: String?
    public private(set) var running: RunningQuery?
    public var isRunning: Bool { running != nil }
    /// The last query was killed.
    public private(set) var wasStopped = false
    /// A statement waiting for the user to allow it.
    public private(set) var confirmation: PendingRun?
    public var showsChart = false
    /// The part of the row panel on show.
    public var rowPart = RowPart.details
    public var sidebarShowsSaved = false
    /// Text waiting to be put in the editor.
    public var insertion: String?
    /// Told each statement that is sent, for the history.
    @ObservationIgnored public var onRun: ((String) -> Void)?

    private var columnNames: [String: [String]] = [:]

    var pendingCount: Int { 0 }

    @ObservationIgnored private let connector: ClickHouseConnector
    @ObservationIgnored private let levels: () -> ConfirmationLevels
    @ObservationIgnored private var service: (any ClickHouseService)? {
        didSet { tellLink() }
    }
    @ObservationIgnored var onLink: ((TabLink) -> Void)?
    @ObservationIgnored private var started = false
    @ObservationIgnored let idle = IdleClock()
    @ObservationIgnored private let sleeper = Sleeper<any ClickHouseService>()
    @ObservationIgnored private var closed = false
    @ObservationIgnored private var link = 0
    // Bumped when what is wanted changes, so late answers are thrown away.
    @ObservationIgnored private var previewAsked = 0
    @ObservationIgnored private var queryID: String?
    @ObservationIgnored private var previewID: String?

    public init(config: ClickHouseConfig, connector: @escaping ClickHouseConnector,
                levels: @escaping () -> ConfirmationLevels) {
        self.config = config
        self.connector = connector
        self.levels = levels
    }

    private var database: String { config.database.flatMap { $0.isEmpty ? nil : $0 } ?? "default" }

    /// Tables of other databases carry theirs.
    public func label(_ table: ChTable) -> String {
        table.database == database ? table.name : "\(table.database).\(table.name)"
    }

    public var shownTables: [ChTable] {
        tables.filter { filter.isEmpty || label($0).localizedCaseInsensitiveContains(filter) }
    }

    public var schema: SQLSchema { SQLSchema(tables: tables.map(label), columns: columnNames) }

    public var hasNextPage: Bool { hasMore }
    private var hasMore = false

    public func connect() async {
        guard !started else { return }
        await reconnect()
    }

    public func reconnect() async {
        started = true
        idle.begin()
        defer { idle.end() }
        sleeper.forget()
        closedForInactivity = false
        state = .connecting
        errorMessage = nil
        await dropService()
        do {
            let service = try await connector(config)
            guard !closed else { return await service.close() }
            self.service = service
            state = .ready
        } catch {
            state = .failed(message(of: error))
            return
        }
        await loadSchema()
    }

    public func close() async {
        closed = true
        sleeper.forget()
        cancel()
        cancelPreview()
        await dropService()
    }

    func sleep() async {
        guard service != nil, !idle.isBusy else { return }
        sleeper.fallAsleep()
        await dropService()
    }

    /// The connection, opened again if it was closed for inactivity. Nil when there is none to be had.
    private func awake() async -> (any ClickHouseService)? {
        if service == nil {
            await sleeper.wake(connect: { [connector, config] in try await connector(config) },
                               close: { await $0.close() }, opened: { service in
                self.service = service
                self.closedForInactivity = true
            }, failed: { self.state = .failed(message(of: $0)) })
        }
        return service
    }

    private func tellLink() {
        let failed = if case .failed = state { true } else { false }
        onLink?(service != nil ? .open : failed ? .failed : .closed)
    }

    private func dropService() async {
        guard let service else { return }
        self.service = nil
        link += 1
        await service.close()
    }

    /// Runs a request and gives its answer. A server out of reach ends the session, anything else is told.
    private func attempt<T: Sendable>(stale: () -> Bool = { false }, failed: (String) -> Void,
                                      _ work: (any ClickHouseService) async throws -> T) async -> T? {
        idle.begin()
        defer { idle.end() }
        guard let service = await awake() else { return nil }
        let link = link
        do {
            return try await work(service)
        } catch {
            guard link == self.link, !closed, !stale() else { return nil }
            switch error {
            case CoreError.ConnectionLost, CoreError.Unreachable:
                await dropService()
                state = .failed(message(of: error))
            default:
                failed(message(of: error))
            }
            return nil
        }
    }

    private func loadSchema() async {
        let show: (String) -> Void = { self.errorMessage = $0 }
        if let found = await attempt(failed: show, { try await $0.tables() }) { tables = found }
        let sql = "SELECT table, name FROM system.columns WHERE database = currentDatabase() ORDER BY table, position"
        if let found = await attempt(failed: show, { try await $0.query(sql: sql, id: UUID().uuidString) }) {
            var names: [String: [String]] = [:]
            for row in found.rows {
                if case .text(let table, _) = row.first, case .text(let column, _) = row.last {
                    names[table, default: []].append(column)
                }
            }
            columnNames = names
        }
    }

    private var selected: ChTable? { tables.first { label($0) == table } }

    public func select(table name: String) async {
        errorMessage = nil
        table = name
        if view == .query { view = .data }
        (preview, columns, page, sortColumn, sortDescending, hasMore) = (nil, [], 0, nil, false, false)
        await loadPreview(page: 0, sort: nil, descending: false)
        await loadColumns()
    }

    public func sort(by column: String) async {
        await loadPreview(page: 0, sort: column, descending: sortColumn == column && !sortDescending)
    }

    public func show(page wanted: Int) async {
        await loadPreview(page: max(wanted, 0), sort: sortColumn, descending: sortDescending)
    }

    private func loadColumns() async {
        guard let selected else { return }
        let asked = table
        let found = await attempt(stale: { asked != table }, failed: { errorMessage = $0 }) {
            try await $0.columns(database: selected.database, table: selected.name)
        }
        if let found, asked == table { columns = found }
    }

    public func cancelPreview() {
        previewAsked += 1
        isLoading = false
        if let previewID { service?.cancel(id: previewID) }
        previewID = nil
    }

    /// The page and sort shown change only once their rows have come.
    private func loadPreview(page wanted: Int, sort: String?, descending: Bool) async {
        cancelPreview()
        guard let selected else { return }
        var sql = "SELECT * FROM \(quoted(selected.database)).\(quoted(selected.name))"
        if let sort {
            sql += " ORDER BY \(quoted(sort))\(descending ? " DESC" : "")"
            // Without a last word on ties, rows repeat and go missing from page to page.
            if selected.engine.contains("MergeTree") { sql += ", _part, _part_offset" }
        }
        // One row more than shown says whether there is a next page.
        sql += " LIMIT \(Self.rowsPerPage + 1) OFFSET \(wanted * Self.rowsPerPage)"
        let (asked, id) = (previewAsked, UUID().uuidString)
        previewID = id
        isLoading = true
        errorMessage = nil
        var found = await attempt(stale: { asked != previewAsked }, failed: { errorMessage = $0 }) { [sql] in
            try await $0.query(sql: sql, id: id)
        }
        guard asked == previewAsked else { return }
        (isLoading, previewID) = (false, nil)
        guard found != nil else { return }
        (sortColumn, sortDescending) = (sort, descending)
        hasMore = (found?.rows.count ?? 0) > Self.rowsPerPage
        if hasMore { found?.rows.removeLast() }
        (preview, page) = (found, wanted)
    }

    private func quoted(_ name: String) -> String {
        "`\(name.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "`", with: "\\`"))`"
    }

    /// The statement the cursor is in or just after, or the selected one.
    public func statement(in sql: String, selection: NSRange) -> String? {
        queryError = nil
        let found = statementToRun(sql, selection: selection)
        queryError = found.problem
        return found.statement
    }

    public func run(sql: String, selection: NSRange) async {
        guard !isRunning, confirmation == nil, service != nil || sleeper.isAsleep,
              let statement = statement(in: sql, selection: selection) else { return }
        // The core sends nothing but reads here.
        let review = SqlReview(kind: .read, verb: "", target: nil, needsName: false)
        let total = levels().confirmations(for: .read, by: .user) ?? 2
        if total == 0 {
            await execute(statement)
        } else {
            confirmation = PendingRun(statement: statement, review: review, total: total)
        }
    }

    /// Gives one confirmation; the last one runs the statement.
    public func confirm(typed: String = "") async {
        guard var pending = confirmation, !isRunning else { return }
        let allowed = pending.confirm(typed: typed)
        confirmation = allowed ? nil : pending
        if allowed { await execute(pending.statement) }
    }

    public func decline() { confirmation = nil }

    private func execute(_ statement: String) async {
        let id = UUID().uuidString
        queryID = id
        running = RunningQuery(sql: statement)
        (queryResult, wasStopped) = (nil, false)
        onRun?(statement)
        let found = await attempt(failed: { reason in
            if running?.isStopping == true, reason == Self.cancelled { wasStopped = true } else { queryError = reason }
        }) {
            // Killed while it was still connecting.
            if running?.isStopping == true { throw CoreError.Database(message: Self.cancelled) }
            return try await $0.query(sql: statement, id: id)
        }
        (running, queryID) = (nil, nil)
        queryResult = found
    }

    /// What the core says of a query it stopped.
    private static let cancelled = "Cancelled"

    /// Kills the query, which then ends by itself or says why it could not be stopped.
    public func cancel() {
        guard running?.isStopping == false else { return }
        running?.isStopping = true
        if let queryID { service?.cancel(id: queryID) }
    }

    public func refresh() async {
        errorMessage = nil
        await loadSchema()
        await loadPreview(page: page, sort: sortColumn, descending: sortDescending)
        await loadColumns()
    }
}
