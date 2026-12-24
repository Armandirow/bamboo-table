@preconcurrency import BambooCore
import Foundation
import Observation

/// Owns the workspace and keeps it, and the secrets, saved.
@MainActor @Observable
public final class AppModel {
    public private(set) var workspace = Workspace()
    public private(set) var library = QueryLibrary()
    /// A problem to tell the user about.
    public var notice: String?

    @ObservationIgnored private let store: WorkspaceStore
    @ObservationIgnored private let libraryStore: QueryLibraryStore
    @ObservationIgnored private var canSaveLibrary = true
    @ObservationIgnored private let secrets: SecretStore
    /// False when the file on disk must not be overwritten.
    @ObservationIgnored private var canSave = true
    @ObservationIgnored private var pendingSave: Task<Void, Never>?
    @ObservationIgnored let maria: MariaConnector
    @ObservationIgnored let redis: RedisConnector
    @ObservationIgnored let elastic: ElasticConnector
    @ObservationIgnored let clickhouse: ClickHouseConnector
    @ObservationIgnored let claude: ClaudeLauncher
    @ObservationIgnored private var chats: [UUID: (connection: Connection, chat: ClaudeChat)] = [:]
    /// Live connections by tab, each with the settings it was opened from.
    @ObservationIgnored private var sessions: [UUID: (connection: Connection, session: any LiveSession)] = [:]
    @ObservationIgnored private(set) var trace: TraceSession?
    @ObservationIgnored private var closing: [Task<Void, Never>] = []
    /// Minutes without a request after which a connection is closed; 0 is never.
    @ObservationIgnored public var idleMinutes: () -> Int = {
        UserDefaults.standard.object(forKey: AppModel.idleMinutesKey) as? Int ?? AppModel.defaultIdleMinutes
    }
    public nonisolated static let idleMinutesKey = "idleMinutes"
    public nonisolated static let defaultIdleMinutes = 5
    @ObservationIgnored private var isShuttingDown = false
    /// How each tab's connection is; one missing here is closed.
    var links: [UUID: TabLink] = [:]
    public func link(_ tabID: UUID) -> TabLink { links[tabID] ?? .closed }
    /// Bumped when a session is dropped for a reason the workspace does not show.
    private var sessionGeneration = 0

    public init(store: WorkspaceStore, secrets: SecretStore, maria: @escaping MariaConnector = RustMaria.connect,
                redis: @escaping RedisConnector = RustRedis.connect,
                elastic: @escaping ElasticConnector = RustElastic.connect,
                clickhouse: @escaping ClickHouseConnector = RustClickHouse.connect,
                claude: @escaping ClaudeLauncher = RealClaude.launch) {
        self.store = store
        self.secrets = secrets
        self.maria = maria
        self.redis = redis
        self.elastic = elastic
        self.clickhouse = clickhouse
        self.claude = claude
        libraryStore = QueryLibraryStore(beside: store.url)
        let loaded = libraryStore.load()
        library = loaded.library
        canSaveLibrary = loaded.canSave
        notice = loaded.notice
        do {
            switch try store.load() {
            case .loaded(let loaded):
                workspace = loaded
            case .empty:
                break
            case .recovered(let empty, let backup):
                workspace = empty
                notice = "Your saved workspace could not be read. It was kept as \(backup.lastPathComponent)."
            case .newerVersion(let version):
                canSave = false
                notice = "This workspace was saved by a newer BambooTable (version \(version)). Changes will not be saved."
            }
        } catch {
            canSave = false
            notice = "Your saved workspace could not be opened, so changes will not be saved. \(error.localizedDescription)"
        }
    }

    public func mutate(_ change: (inout Workspace) -> Void) {
        let before = Set(workspace.connections.map(\.id))
        change(&workspace)
        dropStaleSessions()
        flush()
        // Only what this change removed: a workspace that failed to load must not empty the library.
        let removed = before.subtracting(workspace.connections.map(\.id))
        if !removed.isEmpty {
            editLibrary { library in removed.forEach { library.remove(connection: $0) } }
        }
    }

    public func editLibrary(_ change: (inout QueryLibrary) -> Void) {
        let before = library
        change(&library)
        guard canSaveLibrary, library != before else { return }
        do {
            try libraryStore.save(library)
        } catch {
            notice = "Could not save your queries. \(error.localizedDescription)"
        }
    }

    /// Like `mutate`, but saves shortly after typing pauses.
    public func setText(_ text: String, tab id: UUID) {
        workspace.setText(text, tab: id)
        guard pendingSave == nil else { return }
        pendingSave = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(500))
            guard !Task.isCancelled else { return }
            self?.flush()
        }
    }

    public func flush() {
        pendingSave?.cancel()
        pendingSave = nil
        guard canSave else { return }
        do {
            try store.save(workspace)
        } catch {
            notice = "Could not save your workspace. \(error.localizedDescription)"
        }
    }

    /// `password`: nil keeps the stored one, empty removes it.
    public func save(_ connection: Connection, password: String?) {
        mutate { $0.saveConnection(connection) }
        guard let password, workspace.connection(connection.id) != nil else { return }
        setSecret(password.isEmpty ? nil : password, for: connection.id)
        drop { $0.connection.id == connection.id }
        sessionGeneration += 1
    }

    // MARK: Pending changes

    public var tabAwaitingClose: UUID?

    public var hasPendingChanges: Bool { sessions.values.contains { $0.session.pendingCount > 0 } }

    public func pendingChanges(connection id: UUID) -> Int {
        sessions.values.filter { $0.connection.id == id }.reduce(0) { $0 + $1.session.pendingCount }
    }

    public func pendingChanges(group id: UUID) -> Int {
        sessions.values.filter { $0.connection.groupID == id }.reduce(0) { $0 + $1.session.pendingCount }
    }

    /// Closes the tab, unless it holds unwritten changes: then `tabAwaitingClose` asks first.
    public func requestClose(_ tab: UUID) {
        if (sessions[tab]?.session.pendingCount ?? 0) > 0 {
            tabAwaitingClose = tab
        } else {
            mutate { $0.closeTab(tab) }
        }
    }

    public func confirmClose() {
        guard let tab = tabAwaitingClose else { return }
        tabAwaitingClose = nil
        mutate { $0.closeTab(tab) }
    }

    // MARK: Sessions

    /// The tab's live connection, created on first use. Nil for engines not supported yet.
    public func session(for tabID: UUID) -> TabSession? {
        _ = sessionGeneration
        guard !isShuttingDown, let tab = workspace.tabs.first(where: { $0.id == tabID }),
              let connection = workspace.connection(tab.connectionID), connection.engine == .mariadb
        else { return nil }
        if let existing = sessions[tabID] { return existing.session as? TabSession }

        let session = TabSession(config: mariaConfig(connection, password: nil), connector: mariaConnector(connection),
                                 levels: levels(connection.groupID))
        session.restore(database: tab.database, table: tab.table, mode: tab.mode ?? .content)
        session.onViewChange = { [weak self] database, table, mode in
            self?.mutate { $0.setView(database: database, table: table, mode: mode, tab: tabID) }
        }
        session.onRun = recorder(connection.id)
        keep(session, of: connection, for: tabID)
        return session
    }

    /// Fetches the password each time it connects, and never while a view is being drawn.
    private func mariaConnector(_ connection: Connection) -> MariaConnector {
        { [maria, secrets] _ in try await maria(mariaConfig(connection, password: secrets.fetch(connection.id))) }
    }

    private func clickHouseConnector(_ connection: Connection) -> ClickHouseConnector {
        { [clickhouse, secrets] _ in
            try await clickhouse(clickHouseConfig(connection, password: secrets.fetch(connection.id)))
        }
    }

    private func keep(_ session: any TabConnection, of connection: Connection, for tabID: UUID) {
        sessions[tabID] = (connection, session)
        session.onLink = { [weak self, weak session] link in
            // One that was replaced has nothing to say about the tab any more.
            guard let self, let session, sessions[tabID]?.session === session else { return }
            if links[tabID] != link { links[tabID] = link }
        }
    }

    private func dropSession(of tab: UUID, _ session: any LiveSession) {
        sessions[tab] = nil
        links[tab] = nil
        close(session)
    }

    /// What a group asks before running, as it is set at the time.
    private func levels(_ groupID: UUID) -> () -> ConfirmationLevels {
        { [weak self] in self?.workspace.groups.first { $0.id == groupID }?.levels ?? .careful }
    }

    /// The same for a Redis tab. Nil for other engines.
    public func redisSession(for tabID: UUID) -> RedisTabSession? {
        _ = sessionGeneration
        guard !isShuttingDown, let tab = workspace.tabs.first(where: { $0.id == tabID }),
              let connection = workspace.connection(tab.connectionID), connection.engine == .redis
        else { return nil }
        if let existing = sessions[tabID] { return existing.session as? RedisTabSession }

        let session = RedisTabSession(config: redisConfig(connection, password: nil),
                                      prefix: connection.queuePrefix ?? "bull", connector: { [redis, secrets] _ in
            try await redis(redisConfig(connection, password: secrets.fetch(connection.id)))
        })
        keep(session, of: connection, for: tabID)
        return session
    }

    /// The same for an Elasticsearch tab. Nil for other engines.
    public func elasticSession(for tabID: UUID) -> ElasticTabSession? {
        _ = sessionGeneration
        guard !isShuttingDown, let tab = workspace.tabs.first(where: { $0.id == tabID }),
              let connection = workspace.connection(tab.connectionID), connection.engine == .elasticsearch
        else { return nil }
        if let existing = sessions[tabID] { return existing.session as? ElasticTabSession }

        let session = ElasticTabSession(config: elasticConfig(connection, password: nil),
                                        connector: { [elastic, secrets] _ in
            try await elastic(elasticConfig(connection, password: secrets.fetch(connection.id)))
        })
        keep(session, of: connection, for: tabID)
        return session
    }

    /// The same for a ClickHouse tab. Nil for other engines.
    public func clickHouseSession(for tabID: UUID) -> ClickHouseTabSession? {
        _ = sessionGeneration
        guard !isShuttingDown, let tab = workspace.tabs.first(where: { $0.id == tabID }),
              let connection = workspace.connection(tab.connectionID), connection.engine == .clickhouse
        else { return nil }
        if let existing = sessions[tabID] { return existing.session as? ClickHouseTabSession }

        let session = ClickHouseTabSession(config: clickHouseConfig(connection, password: nil),
                                           connector: clickHouseConnector(connection), levels: levels(connection.groupID))
        session.onRun = recorder(connection.id)
        keep(session, of: connection, for: tabID)
        return session
    }

    /// The tab's conversation with Claude. Nil for engines Claude cannot read yet.
    public func claudeChat(for tabID: UUID) -> ClaudeChat? {
        _ = sessionGeneration
        guard !isShuttingDown, let tab = workspace.tabs.first(where: { $0.id == tabID }),
              let connection = workspace.connection(tab.connectionID),
              connection.engine == .mariadb || connection.engine == .clickhouse
        else { return nil }
        if let existing = chats[tabID] { return existing.chat }

        let tools: any DatabaseTools
        let engine: String
        if connection.engine == .mariadb {
            engine = "MariaDB"
            tools = MariaTools(config: mariaConfig(connection, password: nil), connector: mariaConnector(connection)) { [weak self] in
                self?.workspace.tabs.first { $0.id == tabID }?.database
            }
        } else {
            engine = "ClickHouse"
            tools = ClickHouseTools(config: clickHouseConfig(connection, password: nil),
                                    connector: clickHouseConnector(connection))
        }
        let groupID = connection.groupID
        let chat = ClaudeChat(engine: engine, tools: tools, levels: { [weak self] in
            self?.workspace.groups.first { $0.id == groupID }?.agent ?? .careful
        }, launcher: claude)
        chats[tabID] = (connection, chat)
        return chat
    }

    /// Keeps what is run in the connection's history.
    private func recorder(_ connectionID: UUID) -> (String) -> Void {
        { [weak self] sql in
            guard self?.workspace.connection(connectionID) != nil else { return }
            self?.editLibrary { $0.record(sql, connection: connectionID) }
        }
    }

    /// Logs in once to try the settings.
    public func testLogin(_ connection: Connection, password: String?) async -> String {
        do {
            if connection.engine == .clickhouse {
                await (try await clickhouse(clickHouseConfig(connection, password: password))).close()
            } else if connection.engine == .elasticsearch {
                await (try await elastic(elasticConfig(connection, password: password))).close()
            } else if connection.engine == .redis {
                await (try await redis(redisConfig(connection, password: password))).close()
            } else {
                await (try await maria(mariaConfig(connection, password: password))).close()
            }
            return "Connected"
        } catch {
            return message(of: error)
        }
    }

    /// May ask the user to unlock the passwords.
    public func storedPassword(_ id: UUID) async throws -> String? { try await secrets.fetch(id) }

    /// Asks the user whatever saving a password takes, so that `save` does not have to wait for them.
    public func prepareToStorePassword() async throws {
        try await waitingElsewhere { [secrets] in try secrets.prepareToStore() }
    }

    /// Waits for dropped sessions to finish closing.
    public func sessionsClosed() async {
        for task in closing { await task.value }
        closing = []
    }

    private var liveSessions: [any LiveSession] {
        sessions.values.map(\.session) + chats.values.map(\.chat) + (trace.map { [$0] } ?? [])
    }

    // MARK: Links and traces

    /// Opens a tab on the rows of a table that hold a value.
    public func openRows(connection id: UUID, table: String, column: String, value: String) {
        guard let connection = workspace.connection(id), connection.engine == .mariadb else {
            notice = "The connection this link leads to is gone. Choose another one in the connection's settings."
            return
        }
        var opened: UUID?
        mutate {
            opened = $0.openTab(id)
            if let opened { $0.setView(database: connection.database, table: table, mode: .content, tab: opened) }
        }
        // Read when the tab connects.
        if let opened { session(for: opened)?.filter = rowFilter(column: column, value: value) }
    }

    /// Looks for an id in the connections of a group, over connections of its own.
    public func startTrace(group: UUID) -> TraceSession {
        endTrace()
        let sources = workspace.connections.filter { $0.groupID == group }.compactMap { connection -> TraceSource? in
            switch connection.engine {
            case .mariadb:
                let connect = mariaConnector(connection)
                return TraceSource(connection, .mariadb { try await connect(mariaConfig(connection, password: nil)) })
            case .clickhouse:
                let connect = clickHouseConnector(connection)
                return TraceSource(connection, .clickhouse { try await connect(clickHouseConfig(connection, password: nil)) })
            case .redis:
                return TraceSource(connection, .redis { [redis, secrets] in
                    try await redis(redisConfig(connection, password: secrets.fetch(connection.id)))
                })
            case .elasticsearch:
                return nil
            }
        }
        let started = TraceSession(sources: sources)
        trace = started
        return started
    }

    public func endTrace() {
        guard let ended = trace else { return }
        trace = nil
        close(ended)
    }

    /// A change is on its way to a server, which quitting would interrupt.
    public var isWriting: Bool { liveSessions.contains { $0.isWriting } }

    /// Closes the connections nobody has used for a while.
    public func closeIdle(at now: Date = Date()) {
        let minutes = idleMinutes()
        guard minutes > 0 else { return }
        for session in liveSessions where session.idle.isIdle(for: Double(minutes) * 60, at: now) {
            closing.append(Task { await session.sleep() })
        }
    }

    /// Ends every query, connection, SSH tunnel and Claude. Past the limit, it leaves the rest to the exit.
    public func shutDown(limit: Duration = .seconds(3)) async {
        isShuttingDown = true
        flush()
        endTrace()
        drop { _ in true }
        let (ended, end) = AsyncStream.makeStream(of: Void.self)
        // Not a task group, which would wait for a server that does not answer.
        Task {
            await sessionsClosed()
            end.yield()
        }
        Task {
            try? await Task.sleep(for: limit)
            end.yield()
        }
        for await _ in ended { break }
    }

    private func dropStaleSessions() {
        drop { entry in
            workspace.connection(entry.connection.id)?.connectsLike(entry.connection) != true
        }
        let open = Set(workspace.tabs.map(\.id))
        for (tab, entry) in sessions where !open.contains(tab) {
            dropSession(of: tab, entry.session)
        }
        for (tab, entry) in chats where !open.contains(tab) {
            chats[tab] = nil
            close(entry.chat)
        }
    }

    private func drop(where stale: ((connection: Connection, session: any LiveSession)) -> Bool) {
        for (tab, entry) in sessions where stale(entry) {
            dropSession(of: tab, entry.session)
        }
        for (tab, entry) in chats where stale((entry.connection, entry.chat)) {
            chats[tab] = nil
            close(entry.chat)
        }
    }

    private func close(_ session: any LiveSession) {
        closing.append(Task { await session.close() })
    }

    public func deleteConnection(_ id: UUID) {
        mutate { $0.deleteConnection(id) }
        removeSecret(id)
    }

    /// A new connection from the welcome screen: it goes in the first group, made if there is none.
    public func firstConnectionDraft() -> ConnectionDraft {
        let group = workspace.groups.first?.id ?? {
            var id = UUID()
            mutate { id = $0.addGroup(name: "Local", colorHex: Palette.shoot) }
            return id
        }()
        return ConnectionDraft(groupID: group)
    }

    public func deleteGroup(_ id: UUID) {
        let connections = workspace.connections.filter { $0.groupID == id }
        mutate { $0.deleteGroup(id) }
        connections.forEach { removeSecret($0.id) }
    }

    public func openTabCount(group: UUID) -> Int { workspace.tabs(in: group).count }

    public func openTabCount(connection: UUID) -> Int {
        workspace.tabs.count { $0.connectionID == connection }
    }

    private func removeSecret(_ id: UUID) {
        // A file we may not overwrite still refers to this secret.
        guard canSave else { return }
        setSecret(nil, for: id)
    }

    private func setSecret(_ secret: String?, for id: UUID) {
        do {
            try secrets.setSecret(secret, for: id)
        } catch {
            notice = "Could not update the saved password. \(error.localizedDescription)"
        }
    }
}

private let secretsQueue = DispatchQueue(label: "dev.bambootable.secrets")

/// Runs what may wait for the user where nothing else has to wait.
private func waitingElsewhere<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
    try await withCheckedThrowingContinuation { done in
        secretsQueue.async { done.resume(with: Result(catching: work)) }
    }
}

extension SecretStore {
    fileprivate func fetch(_ id: UUID) async throws -> String? {
        try await waitingElsewhere { try secret(for: id) }
    }
}
