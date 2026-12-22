import Foundation
import Testing
@testable import BambooKit

func temporaryStore() -> WorkspaceStore {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    return WorkspaceStore(url: dir.appendingPathComponent("workspace.json"))
}

private func write(_ text: String, to url: URL) throws {
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data(text.utf8).write(to: url)
}

@Test func missingFileIsEmpty() throws {
    guard case .empty = try temporaryStore().load() else { Issue.record("not empty"); return }
}

@Test func savedWorkspaceLoadsBack() throws {
    let store = temporaryStore()
    let fixture = Fixture()
    try store.save(fixture.ws)
    guard case .loaded(let back) = try store.load() else { Issue.record("not loaded"); return }
    #expect(back == fixture.ws)
}

@Test(arguments: ["{oops", "", #"{"version": 1}"#])
func corruptFileIsBackedUpNotLost(content: String) throws {
    let store = temporaryStore()
    try write(content, to: store.url)
    guard case .recovered(let ws, let backup) = try store.load() else { Issue.record("not recovered"); return }
    #expect(ws == Workspace())
    #expect(try String(contentsOf: backup, encoding: .utf8) == content)
    #expect(!FileManager.default.fileExists(atPath: store.url.path))
}

@Test func newerVersionIsLeftUntouched() throws {
    let store = temporaryStore()
    let content = #"{"version": 99, "something": "new"}"#
    try write(content, to: store.url)
    guard case .newerVersion(99) = try store.load() else { Issue.record("not newer"); return }
    #expect(try String(contentsOf: store.url, encoding: .utf8) == content)
}

@Test func savedFileContainsNoSecret() throws {
    let store = temporaryStore()
    let fixture = Fixture()
    let secrets = InMemorySecretStore()
    try secrets.setSecret("s3cr3t", for: fixture.localDB.id)
    try store.save(fixture.ws)
    #expect(!(try String(contentsOf: store.url, encoding: .utf8)).contains("s3cr3t"))
}

@Test func secretCanBeSetAndRemoved() throws {
    let secrets = InMemorySecretStore()
    let id = UUID()
    try secrets.setSecret("a", for: id)
    #expect(try secrets.secret(for: id) == "a")
    try secrets.setSecret(nil, for: id)
    #expect(try secrets.secret(for: id) == nil)
}
