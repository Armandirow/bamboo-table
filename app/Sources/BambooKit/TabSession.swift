@preconcurrency import BambooCore
import Foundation
import Observation

/// One tab's connection and what it is looking at.
@MainActor @Observable
public final class TabSession {
    public enum State: Equatable {
        case connecting, ready
        case failed(String)
    }

    static let pageSize = 500
    private static let systemDatabases: Set<String> = ["information_schema", "performance_schema", "mysql", "sys"]

    public let config: MariaConfig
    public private(set) var state = State.connecting
    public private(set) var databases: [String] = []
    public private(set) var database: String?
    public private(set) var tables: [TableInfo] = []
    public private(set) var table: String?
    public private(set) var structure: TableStructure?
    public private(set) var content: QueryResult?
    public private(set) var isLoading = false
    /// The last failure that left the connection usable.
    public var errorMessage: String?
    public var mode = ViewMode.content {
        didSet { if mode != oldValue { viewChanged() } }
    }
    public var filter = ""
    public private(set) var sort: Sort?
    public private(set) var queryResult: QueryResult?
    public private(set) var isRunning = false
    public var queryError: String?
    /// A statement waiting for the user to allow it.
    public var confirmation: String?
    /// The database the connection was last told to use.
    @ObservationIgnored private var usedDatabase: String?

    @ObservationIgnored public var onViewChange: ((String?, String?, ViewMode) -> Void)?
    @ObservationIgnored let confirmsWrites: () -> Bool
    @ObservationIgnored private let connector: MariaConnector
    @ObservationIgnored private(set) var service: (any MariaService)?
    @ObservationIgnored private var hasMore = false
    /// Bumped whenever what is shown changes, so late answers are thrown away.
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var started = false

    public init(config: MariaConfig, connector: @escaping MariaConnector, confirmsWrites: @escaping () -> Bool) {
        self.config = config
        self.connector = connector
        self.confirmsWrites = confirmsWrites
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
        state = .connecting
        errorMessage = nil
        await dropService()
        usedDatabase = nil
        do {
            let service = try await connector(config)
            self.service = service
            databases = try await service.databases()
            let wanted = [database, config.database].compactMap(\.self).first { databases.contains($0) }
            database = wanted ?? databases.first { !Self.systemDatabases.contains($0) } ?? databases.first
            try await loadTables()
            state = .ready
            if let table { await select(table: table) }
        } catch {
            await dropService()
            state = .failed(message(of: error))
        }
    }

    public func close() async {
        await dropService()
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

    /// Runs a request; a lost connection ends the session, anything else is just reported.
    func attempt(_ work: (any MariaService) async throws -> Void) async {
        guard let service else { return }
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
        self.database = database
        table = nil
        clearTable()
        tables = []
        viewChanged()
        await attempt { _ in try await loadTables() }
    }

    public func select(table: String) async {
        if table != self.table {
            sort = nil
            filter = ""
        }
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
        if current == generation { await reloadContent() }
    }

    private func clearTable() {
        generation += 1
        structure = nil
        content = nil
        hasMore = false
    }

    public func sort(by column: String) async {
        sort = Sort(column: column, descending: sort?.column == column && sort?.descending == false)
        await reloadContent()
    }

    public func reloadContent() async {
        generation += 1
        hasMore = false
        await loadPage(offset: 0)
    }

    public func loadMore() async {
        guard hasMore, !isLoading, let content else { return }
        await loadPage(offset: content.rows.count)
    }

    private func loadPage(offset: Int) async {
        guard let database, let table else { return }
        let current = generation
        isLoading = true
        await attempt { service in
            let page = try await service.browse(database: database, table: table,
                                                filter: filter.isEmpty ? nil : filter, sort: sort, offset: offset)
            guard current == generation else { return }
            if offset == 0 {
                content = page
            } else {
                content?.rows.append(contentsOf: page.rows)
            }
            hasMore = page.rows.count == Self.pageSize
        }
        if current == generation { isLoading = false }
    }

    // MARK: Queries

    /// Runs the selection, or else the statement at the cursor. `selection` counts UTF-16 units.
    public func run(sql: String, selection: NSRange) async {
        guard !isRunning, confirmation == nil, service != nil, let statement = statement(in: sql, selection: selection) else { return }
        guard confirmsWrites() else { return await execute(statement, access: .readWrite) }
        if classify(sql: statement) == .read {
            await execute(statement, access: .readOnly)
        } else {
            confirmation = statement
        }
    }

    public func confirm() async {
        guard let statement = confirmation, !isRunning else { return }
        confirmation = nil
        await execute(statement, access: .readWrite)
    }

    public func cancel() async {
        guard isRunning else { return }
        await service?.cancel()
    }

    private func statement(in sql: String, selection: NSRange) -> String? {
        queryError = nil
        let text = sql as NSString
        if selection.length > 0, NSMaxRange(selection) <= text.length {
            let parts = splitStatements(sql: text.substring(with: selection))
            if parts.count > 1 { queryError = "Run one statement at a time." }
            return parts.count == 1 ? parts[0].text : nil
        }
        // The statement the cursor is in or just after.
        let parts = splitStatements(sql: sql)
        return (parts.last { $0.start <= selection.location } ?? parts.first)?.text
    }

    private func execute(_ statement: String, access: Access) async {
        guard let service else { return }
        isRunning = true
        defer { isRunning = false }
        queryError = nil
        do {
            if let database, database != usedDatabase {
                _ = try await service.run("USE `\(database.replacingOccurrences(of: "`", with: "``"))`", access: .readWrite)
                usedDatabase = database
            }
            queryResult = try await service.run(statement, access: access)
            // A typed USE is undone before the next run, so queries match the database shown.
            if splitStatements(sql: statement).first?.text.lowercased().hasPrefix("use ") == true { usedDatabase = nil }
        } catch {
            queryResult = nil
            if case CoreError.ConnectionLost = error {
                await fail(error)
            } else {
                queryError = message(of: error)
            }
        }
    }

    private func viewChanged() {
        onViewChange?(database, table, mode)
    }
}
