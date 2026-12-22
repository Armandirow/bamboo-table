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

    public init(store: WorkspaceStore, secrets: SecretStore) {
        self.store = store
        self.secrets = secrets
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
