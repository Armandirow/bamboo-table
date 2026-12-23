import AppKit
import BambooCore
import BambooKit
import SwiftUI
import Synchronization
import Testing
@testable import BambooTable

private struct StubElastic: ElasticService {
    func health() async throws -> String { "yellow" }
    func indices() async throws -> [EsIndex] { [EsIndex(name: "orders", health: "green", docs: 3, bytes: 2048)] }
    func fields(index: String) async throws -> [EsField] { [EsField(name: "status", kind: "keyword")] }
    func search(index: String, query: String, from: Int) async throws -> EsSearch {
        EsSearch(columns: ["status"], hits: [EsHit(id: "A1", cells: ["shipped"], source: "{\n  \"note\": \"by boat\"\n}")],
                 total: 1, atLeast: false, tookMs: 2)
    }
    func request(method: String, path: String, body: String) async throws -> EsResponse {
        EsResponse(status: 200, body: "answer from server", cut: false, tookMs: 1)
    }
    func close() async {}
}

/// Choosing an index shows its hits, and the chosen hit's whole document.
@Test @MainActor func elasticTabShowsIndicesHitsAndTheDocument() async throws {
    let store = WorkspaceStore(url: FileManager.default.temporaryDirectory.appending(path: "es-\(UUID()).json"))
    let model = AppModel(store: store, secrets: InMemorySecretStore())
    let config = elasticConfig(Connection(groupID: UUID(), name: "s", engine: .elasticsearch, host: "h", port: 9200),
                               password: nil)
    let session = ElasticTabSession(config: config) { _ in StubElastic() }
    await session.connect()
    await session.select(index: "orders")

    let host = NSHostingView(rootView: ElasticTabView(session: session, tabID: UUID()).environment(model))
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 960, height: 720), styleMask: [.titled],
                          backing: .buffered, defer: false)
    window.contentView = host
    settle()
    session.selectedRow = 0
    settle()
    var text = try drawnText(in: host).joined(separator: "\n")
    for expected in ["orders", "3 docs", "shipped", "by boat", "1 hits"] {
        #expect(text.contains(expected), "\(expected) in:\n\(text)")
    }

    session.view = .request
    await session.send("GET _cat/health")
    settle()
    text = try drawnText(in: host).joined(separator: "\n")
    #expect(text.contains("answer from server") && text.contains("Only requests that read"), "\(text)")
}

/// The highlighted row is the one whose document is shown.
@Test @MainActor func theGridSelectsWhatItIsTold() throws {
    let result = QueryResult(columns: [ResultColumn(name: "a", typeName: "", source: nil)],
                             rows: [[.null], [.null]], capped: false, affectedRows: 0, elapsedMs: 0,
                             target: .readOnly(reason: ""))
    var told: [Int?] = []
    var grid = DataGrid(result: result, onSelect: { told.append($0) })
    grid.selected = 1
    let coordinator = GridCoordinator(grid)
    let scroll = DataGrid.makeScrollView(coordinator)
    coordinator.update(to: grid)
    let table = try #require(scroll.documentView as? NSTableView)
    #expect(table.selectedRow == 1)
    grid.selected = nil
    coordinator.update(to: grid)
    #expect(table.selectedRow == -1 && told.isEmpty)
}

/// Typing redraws the request view; a long answer beside the editor must be left alone.
@Test @MainActor func anUnchangedTextIsNotLaidOutAgain() {
    let editor = PlainEditor(text: .constant("answer"), color: .white, editable: false)
    let coordinator = editor.makeCoordinator()
    let view = NSTextView()
    editor.show(in: view, coordinator)
    #expect(view.string == "answer" && view.textColor == .white)
    var edits = 0
    let watching = NotificationCenter.default.addObserver(
        forName: NSTextStorage.didProcessEditingNotification, object: view.textStorage, queue: nil) { _ in
        MainActor.assumeIsolated { edits += 1 }
    }
    defer { NotificationCenter.default.removeObserver(watching) }
    editor.show(in: view, coordinator)
    #expect(edits == 0)
    PlainEditor(text: .constant("other"), color: .white).show(in: view, coordinator)
    #expect(view.string == "other" && view.textColor == .white && edits > 0)
}

private final class SlowSecondSearch: ElasticService {
    let asked = Mutex(0)
    let stub = StubElastic()
    func health() async throws -> String { "green" }
    func indices() async throws -> [EsIndex] { try await stub.indices() }
    func fields(index: String) async throws -> [EsField] { [] }
    func search(index: String, query: String, from: Int) async throws -> EsSearch {
        if asked.withLock({ $0 += 1; return $0 }) > 1 { try await Task.sleep(for: .seconds(60)) }
        return try await stub.search(index: index, query: query, from: from)
    }
    func request(method: String, path: String, body: String) async throws -> EsResponse {
        try await stub.request(method: method, path: path, body: body)
    }
    func close() async {}
}

/// Old rows stay while a new search runs, and it says so.
@Test @MainActor func searchingAgainShowsThatItIsSearching() async throws {
    let config = elasticConfig(Connection(groupID: UUID(), name: "s", engine: .elasticsearch, host: "h", port: 9200),
                               password: nil)
    let slow = SlowSecondSearch()
    let session = ElasticTabSession(config: config) { _ in slow }
    await session.connect()
    await session.select(index: "orders")
    let host = NSHostingView(rootView: DocumentsView(session: session))
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 600), styleMask: [.titled],
                          backing: .buffered, defer: false)
    window.contentView = host
    settle()
    #expect(try !drawnText(in: host).joined().contains("Searching"))
    let again = Task { await session.search() }
    while !session.isSearching { await Task.yield() }
    settle()
    let text = try drawnText(in: host).joined(separator: "\n")
    again.cancel()
    #expect(text.contains("Searching") && text.contains("shipped"), "\(text)")
}
