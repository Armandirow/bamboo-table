@preconcurrency import BambooCore
import Foundation
import Observation

/// What the right side of an Elasticsearch tab shows.
public enum ElasticView: Sendable { case documents, mapping, request }

/// One tab's Elasticsearch server and what it is looking at. Nothing here changes the server.
@MainActor @Observable
public final class ElasticTabSession: TabConnection {
    public enum State: Equatable {
        case connecting, ready
        case failed(String)
    }

    public static let hitsPerPage = 50
    /// The server refuses to page further.
    private static let window = 10_000

    public let config: ElasticConfig
    public private(set) var state = State.connecting {
        didSet { tellLink() }
    }
    /// Set when the connection was opened again after being closed for inactivity.
    public var closedForInactivity = false
    public var view = ElasticView.documents
    public var errorMessage: String?
    public private(set) var health: String?
    public private(set) var indices: [EsIndex] = []
    public var indexFilter = ""
    public var showsSystem = false
    public private(set) var index: String?
    public private(set) var fields: [EsField] = []
    public var query = ""
    public private(set) var result: EsSearch?
    public private(set) var page = 0
    public private(set) var isSearching = false
    public var selectedRow: Int?
    public private(set) var response: EsResponse?
    public private(set) var isSending = false

    var pendingCount: Int { 0 }

    @ObservationIgnored private let connector: ElasticConnector
    @ObservationIgnored private var service: (any ElasticService)? {
        didSet { tellLink() }
    }
    @ObservationIgnored var onLink: ((TabLink) -> Void)?
    @ObservationIgnored private var started = false
    @ObservationIgnored let idle = IdleClock()
    @ObservationIgnored private let sleeper = Sleeper<any ElasticService>()
    @ObservationIgnored private var closed = false
    // Bumped when what is wanted changes, so late answers are thrown away.
    @ObservationIgnored private var searchAsked = 0
    @ObservationIgnored private var fieldsAsked = 0
    @ObservationIgnored private var requestAsked = 0
    @ObservationIgnored private var link = 0
    /// The query as it was run; the field may since have been typed in.
    @ObservationIgnored private var submitted = ""

    public init(config: ElasticConfig, connector: @escaping ElasticConnector) {
        self.config = config
        self.connector = connector
    }

    public var shownIndices: [EsIndex] {
        indices.filter {
            (showsSystem || !$0.name.hasPrefix("."))
                && (indexFilter.isEmpty || $0.name.localizedCaseInsensitiveContains(indexFilter))
        }
    }

    public var hasNextPage: Bool {
        guard let result else { return false }
        let next = (page + 1) * Self.hitsPerPage
        return next < Int(result.total) && next + Self.hitsPerPage <= Self.window
    }

    public var selectedHit: EsHit? {
        guard let result, let selectedRow, result.hits.indices.contains(selectedRow) else { return nil }
        return result.hits[selectedRow]
    }

    /// The hits as the grid takes them.
    public var grid: QueryResult? {
        guard let result else { return nil }
        let columns = (["_id"] + result.columns).map { ResultColumn(name: $0, typeName: "", source: nil) }
        let rows = result.hits.map { hit in
            [Cell.text(value: hit.id, truncated: false)] + hit.cells.map { cell in
                cell.map { Cell.text(value: $0, truncated: $0.count > 4000) } ?? .null
            }
        }
        return QueryResult(columns: columns, rows: rows, capped: false, affectedRows: 0, elapsedMs: result.tookMs,
                           target: .readOnly(reason: "Elasticsearch is read only here."))
    }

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
        await loadIndices()
        if let index { await select(index: index) }
    }

    public func close() async {
        closed = true
        sleeper.forget()
        searchAsked += 1
        fieldsAsked += 1
        requestAsked += 1
        await dropService()
    }

    func sleep() async {
        guard service != nil, !idle.isBusy else { return }
        sleeper.fallAsleep()
        await dropService()
    }

    /// The connection, opened again if it was closed for inactivity. Nil when there is none to be had.
    private func awake() async -> (any ElasticService)? {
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

    /// Runs a request and gives its answer. A server out of reach ends the session, anything else is shown.
    private func attempt<T: Sendable>(stale: () -> Bool = { false },
                                      _ work: (any ElasticService) async throws -> T) async -> T? {
        idle.begin()
        defer { idle.end() }
        guard let service = await awake() else { return nil }
        let link = link
        do {
            return try await work(service)
        } catch {
            // What is no longer wanted, or came from an earlier connection, has nothing to say.
            guard link == self.link, !closed, !stale() else { return nil }
            switch error {
            case CoreError.ConnectionLost, CoreError.Unreachable:
                await dropService()
                state = .failed(message(of: error))
            default:
                errorMessage = message(of: error)
            }
            return nil
        }
    }

    private func loadIndices() async {
        // Separately: a user may be allowed one and not the other.
        health = await attempt { try await $0.health() }
        if let found = await attempt({ try await $0.indices() }) { indices = found }
    }

    public func select(index name: String) async {
        errorMessage = nil
        index = name
        (result, fields, page, selectedRow) = (nil, [], 0, nil)
        fieldsAsked += 1
        let asked = fieldsAsked
        submitted = query
        await load(page: 0)
        guard asked == fieldsAsked else { return }
        await loadFields()
    }

    private func loadFields() async {
        guard let index else { return }
        let asked = fieldsAsked
        let found = await attempt(stale: { asked != fieldsAsked }) { try await $0.fields(index: index) }
        if let found, asked == fieldsAsked { fields = found }
    }

    public func search() async {
        errorMessage = nil
        submitted = query
        await load(page: 0)
    }

    public func show(page wanted: Int) async {
        errorMessage = nil
        await load(page: max(wanted, 0))
    }

    private func load(page wanted: Int) async {
        guard let index else { return }
        searchAsked += 1
        let (asked, query) = (searchAsked, submitted)
        let from = wanted * Self.hitsPerPage
        isSearching = true
        defer { if asked == searchAsked { isSearching = false } }
        let found = await attempt(stale: { asked != searchAsked }) {
            try await $0.search(index: index, query: query, from: from)
        }
        guard asked == searchAsked else { return }
        // Old rows under a new query would pass for its answer.
        let chosen = selectedHit?.id
        (result, page) = (found, wanted)
        selectedRow = found?.hits.firstIndex { $0.id == chosen }
    }

    public func send(_ text: String) async {
        errorMessage = nil
        requestAsked += 1
        let asked = requestAsked
        response = nil
        guard let request = parseRequest(text) else {
            errorMessage = "Start with a method and a path, such as GET _cat/health."
            return
        }
        isSending = true
        defer { if asked == requestAsked { isSending = false } }
        let answer = await attempt(stale: { asked != requestAsked }) {
            try await $0.request(method: request.method, path: request.path, body: request.body)
        }
        if asked == requestAsked { response = answer }
    }

    public func refresh() async {
        errorMessage = nil
        await loadIndices()
        await load(page: page)
        await loadFields()
    }
}
