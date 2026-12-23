import Foundation
import Testing
@testable import BambooKit

@MainActor private func makeModel(_ store: WorkspaceStore = temporaryStore(),
                                  secrets: InMemorySecretStore = .init()) -> (AppModel, UUID, Connection) {
    let model = AppModel(store: store, secrets: secrets)
    var group = UUID()
    model.mutate { group = $0.addGroup(name: "Local", colorHex: "#6FB35A") }
    let connection = Connection(groupID: group, name: "shop", engine: .mariadb, host: "h", port: 3306)
    model.save(connection, password: "pw")
    return (model, group, connection)
}

private func saved(_ store: WorkspaceStore) throws -> Workspace {
    guard case .loaded(let ws) = try store.load() else { return Workspace() }
    return ws
}

@Test @MainActor func mutationPersists() throws {
    let store = temporaryStore()
    let (model, _, _) = makeModel(store)
    #expect(try saved(store) == model.workspace)
    #expect(model.notice == nil)
}

@Test @MainActor func deletingGroupRemovesSecrets() throws {
    let secrets = InMemorySecretStore()
    let (model, group, connection) = makeModel(secrets: secrets)
    model.mutate { _ = $0.openTab(connection.id) }
    #expect(model.openTabCount(group: group) == 1)
    #expect(model.openTabCount(connection: connection.id) == 1)
    model.deleteGroup(group)
    #expect(try secrets.secret(for: connection.id) == nil)
    #expect(model.workspace.tabs.isEmpty)
}

@Test @MainActor func deletingConnectionRemovesSecret() throws {
    let secrets = InMemorySecretStore()
    let (model, _, connection) = makeModel(secrets: secrets)
    model.deleteConnection(connection.id)
    #expect(try secrets.secret(for: connection.id) == nil)
}

@Test @MainActor func emptyPasswordRemovesSecretNilKeepsIt() throws {
    let secrets = InMemorySecretStore()
    let (model, _, connection) = makeModel(secrets: secrets)
    model.save(connection, password: nil)
    #expect(try secrets.secret(for: connection.id) == "pw")
    model.save(connection, password: "")
    #expect(try secrets.secret(for: connection.id) == nil)
}

@Test @MainActor func newerVersionFileIsNeverOverwritten() throws {
    let store = temporaryStore()
    let content = #"{"version": 99}"#
    try FileManager.default.createDirectory(at: store.url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data(content.utf8).write(to: store.url)
    let model = AppModel(store: store, secrets: InMemorySecretStore())
    model.mutate { $0.addGroup(name: "x", colorHex: "#000000") }
    model.flush()
    #expect(try String(contentsOf: store.url, encoding: .utf8) == content)
    #expect(model.notice != nil)
}

@Test @MainActor func corruptFileSetsNotice() throws {
    let store = temporaryStore()
    try FileManager.default.createDirectory(at: store.url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data("{oops".utf8).write(to: store.url)
    #expect(AppModel(store: store, secrets: InMemorySecretStore()).notice != nil)
}

@Test @MainActor func flushWritesPendingText() throws {
    let store = temporaryStore()
    let (model, _, connection) = makeModel(store)
    var tab = UUID()
    model.mutate { tab = $0.openTab(connection.id)! }
    model.setText("SELECT 1", tab: tab)
    model.flush()
    #expect(try saved(store).tabs.first?.text == "SELECT 1")
}

@Test @MainActor func firstConnectionStartsALocalGroup() {
    let model = AppModel(store: temporaryStore(), secrets: InMemorySecretStore())
    let draft = model.firstConnectionDraft()
    #expect(model.workspace.groups.map(\.name) == ["Local"])
    #expect(model.workspace.groups.first?.colorHex == Palette.shoot)
    #expect(draft.groupID == model.workspace.groups.first?.id)
}

@Test @MainActor func firstConnectionUsesAnExistingGroup() {
    let model = AppModel(store: temporaryStore(), secrets: InMemorySecretStore())
    model.mutate { _ = $0.addGroup(name: "Production", colorHex: "#E5534B") }
    let draft = model.firstConnectionDraft()
    #expect(model.workspace.groups.count == 1)
    #expect(draft.groupID == model.workspace.groups.first?.id)
}
