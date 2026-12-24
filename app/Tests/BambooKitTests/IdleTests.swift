import BambooCore
import Foundation
import Synchronization
import Testing
@testable import BambooKit

private let start = NSRange(location: 0, length: 0)
private let quiet = ConfirmationLevels(reads: .none, changes: .none)

@MainActor private struct Bench {
    let model: AppModel
    let group: UUID

    init(maria: FakeMaria = FakeMaria(), redis: FakeRedis = FakeRedis(), elastic: FakeElastic = FakeElastic(),
         clickhouse: FakeClickHouse = FakeClickHouse(), claude: FakeClaude = FakeClaude()) {
        model = AppModel(store: temporaryStore(), secrets: InMemorySecretStore(), maria: maria.connector,
                         redis: redis.connector, elastic: elastic.connector, clickhouse: clickhouse.connector,
                         claude: { _, _, _ in claude })
        model.idleMinutes = { 15 }
        var id = UUID()
        model.mutate { id = $0.addGroup(name: "Local", colorHex: "#6FB35A") }
        group = id
    }

    func tab(_ engine: Engine) -> UUID {
        let connection = Connection(groupID: group, name: "c", engine: engine, host: "h", port: 1)
        model.save(connection, password: "pw")
        var tab = UUID()
        model.mutate { tab = $0.openTab(connection.id)! }
        return tab
    }

    /// What the app does now and then, as if this many minutes had passed.
    func pass(minutes: Double) async {
        // Column names load in the background, which counts as a request.
        for tab in model.workspace.tabs { await model.session(for: tab.id)?.namesLoaded() }
        model.closeIdle(at: Date().addingTimeInterval(minutes * 60))
        await model.sessionsClosed()
    }
}

@Test @MainActor func anIdleTabSleepsAndWakes() async throws {
    let fake = FakeMaria()
    let bench = Bench(maria: fake)
    let session = try #require(bench.model.session(for: bench.tab(.mariadb)))
    await session.connect()
    await session.select(table: "people")
    await session.run(sql: "SELECT 1", selection: start)
    session.addRow(in: try #require(TableShape(session.content!)))
    await bench.pass(minutes: 14)
    #expect(fake.log.withLock { $0.closes } == 0)
    await bench.pass(minutes: 16)
    await bench.pass(minutes: 17)
    #expect(fake.log.withLock { $0.closes } == 1 && session.state == .ready && !session.closedForInactivity)
    #expect(session.content != nil && session.queryResult != nil && session.pendingCount == 1 && session.table == "people")

    fake.log.withLock { $0.runs = [] }
    await session.run(sql: "INSERT INTO people VALUES (3)", selection: start)
    #expect(fake.log.withLock { $0.connects } == 2 && session.closedForInactivity)
    #expect(fake.log.withLock { $0.runs.map(\.0) } == ["USE `shop`", "INSERT INTO people VALUES (3)"])
}

@Test @MainActor func everyEngineTellsWhetherItsTabIsConnected() async throws {
    let (maria, redis, elastic, clickhouse) = (FakeMaria(), FakeRedis(), FakeElastic(), FakeClickHouse())
    let bench = Bench(maria: maria, redis: redis, elastic: elastic, clickhouse: clickhouse)
    let model = bench.model
    let tabs = [Engine.mariadb, .redis, .elasticsearch, .clickhouse].map(bench.tab)
    func links() -> [TabLink] { tabs.map(model.link) }
    let session = try #require(model.session(for: tabs[0]))
    func reconnect() async {
        await session.reconnect()
        await model.redisSession(for: tabs[1])?.reconnect()
        await model.elasticSession(for: tabs[2])?.reconnect()
        await model.clickHouseSession(for: tabs[3])?.reconnect()
    }
    let everywhere = { (link: TabLink) in [TabLink](repeating: link, count: 4) }
    #expect(links() == everywhere(.closed))
    await reconnect()
    #expect(links() == everywhere(.open))
    await bench.pass(minutes: 16)
    #expect(links() == everywhere(.closed))
    await session.run(sql: "SELECT 1", selection: start)
    #expect(links() == [.open, .closed, .closed, .closed])

    let off = CoreError.Unreachable(message: "off")
    maria.failure.withLock { $0 = off }
    redis.failure.withLock { $0 = off }
    elastic.failure.withLock { $0 = off }
    clickhouse.failure.withLock { $0 = off }
    await reconnect()
    #expect(links() == everywhere(.failed))
    model.mutate { $0.closeTab(tabs[0]) }
    #expect(model.link(tabs[0]) == .closed)
    await model.sessionsClosed()
}

@Test @MainActor func aLostConnectionShowsAsFailedUntilItIsBack() async throws {
    let bench = Bench()
    let tab = bench.tab(.mariadb)
    let session = try #require(bench.model.session(for: tab))
    await session.connect()
    await session.fail(CoreError.ConnectionLost(message: "gone"))
    #expect(bench.model.link(tab) == .failed)
    await session.reconnect()
    #expect(bench.model.link(tab) == .open)
}

@Test @MainActor func aFailedWakeShowsAsFailed() async throws {
    let fake = FakeMaria()
    let bench = Bench(maria: fake)
    let tab = bench.tab(.mariadb)
    let session = try #require(bench.model.session(for: tab))
    await session.connect()
    await bench.pass(minutes: 16)
    fake.failure.withLock { $0 = .Unreachable(message: "off") }
    await session.run(sql: "SELECT 1", selection: start)
    #expect(bench.model.link(tab) == .failed)
}

@Test @MainActor func aReplacedSessionNoLongerSpeaksForItsTab() async throws {
    let bench = Bench()
    let tab = bench.tab(.mariadb)
    let old = try #require(bench.model.session(for: tab))
    await old.connect()
    var connection = bench.model.workspace.connections[0]
    connection.host = "elsewhere"
    bench.model.save(connection, password: "pw")
    #expect(bench.model.link(tab) == .closed)
    let new = try #require(bench.model.session(for: tab))
    #expect(new !== old)
    await new.connect()
    await old.close()
    await bench.model.sessionsClosed()
    #expect(bench.model.link(tab) == .open)
}

@Test func connectionsCloseAfterFiveMinutesByDefault() {
    #expect(AppModel.defaultIdleMinutes == 5)
}

@Test @MainActor func aRunningQueryKeepsTheConnection() async throws {
    let (fake, gate) = (FakeMaria(), Turnstile())
    let bench = Bench(maria: fake)
    let session = try #require(bench.model.session(for: bench.tab(.mariadb)))
    await session.connect()
    fake.runHook.withLock { $0 = { if $0 == "SELECT slow" { await gate.pass() } } }
    let work = Task { await session.run(sql: "SELECT slow", selection: start) }
    await gate.reached()
    await bench.pass(minutes: 60)
    #expect(fake.log.withLock { $0.closes } == 0)
    gate.open()
    await work.value
    await bench.pass(minutes: 60)
    #expect(fake.log.withLock { $0.closes } == 1)
}

@Test @MainActor func neverMeansNever() async throws {
    let fake = FakeMaria()
    let bench = Bench(maria: fake)
    bench.model.idleMinutes = { 0 }
    await bench.model.session(for: bench.tab(.mariadb))?.connect()
    await bench.pass(minutes: 10_000)
    #expect(fake.log.withLock { $0.closes } == 0)
}

@Test @MainActor func eachTabHasItsClock() async throws {
    let bench = Bench()
    let old = try #require(bench.model.session(for: bench.tab(.mariadb)))
    let recent = try #require(bench.model.session(for: bench.tab(.mariadb)))
    await old.connect()
    await recent.connect()
    await recent.namesLoaded()
    recent.idle.lastUse = Date().addingTimeInterval(10 * 60)
    await bench.pass(minutes: 16)
    #expect(old.service == nil && recent.service != nil)
}

@Test @MainActor func twoRequestsWakeOnce() async throws {
    let fake = FakeMaria()
    let bench = Bench(maria: fake)
    let session = try #require(bench.model.session(for: bench.tab(.mariadb)))
    await session.connect()
    await session.select(table: "people")
    await bench.pass(minutes: 16)
    fake.log.withLock { ($0.runs, $0.browses) = ([], []) }
    async let query: Void = session.run(sql: "SELECT 1", selection: start)
    async let page: Void = session.reloadContent()
    _ = await (query, page)
    #expect(fake.log.withLock { $0.connects } == 2)
    #expect(fake.log.withLock { $0.runs.filter { $0.0 == "SELECT 1" }.count == 1 && $0.browses.count == 1 })
}

@Test @MainActor func aFailedWakeSendsNothing() async throws {
    let fake = FakeMaria()
    let bench = Bench(maria: fake)
    let session = try #require(bench.model.session(for: bench.tab(.mariadb)))
    await session.connect()
    await bench.pass(minutes: 16)
    fake.log.withLock { $0.runs = [] }
    fake.failure.withLock { $0 = .Unreachable(message: "off") }
    await session.run(sql: "INSERT INTO people VALUES (3)", selection: start)
    #expect(session.state == .failed("Unreachable: off") && !session.isRunning)
    fake.failure.withLock { $0 = nil }
    await session.reconnect()
    #expect(session.state == .ready && fake.log.withLock { $0.runs.isEmpty })
}

@Test @MainActor func closingWhileConnectingClosesTheLateConnection() async {
    let (fake, gate) = (FakeMaria(), Turnstile())
    let session = TabSession(config: testConfig, connector: { _ in await gate.pass(); return fake }, levels: { quiet })
    let work = Task { await session.connect() }
    await gate.reached()
    await session.close()
    gate.open()
    await work.value
    #expect(fake.log.withLock { $0.closes } == 1 && session.service == nil)
}

@Test @MainActor func closingWhileWakingClosesTheLateConnection() async throws {
    let (fake, gate) = (FakeMaria(), Turnstile())
    let first = Mutex(true)
    let session = TabSession(config: testConfig, connector: { _ in
        if !first.withLock({ let was = $0; $0 = false; return was }) { await gate.pass() }
        return fake
    }, levels: { quiet })
    await session.connect()
    await session.namesLoaded()
    await session.sleep()
    let work = Task { await session.run(sql: "SELECT 1", selection: start) }
    await gate.reached()
    await session.close()
    gate.open()
    await work.value
    #expect(fake.log.withLock { $0.closes } == 2 && session.service == nil)
    #expect(fake.log.withLock { $0.runs.isEmpty })
}

@Test @MainActor func theOtherEnginesSleepAndWakeToo() async throws {
    let (redis, elastic, house) = (FakeRedis(), FakeElastic(), FakeClickHouse())
    let bench = Bench(redis: redis, elastic: elastic, clickhouse: house)
    let one = try #require(bench.model.redisSession(for: bench.tab(.redis)))
    let two = try #require(bench.model.elasticSession(for: bench.tab(.elasticsearch)))
    let three = try #require(bench.model.clickHouseSession(for: bench.tab(.clickhouse)))
    await one.connect()
    await two.connect()
    await three.connect()
    await bench.pass(minutes: 16)
    #expect(redis.data.withLock { $0.closes } == 1 && elastic.closes.withLock { $0 } == 1 && house.closes.withLock { $0 } == 1)
    #expect(one.state == .ready && !one.queues.isEmpty && !two.indices.isEmpty && !three.tables.isEmpty)
    await one.refreshCounts()
    await two.select(index: "logs")
    await three.run(sql: "SELECT 1", selection: start)
    #expect(redis.data.withLock { $0.connects } == 2 && one.closedForInactivity)
    #expect(two.result != nil && two.closedForInactivity)
    #expect(three.queryResult != nil && three.closedForInactivity)
}

@Test @MainActor func claudesConnectionSleepsToo() async throws {
    let fake = FakeMaria()
    let bench = Bench(maria: fake)
    let tab = bench.tab(.mariadb)
    let session = try #require(bench.model.session(for: tab))
    await session.connect()
    await session.select(table: "people")
    let chat = try #require(bench.model.claudeChat(for: tab))
    #expect(await !chat.call("list_tables", [:]).isError)
    #expect(fake.log.withLock { $0.connects } == 2)
    await bench.pass(minutes: 16)
    #expect(fake.log.withLock { $0.closes } == 2)
    #expect(await !chat.call("list_tables", [:]).isError)
    #expect(fake.log.withLock { $0.connects } == 3)
}

@Test @MainActor func shutDownClosesEverything() async throws {
    let (fake, claude) = (FakeMaria(), FakeClaude())
    let bench = Bench(maria: fake, claude: claude)
    let (one, two) = (bench.tab(.mariadb), bench.tab(.mariadb))
    await bench.model.session(for: one)?.connect()
    await bench.model.session(for: two)?.connect()
    await bench.model.claudeChat(for: one)?.send("hello", context: "")
    await bench.model.shutDown()
    #expect(fake.log.withLock { $0.closes } == 2 && claude.ended.withLock { $0 })
    // A view drawn meanwhile must not open another.
    #expect(bench.model.session(for: one) == nil)
}

@Test @MainActor func shutDownDoesNotWaitForever() async throws {
    let (fake, gate) = (FakeMaria(), Turnstile())
    let bench = Bench(maria: fake)
    await bench.model.session(for: bench.tab(.mariadb))?.connect()
    fake.closeHook.withLock { $0 = { await gate.pass() } }
    let clock = ContinuousClock()
    let took = await clock.measure { await bench.model.shutDown(limit: .milliseconds(50)) }
    #expect(took < .seconds(1))
    gate.open()
}

@Test @MainActor func onlyWritesCountAsWriting() async throws {
    let (fake, read, write) = (FakeMaria(), Turnstile(), Turnstile())
    let bench = Bench(maria: fake)
    let session = try #require(bench.model.session(for: bench.tab(.mariadb)))
    await session.connect()
    fake.runHook.withLock {
        $0 = { sql in
            if sql.hasPrefix("SELECT") { await read.pass() }
            if sql.hasPrefix("INSERT") { await write.pass() }
        }
    }
    let first = Task { await session.run(sql: "SELECT 1", selection: start) }
    await read.reached()
    #expect(!bench.model.isWriting)
    read.open()
    await first.value
    let second = Task { await session.run(sql: "INSERT INTO people VALUES (3)", selection: start) }
    await write.reached()
    #expect(bench.model.isWriting)
    write.open()
    await second.value
    #expect(!bench.model.isWriting)
}

/// Closing the connection would undo it without a word.
@Test @MainActor func anOpenTransactionKeepsTheConnection() async throws {
    let fake = FakeMaria()
    let bench = Bench(maria: fake)
    let tab = bench.tab(.mariadb)
    let session = try #require(bench.model.session(for: tab))
    await session.connect()
    let chat = try #require(bench.model.claudeChat(for: tab))
    _ = await chat.call("list_tables", [:])
    for open in [true, nil] {
        fake.inTransaction.withLock { $0 = open }
        await bench.pass(minutes: 60)
        #expect(fake.log.withLock { $0.closes } == 0 && session.service != nil)
    }
    fake.inTransaction.withLock { $0 = false }
    await bench.pass(minutes: 60)
    #expect(fake.log.withLock { $0.closes } == 2 && session.service == nil)
}
