@preconcurrency import BambooCore
import Foundation
import Observation

public struct ApplyFailure: Equatable, Sendable {
    public var message: String
    public var isConflict: Bool
}

public struct TableID: Hashable, Sendable {
    public let database: String
    public let table: String
}

/// What the column beside the views lists.
/// What the panel beside a grid shows of the selected row.
public enum RowPart: Sendable { case details, links }

/// A row to select in the grid, or none.
public struct WantedRow: Equatable, Sendable {
    public let cells: [Cell]?
}

/// The first rows found through a link.
public struct Peek: Sendable {
    public let columns: [ResultColumn]
    public let rows: [[Cell]]
    public let hasMore: Bool
}

public struct PeekProblem: LocalizedError {
    public let errorDescription: String?
    /// No index makes the rows quick to find.
    public var isUnindexed = false
}

/// A table that holds a column linking to another one.
public struct Backlink: Hashable, Sendable {
    public let table: String
    public let column: String
    /// The column of the table linked to.
    public let key: String
}

public enum SidebarList: Sendable { case tables, saved }

/// One tab's connection and what it is looking at.
@MainActor @Observable
public final class TabSession {
    public enum State: Equatable {
        case connecting, ready
        case failed(String)
    }

    public static let pageSize = 500
    private static let systemDatabases: Set<String> = ["information_schema", "performance_schema", "mysql", "sys"]

    public let config: MariaConfig
    public private(set) var state = State.connecting {
        didSet { tellLink() }
    }
    /// Set when the connection was opened again after being closed for inactivity.
    public var closedForInactivity = false
    public private(set) var databases: [String] = []
    public private(set) var database: String?
    public private(set) var tables: [TableInfo] = []
    public private(set) var table: String?
    /// Column names by table, once loaded, for completion.
    private var columnNames: [String: [String]] = [:]
    @ObservationIgnored private(set) var namesTask: Task<Void, Never>?
    public private(set) var structure: TableStructure?
    public private(set) var content: QueryResult?
    /// The page of the table being shown, from 0.
    public private(set) var page = 0
    /// Rows matching the filter, once counted. Other people's writes can make it stale.
    public private(set) var exactRows: Int?
    public private(set) var isCounting = false
    /// The filter the rows on screen were loaded with.
    private var appliedFilter = ""
    public private(set) var isLoading = false
    /// The last failure that left the connection usable.
    public var errorMessage: String?
    public var mode = ViewMode.content {
        didSet {
            guard mode != oldValue else { return }
            sidebar = mode == .query ? .saved : .tables
            viewChanged()
        }
    }
    public var sidebar = SidebarList.tables
    /// A saved query waiting for the editor to take it.
    public var insertion: String?
    public var filter = ""
    public private(set) var sort: Sort?
    private var behind: [Place] = []
    private var ahead: [Place] = []
    /// Set while a place come back to is loading.
    @ObservationIgnored private var goingTo: Place?
    // Bumped when what is wanted changes, so that a slower move gives way.
    @ObservationIgnored private var moves = 0
    /// The one row selected in the grid.
    public private(set) var selectedRow: [Cell]?
    /// A row the grid is asked to select, until it answers.
    public private(set) var wantedRow: WantedRow?
    /// What the panel shows of the row.
    public var rowPart = RowPart.details
    /// The links folded or unfolded by hand in the row panel, which stay so from row to row.
    public var toggledLinks: Set<String> = []
    /// Bumped each time rows are read again, for what is shown beside them.
    public private(set) var loads = 0
    @ObservationIgnored private var peeking: Task<Void, Never>?
    /// The types of columns found to be indexed, by database, table and column.
    @ObservationIgnored private var peekable: [String: String] = [:]
    public private(set) var queryResult: QueryResult?
    public private(set) var running: RunningQuery?
    public var isRunning: Bool { running != nil }
    /// The last query was killed.
    public private(set) var wasStopped = false
    public var queryError: String?
    /// A statement waiting for the user to allow it.
    public private(set) var confirmation: PendingRun?
    /// Unwritten changes, by table. They survive switching tables and reconnecting.
    public private(set) var edits: [TableID: EditBuffer] = [:]
    public private(set) var isApplying = false
    public var applyFailure: ApplyFailure?
    /// Rows to write as soon as possible, when writes need no confirmation.
    @ObservationIgnored private var queue: [(shape: TableShape, key: [ColumnValue], removes: Bool)] = []
    @ObservationIgnored private var lastQuery: String?
    /// The statement running may change something.
    @ObservationIgnored private var writes = false
    @ObservationIgnored private var cancelling: Task<Void, any Error>?
    /// A Kill reached the server while the query ran.
    @ObservationIgnored private var killed = false
    /// How long a killed query may take to end before Kill is offered again.
    @ObservationIgnored var killPatience = Duration.seconds(5)
    var isWriting: Bool { isApplying || writes }
    /// The database the connection was last told to use.
    @ObservationIgnored private var serverDatabase: String?

    @ObservationIgnored public var onViewChange: ((String?, String?, ViewMode) -> Void)?
    /// Told of each statement of the query view as it is sent.
    @ObservationIgnored public var onRun: ((String) -> Void)?
    @ObservationIgnored let levels: () -> ConfirmationLevels
    @ObservationIgnored private let connector: MariaConnector
    @ObservationIgnored private(set) var service: (any MariaService)? {
        didSet { tellLink() }
    }
    @ObservationIgnored var onLink: ((TabLink) -> Void)?
    /// Bumped whenever what is shown changes, so late answers are thrown away.
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var started = false
    @ObservationIgnored let idle = IdleClock()
    @ObservationIgnored private let sleeper = Sleeper<any MariaService>()
    @ObservationIgnored private var closed = false

    public init(config: MariaConfig, connector: @escaping MariaConnector,
                levels: @escaping () -> ConfirmationLevels) {
        self.config = config
        self.connector = connector
        self.levels = levels
    }

    /// Sets what to show once connected.
    public func restore(database: String?, table: String?, mode: ViewMode) {
        self.database = database
        self.table = table
        self.mode = mode
    }

    public func connect() async {
        guard !started else { return }
        started = true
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
        serverDatabase = nil
        peekable = [:]
        do {
            let service = try await connector(config)
            guard !closed else { return await service.close() }
            self.service = service
            databases = try await service.databases()
            let wanted = [database, config.database].compactMap(\.self).first { databases.contains($0) }
            database = wanted ?? databases.first { !Self.systemDatabases.contains($0) } ?? databases.first
            let wantedTable = table
            try await loadTables()
            state = .ready
            let missing = wantedTable != nil && table == nil ? wantedTable : nil
            if let table { await select(table: table) }
            if let missing, let database { errorMessage = "There is no table \(missing) in \(database)." }
            // Last, so that nothing on screen waits for it.
            loadNames()
        } catch {
            await dropService()
            state = .failed(message(of: error))
        }
    }

    public func close() async {
        closed = true
        sleeper.forget()
        await dropService()
    }

    /// An open transaction keeps the connection, since closing it would undo it. So does not knowing.
    func sleep() async {
        guard let service, !idle.isBusy,
              await idle.staysUnused(during: { (try? await service.holdsTransaction()) == false }),
              !closed, self.service != nil else { return }
        sleeper.fallAsleep()
        await dropService()
    }

    /// The connection, opened again if it was closed for inactivity. Nil when there is none to be had.
    private func awake() async -> (any MariaService)? {
        if service == nil {
            await sleeper.wake(connect: { [connector, config] in try await connector(config) },
                               close: { await $0.close() }, opened: { service in
                self.service = service
                self.serverDatabase = nil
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
        await service.close()
    }

    private func loadTables() async throws {
        guard let service, let database else { return }
        tables = try await service.tables(database)
        if let table, !tables.contains(where: { $0.name == table }) { self.table = nil }
    }

    public var schema: SQLSchema { SQLSchema(tables: tables.map(\.name), columns: columnNames) }

    /// Loads in the background; what is typed meanwhile gets keywords and table names.
    private func loadNames() {
        guard let service, let database else { return }
        namesTask = Task {
            idle.begin()
            defer { idle.end() }
            do {
                let found = try await service.columns(database)
                guard database == self.database else { return }
                columnNames = Dictionary(found.map { ($0.table, $0.columns) }, uniquingKeysWith: { first, _ in first })
            } catch {
                // Without them completion offers less, which is not worth a message.
                if case CoreError.ConnectionLost = error { await fail(error) }
            }
        }
    }

    public func namesLoaded() async {
        await namesTask?.value
    }

    /// Runs a request; a lost connection ends the session, anything else is just reported.
    func attempt(_ work: (any MariaService) async throws -> Void) async {
        idle.begin()
        defer { idle.end() }
        guard let service = await awake() else { return }
        errorMessage = nil
        do {
            try await work(service)
        } catch {
            await fail(error)
        }
    }

    func fail(_ error: any Error) async {
        if case CoreError.ConnectionLost = error {
            await dropService()
            state = .failed(message(of: error))
        } else {
            errorMessage = message(of: error)
        }
    }

    public func select(database: String) async {
        guard database != self.database else { return }
        leave()
        await change(database: database)
    }

    private func change(database: String) async {
        guard database != self.database else { return }
        self.database = database
        table = nil
        clearTable()
        tables = []
        columnNames = [:]
        viewChanged()
        await attempt { _ in try await loadTables() }
        if database == self.database { loadNames() }
    }

    public func select(table: String) async {
        if table != self.table {
            leave()
            sort = nil
            filter = ""
        }
        await open(table: table, page: 0)
    }

    private func open(table: String, page: Int) async {
        self.table = table
        clearTable()
        viewChanged()
        let current = generation
        await attempt { service in
            guard let database else { return }
            let structure = try await service.structure(database: database, table: table)
            guard current == generation else { return }
            self.structure = structure
        }
        if current == generation { await loadPage(page) }
    }

    // MARK: Going back and forward

    /// What was on screen at one time.
    private struct Place {
        let database: String?
        let table: String?
        let filter: String
        let sort: Sort?
        let page: Int
        let mode: ViewMode
        /// The selected row, and what was shown of it.
        var row: [Cell]?
        var part = RowPart.details
    }

    private static let placesKept = 50

    public var canGoBack: Bool { !behind.isEmpty }
    public var canGoForward: Bool { !ahead.isEmpty }

    /// What is on screen, or about to be. Nil when that is nothing to come back to.
    private var here: Place? {
        if let goingTo { return goingTo }
        return table == nil && selectedRow == nil ? nil
            : Place(database: database, table: table, filter: appliedFilter, sort: sort, page: page, mode: mode,
                    row: selectedRow, part: rowPart)
    }

    /// Told by the grid which row is selected. A click is a step to come back from; moving with the
    /// keyboard, or a row that was read again, only changes where we are.
    public func select(row: [Cell]?, clicked: Bool) {
        if clicked, row != nil, row != selectedRow { leave() }
        selectedRow = row
        wantedRow = nil
    }

    /// Leaves for somewhere new, so there is no way forward any more.
    private func leave() {
        if let here { behind = (behind + [here]).suffix(Self.placesKept) }
        ahead = []
        moves += 1
        goingTo = nil
    }

    /// Shows the rows of a table that hold a value.
    public func follow(database: String?, table: String, column: String, value: String) async {
        leave()
        await show(Place(database: database ?? self.database, table: table, filter: rowFilter(column: column, value: value),
                         sort: nil, page: 0, mode: .content, part: rowPart))
    }

    public func goBack() async {
        guard let place = behind.popLast() else { return }
        if let here { ahead.append(here) }
        await show(place)
    }

    public func goForward() async {
        guard let place = ahead.popLast() else { return }
        if let here { behind.append(here) }
        await show(place)
    }

    private func show(_ place: Place) async {
        moves += 1
        let move = moves
        if place.database == database, place.table == table, place.filter == appliedFilter, place.sort == sort,
           place.page == page, table == nil || content != nil, goingTo == nil {
            // Only the row or the view differ, so nothing has to be read.
            (filter, mode) = (place.filter, place.mode)
            return want(place)
        }
        goingTo = place
        if let database = place.database { await change(database: database) }
        // Gone somewhere else meanwhile.
        guard move == moves else { return }
        (sort, filter, mode) = (place.sort, place.filter, place.mode)
        // A new or renamed table may be missing from the list, so the server is the one to say.
        if let table = place.table { await open(table: table, page: place.page) }
        guard move == moves else { return }
        goingTo = nil
        want(place)
    }

    private func want(_ place: Place) {
        rowPart = place.part
        wantedRow = WantedRow(cells: place.row)
    }

    // MARK: Links

    static let peekSeconds = 10

    /// The first rows holding a value, to show beside the row that links to them.
    /// It changes nothing on screen, and refuses what would make the server read a whole table.
    public func peek(database: String?, table: String, column: String, value: String, limit: Int) async throws -> Peek {
        // One at a time: rows passed by quickly are given up here, before anything is sent.
        while let peeking { await peeking.value }
        try Task.checkCancellation()
        // Apart from the caller's task, as a request under way has to end for the connection to stay usable.
        let work = Task { try await read(database: database, table: table, column: column, value: value, limit: limit) }
        peeking = Task { _ = await work.result }
        defer { peeking = nil }
        return try await work.value
    }

    private func read(database: String?, table: String, column: String, value: String, limit: Int) async throws -> Peek {
        idle.begin()
        defer { idle.end() }
        guard let database = database ?? self.database, let service = await awake() else {
            throw PeekProblem(errorDescription: "Not connected.")
        }
        do {
            let place = "\(database).\(table).\(column)"
            if peekable[place] == nil {
                let its = "TABLE_SCHEMA = \(mariaText(database)) AND TABLE_NAME = \(mariaText(table)) AND COLUMN_NAME = \(mariaText(column))"
                let found = try await service.run("""
                    SELECT DATA_TYPE, (SELECT COUNT(*) FROM information_schema.STATISTICS WHERE \(its) AND SEQ_IN_INDEX = 1) \
                    FROM information_schema.COLUMNS WHERE \(its)
                    """, access: .readOnly)
                guard let row = found.rows.first, row.count == 2, case .text(let type, _) = row[0],
                      case .text(let indexes, _) = row[1] else {
                    throw PeekProblem(errorDescription: "There is no \(table).\(column) in \(database).")
                }
                guard indexes != "0" else {
                    throw PeekProblem(errorDescription: "Not loaded: no index starts with \(column), so the whole table would be read.",
                                      isUnindexed: true)
                }
                peekable[place] = type.lowercased()
            }
            guard let type = peekable[place], TraceSession.canHold(value, mariaType: type) else {
                return Peek(columns: [], rows: [], hasMore: false)
            }
            let answer = try await service.run("""
                SET STATEMENT max_statement_time = \(Self.peekSeconds) FOR SELECT * FROM \
                \(mariaName(database)).\(mariaName(table)) WHERE \(rowFilter(column: column, value: value)) LIMIT \(limit + 1)
                """, access: .readOnly)
            return Peek(columns: answer.columns, rows: Array(answer.rows.prefix(limit)), hasMore: answer.rows.count > limit)
        } catch {
            if case CoreError.ConnectionLost = error { await fail(error) }
            throw error
        }
    }

    /// Every table of this database with a column that links to `table`.
    public func backlinks(to table: String, hints: DataHints) -> [Backlink] {
        columnNames.keys.sorted().flatMap { other in
            (columnNames[other] ?? []).compactMap { column in
                guard let link = hints.link(column: column, table: other), link.connectionID == nil,
                      link.table.lowercased() == table.lowercased(),
                      !(other == table && column.lowercased() == link.key.lowercased()) else { return nil }
                return Backlink(table: other, column: column, key: link.key)
            }
        }
    }

    private func clearTable() {
        generation += 1
        structure = nil
        content = nil
        page = 0
        exactRows = nil
        appliedFilter = ""
        (selectedRow, wantedRow) = (nil, nil)
    }

    public func sort(by column: String) async {
        sort = Sort(column: column, descending: sort?.column == column && sort?.descending == false)
        await reloadContent()
    }

    /// Shows the first page again, after the filter or the order changed, or to refresh.
    public func reloadContent() async {
        if filter != appliedFilter { exactRows = nil }
        await loadPage(0)
    }

    public func go(toPage wanted: Int) async {
        await loadPage(max(wanted, 0))
    }

    public func goToLastPage() async {
        await countRows()
        if let pageCount, exactRows != nil { await loadPage(pageCount - 1) }
    }

    public func countRows() async {
        guard let database, let table, !isCounting else { return }
        let filter = appliedFilter
        isCounting = true
        defer { isCounting = false }
        await attempt { service in
            let rows = try await service.count(database: database, table: table,
                                               filter: filter.isEmpty ? nil : filter)
            // Paging meanwhile keeps the count; another filter or table does not.
            guard database == self.database, table == self.table, filter == appliedFilter else { return }
            exactRows = Int(rows)
        }
    }

    /// The server's rough figure, which says nothing about filtered rows.
    public var estimatedRows: Int? {
        guard appliedFilter.isEmpty else { return nil }
        return tables.first { $0.name == table }?.approxRows.map(Int.init)
    }

    /// Unknown until counted, or estimated; never less than what is known to exist.
    public var pageCount: Int? {
        if let exactRows { return max((exactRows + Self.pageSize - 1) / Self.pageSize, 1) }
        guard let estimatedRows, estimatedRows > page * Self.pageSize + (content?.rows.count ?? 0) else { return nil }
        return (estimatedRows + Self.pageSize - 1) / Self.pageSize
    }

    public var hasNextPage: Bool {
        guard let content, content.rows.count == Self.pageSize else { return false }
        return exactRows.map { (page + 1) * Self.pageSize < $0 } ?? true
    }

    /// Replaces the rows shown; the old ones stay until the new ones arrive.
    private func loadPage(_ wanted: Int) async {
        guard let database, let table else { return }
        generation += 1
        let current = generation
        let filter = filter
        isLoading = true
        await attempt { service in
            var number = wanted
            var result: QueryResult
            repeat {
                result = try await service.browse(database: database, table: table,
                                                  filter: filter.isEmpty ? nil : filter, sort: sort,
                                                  offset: number * Self.pageSize)
                if !result.rows.isEmpty || number == 0 { break }
                // Past the end: count once to find the last page. If the count
                // still points past it, rows are going away, so step back.
                let rows = Int(try await service.count(database: database, table: table,
                                                       filter: filter.isEmpty ? nil : filter))
                if current == generation { exactRows = rows }
                number = min(max(rows - 1, 0) / Self.pageSize, number - 1)
            } while current == generation
            guard current == generation else { return }
            content = result
            page = number
            loads += 1
            appliedFilter = filter
        }
        if current == generation { isLoading = false }
    }

    // MARK: Queries

    /// Runs the selection, or else the statement at the cursor. `selection` counts UTF-16 units.
    public func run(sql: String, selection: NSRange) async {
        guard !isRunning, confirmation == nil, service != nil || sleeper.isAsleep,
              let statement = statement(in: sql, selection: selection) else { return }
        // Choosing a database changes nothing.
        guard usedDatabase(sql: statement) == nil else { return await execute(statement, access: .readWrite) }
        let review = reviewSql(sql: statement)
        let total = levels().confirmations(for: review.kind, by: .user) ?? 2
        let pending = PendingRun(statement: statement, review: review, total: total)
        if total == 0 { await execute(pending) } else { confirmation = pending }
    }

    /// Gives one confirmation; the last one runs the statement.
    public func confirm(typed: String = "") async {
        guard var pending = confirmation, !isRunning else { return }
        let allowed = pending.confirm(typed: typed)
        confirmation = allowed ? nil : pending
        if allowed { await execute(pending) }
    }

    public func decline() { confirmation = nil }

    /// Reads are held to reading, so a function that writes cannot pass for one.
    private func execute(_ pending: PendingRun) async {
        await execute(pending.statement, access: pending.review.kind == .read ? .readOnly : .readWrite)
    }

    /// Kills the query. Until the server answers no other is sent, since it would be killed instead.
    public func cancel() async {
        guard let query = running, !query.isStopping else { return }
        running?.stopping(true)
        // Still connecting: `execute` sees it before sending.
        guard let service else { return }
        let work = Task { try await service.cancel() }
        cancelling = work
        do {
            try await work.value
            killed = true
            Task {
                try? await Task.sleep(for: killPatience)
                guard running?.since == query.since, running?.isStopping == true else { return }
                running?.stopping(false, "The server has not stopped it yet.")
            }
        } catch {
            running?.stopping(false, message(of: error))
        }
        cancelling = nil
    }

    /// The selection, or else the statement the cursor is in.
    public func statement(in sql: String, selection: NSRange) -> String? {
        let found = statementToRun(sql, selection: selection)
        queryError = found.problem
        return found.statement
    }

    private func execute(_ statement: String, access: Access) async {
        running = RunningQuery(sql: statement)
        (wasStopped, killed) = (false, false)
        writes = access == .readWrite && usedDatabase(sql: statement) == nil
        idle.begin()
        await send(statement, access: access)
        // However it ended, a Kill still on its way would stop what runs next.
        _ = await cancelling?.result
        (running, writes) = (nil, false)
        idle.end()
    }

    private func send(_ statement: String, access: Access) async {
        guard let service = await awake() else { return }
        queryError = nil
        guard running?.isStopping != true else {
            (queryResult, wasStopped) = (nil, true)
            return
        }
        onRun?(statement)
        do {
            if let database, database != serverDatabase {
                _ = try await service.run("USE `\(database.replacingOccurrences(of: "`", with: "``"))`", access: .readWrite)
                serverDatabase = database
            }
            guard running?.isStopping != true else {
                (queryResult, wasStopped) = (nil, true)
                return
            }
            let answer: Result<QueryResult, any Error>
            do { answer = .success(try await service.run(statement, access: access)) } catch { answer = .failure(error) }
            _ = await cancelling?.result
            queryResult = try answer.get()
            lastQuery = statement
            if changesSchema(statement) {
                await attempt { _ in try await loadTables() }
                if table == nil { clearTable() }
                loadNames()
            }
            // A typed USE moves the list on the left, so it always shows where statements run.
            if let name = usedDatabase(sql: statement) {
                serverDatabase = name
                await select(database: name)
            }
        } catch {
            queryResult = nil
            if case CoreError.ConnectionLost = error {
                await fail(error)
                if classify(sql: statement) == .write {
                    state = .failed("\(message(of: error)) The statement may or may not have run: check before running it again.")
                }
            } else if killed {
                wasStopped = true
            } else {
                queryError = message(of: error)
            }
        }
    }

    private func changesSchema(_ statement: String) -> Bool {
        let text = statement as NSString
        guard let word = sqlTokens(sql: statement).first(where: { $0.kind != .space && $0.kind != .comment }) else {
            return false
        }
        let verb = text.substring(with: NSRange(location: Int(word.start), length: Int(word.end - word.start)))
        return ["CREATE", "ALTER", "DROP", "RENAME"].contains(verb.uppercased())
    }

    // MARK: Editing

    public var writesAreImmediate: Bool { levels().changes == .none }

    public var pendingCount: Int { edits.values.reduce(0) { $0 + $1.changes.count } }

    public func pendingCount(database: String, table: String) -> Int {
        edits[TableID(database: database, table: table)]?.changes.count ?? 0
    }

    public func buffer(for shape: TableShape) -> EditBuffer {
        edits[id(shape)] ?? EditBuffer(database: shape.database, table: shape.table)
    }

    private func id(_ shape: TableShape) -> TableID { TableID(database: shape.database, table: shape.table) }

    private func change(_ shape: TableShape, _ body: (inout EditBuffer) -> Void) {
        var buffer = buffer(for: shape)
        body(&buffer)
        edits[id(shape)] = buffer.isEmpty ? nil : buffer
        if buffer.isEmpty { applyFailure = nil }
    }

    /// Records an edit at once; `flush` writes it when no confirmation is needed.
    public func set(row: EditRow, column: Int, value: String?, in shape: TableShape) {
        change(shape) { $0.set(row: row, column: column, value: value, in: shape) }
        if case .existing(let cells) = row { enqueue(cells, shape, removes: false) }
    }

    /// Marks rows as deleted. When writes are immediate that sends them, which takes two confirmations;
    /// new rows were never written, so they just go.
    public func delete(rows: [EditRow], in shape: TableShape, confirmed: Int) {
        let allowed = !writesAreImmediate || confirmed >= Self.confirmationsToRemove
        let rows = rows.filter { if case .draft = $0 { true } else { allowed } }
        change(shape) { $0.delete(rows: rows, in: shape) }
        for case .existing(let cells) in rows { enqueue(cells, shape, removes: true) }
    }

    private static let confirmationsToRemove = 2

    /// How many confirmations writing the table's pending changes takes. Asking to write them is the first.
    public func confirmationsToApply(_ shape: TableShape) -> Int {
        let removes = buffer(for: shape).changes.contains { if case .delete = $0 { true } else { false } }
        return removes ? Self.confirmationsToRemove : max(levels().changes.rawValue, 1)
    }

    public func addRow(in shape: TableShape) {
        change(shape) { $0.addRow() }
    }

    public func discard(_ shape: TableShape) {
        change(shape) { $0.discard() }
        queue.removeAll { id($0.shape) == id(shape) }
    }

    private func enqueue(_ cells: [Cell], _ shape: TableShape, removes: Bool) {
        guard writesAreImmediate, let key = shape.identity(of: cells) else { return }
        queue.append((shape, key, removes))
    }

    /// Writes queued rows one at a time. A failure stops and leaves them pending; nothing is retried.
    public func flush() async {
        guard !isApplying else { return }
        var written: TableShape?
        while !queue.isEmpty {
            let (shape, key, removes) = queue.removeFirst()
            guard let change = buffer(for: shape).change(for: key) else { continue }
            // A row marked earlier waits for its own confirmations.
            if case .delete = change, !removes { continue }
            guard await write([change], shape) else {
                queue = []
                break
            }
            written = shape
        }
        if let written { await reloadAfterWrite(written) }
    }

    /// Writes all of a table's pending changes in one transaction, once confirmed enough times.
    @discardableResult
    public func apply(_ shape: TableShape, confirmed: Int) async -> Bool {
        let changes = buffer(for: shape).changes
        guard confirmed >= confirmationsToApply(shape), !isApplying, !changes.isEmpty, await write(changes, shape) else { return false }
        await reloadAfterWrite(shape)
        return true
    }

    private func write(_ changes: [RowChange], _ shape: TableShape) async -> Bool {
        isApplying = true
        idle.begin()
        defer {
            isApplying = false
            idle.end()
        }
        guard let service = await awake(), state == .ready else { return false }
        applyFailure = nil
        do {
            try await service.apply(changes)
        } catch {
            if case CoreError.ConnectionLost = error {
                await fail(error)
                // Stays with the changes through a reconnect.
                applyFailure = ApplyFailure(
                    message: "The connection dropped while writing. These changes may already be written: check the data before applying them again.",
                    isConflict: false)
            } else {
                let conflict = if case CoreError.Conflict = error { true } else { false }
                applyFailure = ApplyFailure(message: message(of: error), isConflict: conflict)
            }
            return false
        }
        self.change(shape) { buffer in changes.forEach { buffer.applied($0) } }
        // Shown at once; the reload then brings what the server really stored.
        changes.forEach { patch($0, shape) }
        return true
    }

    private func patch(_ change: RowChange, _ shape: TableShape) {
        func patched(_ result: QueryResult?) -> QueryResult? {
            guard var result, let own = TableShape(result), id(own) == id(shape) else { return result }
            func row(_ key: [ColumnValue]) -> Int? {
                result.rows.firstIndex { own.identity(of: $0).map { Set($0) == Set(key) } ?? false }
            }
            switch change {
            case .insert:
                break
            case .delete(_, _, let key, _):
                if let i = row(key) { result.rows.remove(at: i) }
            case .update(_, _, let key, _, let new):
                guard let i = row(key) else { break }
                for value in new {
                    for column in own.columns.indices where own.columns[column] == value.column {
                        result.rows[i][column] = value.value.map { .text(value: $0, truncated: false) } ?? .null
                    }
                }
            }
            return result
        }
        content = patched(content)
        queryResult = patched(queryResult)
    }

    private func reloadAfterWrite(_ shape: TableShape) async {
        if database == shape.database, table == shape.table {
            exactRows = nil
            await loadPage(page)
        }
        if let result = queryResult, let own = TableShape(result), id(own) == id(shape), let lastQuery,
           classify(sql: lastQuery) == .read {
            await attempt { service in queryResult = try await service.run(lastQuery, access: .readOnly) }
        }
    }

    /// Loads the current values and keeps the pending edits on top of them.
    public func refreshAfterConflict(_ shape: TableShape) async {
        applyFailure = nil
        await reloadAfterWrite(shape)
        for result in [content, queryResult].compactMap(\.self) {
            guard let own = TableShape(result), id(own) == id(shape) else { continue }
            change(shape) { $0.rebase(rows: result.rows, in: own) }
        }
    }

    private func viewChanged() {
        onViewChange?(database, table, mode)
    }
}
