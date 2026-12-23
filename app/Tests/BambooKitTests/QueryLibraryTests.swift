import Foundation
import Testing
@testable import BambooKit

@Test func historyIsNewestFirstWithoutRepeatsAndCappedAt100() {
    var library = QueryLibrary()
    let id = UUID()
    for n in 1...101 { library.record("SELECT \(n)", connection: id) }
    library.record("SELECT 50", connection: id)
    #expect(library[connection: id].history.count == 100)
    #expect(library[connection: id].history.prefix(2) == ["SELECT 50", "SELECT 101"])
    #expect(library[connection: UUID()].history.isEmpty)
}

@Test func passwordStatementsAreNotRecorded() {
    var library = QueryLibrary()
    let id = UUID()
    library.record("CREATE USER a IDENTIFIED BY 'x'", connection: id)
    #expect(library[connection: id].history.isEmpty)
}

@Test func bookmarksAreRenamedAndRemoved() {
    var library = QueryLibrary()
    let id = UUID()
    library.bookmark("SELECT 1", name: "one", connection: id)
    let bookmark = library[connection: id].bookmarks[0]
    library.rename(bookmark.id, to: "first", connection: id)
    #expect(library[connection: id].bookmarks.map(\.name) == ["first"])
    library.removeBookmark(bookmark.id, connection: id)
    #expect(library[connection: id].bookmarks.isEmpty)
}

@MainActor private func makeModel(_ store: WorkspaceStore) -> (AppModel, UUID, Connection) {
    let model = AppModel(store: store, secrets: InMemorySecretStore())
    var group = UUID()
    model.mutate { group = $0.addGroup(name: "Local", colorHex: "#6FB35A") }
    let connection = Connection(groupID: group, name: "shop", engine: .mariadb, host: "h", port: 3306)
    model.save(connection, password: "pw")
    return (model, group, connection)
}

private func libraryURL(_ store: WorkspaceStore) -> URL {
    store.url.deletingPathExtension().appendingPathExtension("queries.json")
}

private func write(_ text: String, to url: URL) throws {
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data(text.utf8).write(to: url)
}

@Test @MainActor func libraryIsSavedAndReloaded() {
    let store = temporaryStore()
    let (model, _, connection) = makeModel(store)
    model.editLibrary { $0.bookmark("SELECT 1", name: "one", connection: connection.id) }
    let again = AppModel(store: store, secrets: InMemorySecretStore())
    #expect(again.library[connection: connection.id].bookmarks.map(\.name) == ["one"])
}

@Test @MainActor func deletingAConnectionOrGroupForgetsItsQueries() {
    for deletesGroup in [false, true] {
        let store = temporaryStore()
        let (model, group, connection) = makeModel(store)
        model.editLibrary { $0.record("SELECT 1", connection: connection.id) }
        if deletesGroup { model.deleteGroup(group) } else { model.deleteConnection(connection.id) }
        #expect(model.library == QueryLibrary())
        #expect(AppModel(store: store, secrets: InMemorySecretStore()).library == QueryLibrary())
    }
}

@Test @MainActor func corruptLibraryIsSetAsideAndReported() throws {
    let store = temporaryStore()
    try write("{oops", to: libraryURL(store))
    let model = AppModel(store: store, secrets: InMemorySecretStore())
    #expect(model.notice != nil)
    let files = try FileManager.default.contentsOfDirectory(atPath: store.url.deletingLastPathComponent().path)
    #expect(files.contains { $0.contains(".corrupt-") })
}

@Test @MainActor func newerLibraryIsNotOverwritten() throws {
    let store = temporaryStore()
    let content = #"{"version": 99}"#
    try write(content, to: libraryURL(store))
    let model = AppModel(store: store, secrets: InMemorySecretStore())
    model.editLibrary { $0.record("SELECT 1", connection: UUID()) }
    #expect(try String(contentsOf: libraryURL(store), encoding: .utf8) == content)
    #expect(model.notice != nil)
}

@Test @MainActor func unreadableWorkspaceKeepsTheLibrary() throws {
    let store = temporaryStore()
    let (model, _, connection) = makeModel(store)
    model.editLibrary { $0.bookmark("SELECT 1", name: "one", connection: connection.id) }
    let before = try Data(contentsOf: libraryURL(store))
    try write("{oops", to: store.url)
    let recovered = AppModel(store: store, secrets: InMemorySecretStore())
    recovered.mutate { $0.addGroup(name: "x", colorHex: "#000000") }
    #expect(try Data(contentsOf: libraryURL(store)) == before)
}
