import BambooCore
import Foundation
import Synchronization
import Testing
@testable import BambooKit

final class FakeElastic: ElasticService {
    let calls = Mutex<[String]>([])
    let failure = Mutex<CoreError?>(nil)
    let hook = Mutex<(@Sendable (String) async throws -> Void)?>(nil)
    let hits = Mutex([EsHit(id: "1", cells: ["paid", nil], source: "{}")])
    let closes = Mutex(0)

    var connector: ElasticConnector {
        { [self] _ in try check(); return self }
    }

    private func check() throws {
        if let error = failure.withLock({ $0 }) { throw error }
    }

    private func called(_ call: String) async throws {
        calls.withLock { $0.append(call) }
        if let hook = hook.withLock({ $0 }) { try await hook(call) }
        try check()
    }

    func health() async throws -> String { try await called("health"); return "yellow" }

    func indices() async throws -> [EsIndex] {
        try await called("indices")
        return [".kibana", "logs", "orders"].map { EsIndex(name: $0, health: "green", docs: 3, bytes: 100) }
    }

    func fields(index: String) async throws -> [EsField] {
        try await called("fields \(index)")
        return [EsField(name: "status", kind: "keyword")]
    }

    func search(index: String, query: String, from: Int) async throws -> EsSearch {
        try await called("search \(index) [\(query)] \(from)")
        let found = hits.withLock { $0 }
        return EsSearch(columns: ["status", "total"], hits: found, total: 120, atLeast: false, tookMs: 2)
    }

    func request(method: String, path: String, body: String) async throws -> EsResponse {
        try await called("request \(method) \(path) \(body)")
        return EsResponse(status: 200, body: "{}", cut: false, tookMs: 1)
    }

    func close() async { closes.withLock { $0 += 1 } }
}

@MainActor private func connected(_ fake: FakeElastic) async -> ElasticTabSession {
    let config = elasticConfig(Connection(groupID: UUID(), name: "s", engine: .elasticsearch, host: "h", port: 9200),
                               password: nil)
    let session = ElasticTabSession(config: config, connector: fake.connector)
    await session.connect()
    return session
}

private func calls(_ fake: FakeElastic) -> [String] { fake.calls.withLock { $0 } }

@Test @MainActor func elasticListsIndicesWithoutSystemOnes() async {
    let session = await connected(FakeElastic())
    #expect(session.state == .ready && session.health == "yellow")
    #expect(session.shownIndices.map(\.name) == ["logs", "orders"])
    session.showsSystem = true
    session.indexFilter = "KIB"
    #expect(session.shownIndices.map(\.name) == [".kibana"])
}

@Test @MainActor func elasticSelectsSearchesAndPages() async {
    let fake = FakeElastic()
    let session = await connected(fake)
    await session.select(index: "orders")
    #expect(session.result?.total == 120 && session.fields.map(\.name) == ["status"])
    session.query = "status:paid"
    await session.search()
    await session.show(page: 1)
    #expect(calls(fake).last == "search orders [status:paid] 50")
    #expect(session.page == 1 && session.hasNextPage)
    await session.show(page: 2)
    #expect(!session.hasNextPage)
    session.selectedRow = 0
    #expect(session.selectedHit?.id == "1")
    let grid = session.grid
    #expect(grid?.columns.map(\.name) == ["_id", "status", "total"])
    #expect(grid?.rows == [[.text(value: "1", truncated: false), .text(value: "paid", truncated: false), .null]])
}

@Test @MainActor func elasticDropsALateAnswer() async {
    let fake = FakeElastic()
    let session = await connected(fake)
    let (stream, open) = AsyncStream.makeStream(of: Void.self)
    let (arrived, arrive) = AsyncStream.makeStream(of: Void.self)
    fake.hook.withLock {
        $0 = { call in
            guard call.hasPrefix("search logs") else { return }
            arrive.yield()
            for await _ in stream { break }
        }
    }
    let slow = Task { await session.select(index: "logs") }
    for await _ in arrived { break }
    await session.select(index: "orders")
    fake.hits.withLock { $0 = [] }
    open.yield()
    await slow.value
    #expect(session.index == "orders" && session.result?.hits.count == 1)
}

@Test @MainActor func elasticShowsErrorsAndKeepsGoing() async {
    let fake = FakeElastic()
    let session = await connected(fake)
    await session.select(index: "orders")
    fake.failure.withLock { $0 = .Database(message: "failed to parse query") }
    session.query = "("
    await session.search()
    #expect(session.errorMessage == "failed to parse query" && session.result == nil && session.state == .ready)
    fake.failure.withLock { $0 = .Unreachable(message: "refused") }
    await session.search()
    #expect(session.state == .failed("Unreachable: refused"))
}

@Test @MainActor func elasticSendsTheTypedRequest() async {
    let fake = FakeElastic()
    let session = await connected(fake)
    await session.send("\n# a note\nget  orders/_search \n{\"size\": 1}\n")
    #expect(calls(fake).last == "request GET orders/_search {\"size\": 1}")
    #expect(session.response?.status == 200)
    await session.send("nonsense")
    #expect(session.errorMessage == "Start with a method and a path, such as GET _cat/health.")
    #expect(session.response == nil)
}

@Test @MainActor func elasticTabsLiveAndCloseWithTheTab() async throws {
    let fake = FakeElastic()
    let model = AppModel(store: temporaryStore(), secrets: InMemorySecretStore(), elastic: fake.connector)
    var group = UUID()
    model.mutate { group = $0.addGroup(name: "Local", colorHex: "#6FB35A") }
    let connection = Connection(groupID: group, name: "s", engine: .elasticsearch, host: "h", port: 9200)
    model.save(connection, password: "pw")
    var tab = UUID()
    model.mutate { tab = $0.openTab(connection.id)! }
    #expect(await model.testLogin(connection, password: "pw") == "Connected")
    let session = try #require(model.elasticSession(for: tab))
    #expect(model.elasticSession(for: tab) === session)
    await session.connect()
    model.mutate { $0.closeTab(tab) }
    await model.sessionsClosed()
    #expect(fake.closes.withLock { $0 } == 2)
}

@Test @MainActor func elasticIgnoresTheErrorOfASupersededSearch() async {
    let fake = FakeElastic()
    let session = await connected(fake)
    let (stream, open) = AsyncStream.makeStream(of: Void.self)
    let (arrived, arrive) = AsyncStream.makeStream(of: Void.self)
    fake.hook.withLock {
        $0 = { call in
            guard call.hasPrefix("search logs") else { return }
            arrive.yield()
            for await _ in stream { break }
            throw CoreError.Timeout
        }
    }
    let slow = Task { await session.select(index: "logs") }
    for await _ in arrived { break }
    await session.select(index: "orders")
    open.yield()
    await slow.value
    #expect(session.errorMessage == nil && session.state == .ready && session.result != nil)
}

@Test @MainActor func elasticPagesThroughTheQueryThatWasRun() async {
    let fake = FakeElastic()
    let session = await connected(fake)
    await session.select(index: "orders")
    session.query = "a"
    await session.search()
    session.query = "half typed ("
    await session.show(page: 1)
    #expect(calls(fake).last == "search orders [a] 50")
    await session.refresh()
    #expect(calls(fake).last { $0.hasPrefix("search") } == "search orders [a] 50")
}

@Test @MainActor func elasticKeepsTheChosenDocumentOnRefresh() async {
    let fake = FakeElastic()
    let (one, two) = (EsHit(id: "1", cells: [], source: "{}"), EsHit(id: "2", cells: [], source: "{}"))
    fake.hits.withLock { $0 = [one, two] }
    let session = await connected(fake)
    await session.select(index: "orders")
    session.selectedRow = 1
    fake.hits.withLock { $0 = [two, one] }
    await session.refresh()
    #expect(session.selectedRow == 0 && session.selectedHit?.id == "2")
}

@Test @MainActor func elasticRefreshReloadsTheMapping() async {
    let fake = FakeElastic()
    let session = await connected(fake)
    await session.select(index: "orders")
    await session.refresh()
    #expect(calls(fake).filter { $0 == "fields orders" }.count == 2)
}

@Test func aRequestPastedFromWindowsIsRead() {
    let request = parseRequest("GET orders/_search\r\n{\r\n \"size\": 1\r\n}\r\n")
    #expect(request?.path == "orders/_search")
    #expect(request?.body == "{\n \"size\": 1\n}")
}
