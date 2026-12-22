@preconcurrency import BambooCore
import Foundation
import Observation

/// Owns the workspace and keeps it, and the secrets, saved.
@MainActor @Observable
public final class AppModel {
    public private(set) var workspace = Workspace()
    /// A problem to tell the user about.
    public var notice: String?

    @ObservationIgnored private let store: WorkspaceStore
    @ObservationIgnored private let secrets: SecretStore
    /// False when the file on disk must not be overwritten.
    @ObservationIgnored private var canSave = true
    @ObservationIgnored private var pendingSave: Task<Void, Never>?
    @ObservationIgnored let maria: MariaConnector
    /// Live connections by tab, each with the settings it was opened from.
    @ObservationIgnored private var sessions: [UUID: (connection: Connection, session: TabSession)] = [:]
    @ObservationIgnored private var closing: [Task<Void, Never>] = []
    /// Bumped when a session is dropped for a reason the workspace does not show.
    private var sessionGeneration = 0

    public init(store: WorkspaceStore, secrets: SecretStore, maria: @escaping MariaConnector = RustMaria.connect) {
        self.store = store
        self.secrets = secrets
        self.maria = maria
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
        change(&workspace)
        dropStaleSessions()
        flush()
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

    // MARK: Sessions

    /// The tab's live connection, created on first use. Nil for engines not supported yet.
    public func session(for tabID: UUID) -> TabSession? {
        _ = sessionGeneration
        guard let tab = workspace.tabs.first(where: { $0.id == tabID }),
              let connection = workspace.connection(tab.connectionID), connection.engine == .mariadb
        else { return nil }
        if let existing = sessions[tabID] { return existing.session }

        let config = mariaConfig(connection, password: storedPassword(connection.id))
        let groupID = connection.groupID
        let session = TabSession(config: config, connector: maria) { [weak self] in
            // An unknown group is treated as one that asks.
            self?.workspace.groups.first { $0.id == groupID }?.confirmsWrites ?? true
        }
        session.restore(database: tab.database, table: tab.table, mode: tab.mode ?? .content)
        session.onViewChange = { [weak self] database, table, mode in
            self?.mutate { $0.setView(database: database, table: table, mode: mode, tab: tabID) }
        }
        sessions[tabID] = (connection, session)
        return session
    }

    /// Logs in once to try the settings.
    public func testLogin(_ connection: Connection, password: String?) async -> String {
        do {
            let service = try await maria(mariaConfig(connection, password: password))
            await service.close()
            return "Connected"
        } catch {
            return message(of: error)
        }
    }

    public func storedPassword(_ id: UUID) -> String? {
        do {
            return try secrets.secret(for: id)
        } catch {
            notice = "Could not read the password from the Keychain. \(error.localizedDescription)"
            return nil
        }
    }

    /// Waits for dropped sessions to finish closing.
    public func sessionsClosed() async {
        for task in closing { await task.value }
        closing = []
    }

    /// Ends every connection, and with it every SSH tunnel.
    public func closeSessions() async {
        drop { _ in true }
        await sessionsClosed()
    }

    private func dropStaleSessions() {
        drop { entry in
            workspace.connection(entry.connection.id) != entry.connection
        }
        let open = Set(workspace.tabs.map(\.id))
        for (tab, entry) in sessions where !open.contains(tab) {
            sessions[tab] = nil
            close(entry.session)
        }
    }

    private func drop(where stale: ((connection: Connection, session: TabSession)) -> Bool) {
        for (tab, entry) in sessions where stale(entry) {
            sessions[tab] = nil
            close(entry.session)
        }
    }

    private func close(_ session: TabSession) {
        closing.append(Task { await session.close() })
    }

    public func deleteConnection(_ id: UUID) {
        mutate { $0.deleteConnection(id) }
        removeSecret(id)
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
            notice = "Could not update the password in the Keychain. \(error.localizedDescription)"
        }
    }
}
