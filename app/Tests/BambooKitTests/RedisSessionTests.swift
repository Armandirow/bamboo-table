import BambooCore
import Foundation
import Testing
@testable import BambooKit

@MainActor private func connected(_ fake: FakeRedis) async -> RedisTabSession {
    let config = redisConfig(Connection(groupID: UUID(), name: "c", engine: .redis, host: "h", port: 6379),
                             password: nil)
    let session = RedisTabSession(config: config, prefix: "bull", connector: fake.connector)
    await session.connect()
    return session
}

/// Holds a request until the test lets it go.
private actor Gate {
    private var waiting: [CheckedContinuation<Void, Never>] = []
    private var isOpen = false
    private(set) var reached = false

    func wait() async {
        reached = true
        if !isOpen { await withCheckedContinuation { waiting.append($0) } }
    }

    func open() {
        isOpen = true
        waiting.forEach { $0.resume() }
        waiting = []
    }

    func arrival() async {
        while !reached { await Task.yield() }
    }
}

private func calls(_ fake: FakeRedis) -> [String] { fake.data.withLock { $0.calls } }

@Test @MainActor func connectingListsQueuesWithCountsAndOpensTheFirst() async {
    let fake = FakeRedis()
    fake.data.withLock {
        $0.queuePages = [0: QueuePage(names: ["invoices"], cursor: 7),
                         7: QueuePage(names: ["emails", "invoices"], cursor: 0)]
    }
    let session = await connected(fake)
    #expect(session.state == .ready)
    #expect(session.queues == ["emails", "invoices"])
    #expect(session.counts["emails"]?[.waiting] == 2)
    #expect(session.counts["invoices"]?[.waiting] == 1)
    // The first found is shown while the scan goes on.
    #expect(session.queue == "invoices")
    #expect(session.jobState == .waiting)
    #expect(session.jobs.map(\.id) == ["1"])
}

@Test @MainActor func aQueueWithFailuresOpensOnThem() async {
    let fake = FakeRedis()
    let session = await connected(fake)
    #expect(session.queue == "emails")
    #expect(session.jobState == .failed)
    #expect(calls(fake).contains("jobs emails failed 0"))
    await session.show(page: 1)
    #expect(calls(fake).last == "jobs emails failed 50")
    #expect(session.page == 1)
}

@Test @MainActor func noQueueLeavesAnEmptyList() async {
    let fake = FakeRedis()
    fake.data.withLock { $0.queuePages = [:] }
    let session = await connected(fake)
    #expect(session.queues.isEmpty && session.queue == nil && session.jobs.isEmpty)
}

@Test @MainActor func aLateAnswerForAnotherQueueIsDropped() async {
    let fake = FakeRedis()
    let session = await connected(fake)
    let gate = Gate()
    fake.hook.withLock { $0 = { call in if call == "jobs emails active 0" { await gate.wait() } } }
    let slow = Task { await session.select(state: .active) }
    await gate.arrival()
    fake.data.withLock { $0.jobs = [FakeRedis.summary("9")] }
    await session.select(queue: "invoices")
    fake.data.withLock { $0.jobs = [FakeRedis.summary("late")] }
    await gate.open()
    await slow.value
    #expect(session.queue == "invoices")
    #expect(session.jobs.map(\.id) == ["9"])
}

@Test @MainActor func aVanishedJobIsReported() async {
    let session = await connected(FakeRedis())
    await session.select(job: "1")
    #expect(session.job?.summary.id == "1" && !session.jobGone)
    await session.select(job: "gone")
    #expect(session.job == nil && session.jobGone && session.jobID == "gone")
}

@Test @MainActor func scanPausesPastTheLimitAndContinues() async {
    let fake = FakeRedis()
    let many = (0..<10_001).map { Data("k\($0)".utf8) }
    fake.data.withLock {
        $0.keyPages = [0: ScanPage(keys: many, cursor: 5),
                       5: ScanPage(keys: [many[0], Data("z".utf8)], cursor: 0)]
    }
    let session = await connected(fake)
    await session.scanKeys()
    #expect(session.keys.count == 10_001 && session.keysPaused && !session.isScanning)
    await session.continueScan()
    #expect(session.keys.count == 10_002 && !session.keysPaused)
    #expect(session.keys.last == Data("z".utf8))
}

@Test @MainActor func aNewFilterStopsTheOlderScan() async {
    let fake = FakeRedis()
    fake.data.withLock { $0.keyPages = [0: ScanPage(keys: [Data("old".utf8)], cursor: 3)] }
    let session = await connected(fake)
    let gate = Gate()
    fake.hook.withLock { $0 = { call in if call == "scanKeys * 3" { await gate.wait() } } }
    let slow = Task { await session.scanKeys() }
    await gate.arrival()
    fake.data.withLock { $0.keyPages = [0: ScanPage(keys: [Data("cache:1".utf8)], cursor: 0)] }
    session.keyFilter = "cache[1]"
    await session.scanKeys()
    await gate.open()
    await slow.value
    #expect(session.keys == [Data("cache:1".utf8)])
    #expect(calls(fake).last == #"scanKeys *cache\[1\]* 0"#)
    session.keyFilter = "user:*"
    await session.scanKeys()
    #expect(calls(fake).last == "scanKeys user:* 0")
}

@Test @MainActor func closingStopsTheScan() async {
    let fake = FakeRedis()
    fake.data.withLock {
        $0.keyPages = [0: ScanPage(keys: [], cursor: 1), 1: ScanPage(keys: [], cursor: 2)]
    }
    let session = await connected(fake)
    let gate = Gate()
    fake.hook.withLock { $0 = { call in if call == "scanKeys * 1" { await gate.wait() } } }
    let scan = Task { await session.scanKeys() }
    await gate.arrival()
    await session.close()
    await gate.open()
    await scan.value
    #expect(calls(fake).last == "scanKeys * 1")
    #expect(fake.data.withLock { $0.closes } == 1)
}

@Test @MainActor func aSelectedKeyIsReadAndAMissingOneSaysSo() async {
    let session = await connected(FakeRedis())
    await session.select(key: Data("cache:1".utf8))
    #expect(session.keyDetail?.typeName == "string" && !session.keyGone)
    await session.select(key: Data("expired".utf8))
    #expect(session.keyDetail == nil && session.keyGone)
}

@Test @MainActor func refreshingDropsQueuesThatAreGone() async {
    let fake = FakeRedis()
    let session = await connected(fake)
    fake.data.withLock { $0.queuePages = [0: QueuePage(names: ["invoices"], cursor: 0)] }
    await session.refresh()
    #expect(session.queues == ["invoices"] && session.queue == "invoices")
}

@Test @MainActor func refreshShowsWhatIsOnScreenBeforeScanningAgain() async {
    let fake = FakeRedis()
    let session = await connected(fake)
    await session.select(job: "1")
    let queues = Gate()
    fake.hook.withLock { $0 = { call in if call == "scanQueues bull 0" { await queues.wait() } } }
    fake.data.withLock {
        $0.jobs = [FakeRedis.summary("2")]
        $0.details["1"] = nil
    }
    let first = Task { await session.refresh() }
    await queues.arrival()
    #expect(session.jobs.map(\.id) == ["2"] && session.jobGone)
    await queues.open()
    await first.value

    session.side = .keys
    await session.scanKeys()
    await session.select(key: Data("cache:1".utf8))
    let keys = Gate()
    fake.hook.withLock { $0 = { call in if call == "scanKeys * 0" { await keys.wait() } } }
    fake.data.withLock { $0.keys[Data("cache:1".utf8)] = FakeRedis.text("new value") }
    let second = Task { await session.refresh() }
    await keys.arrival()
    #expect(session.keyDetail == FakeRedis.text("new value"))
    await keys.open()
    await second.value
}

@Test @MainActor func aRefusedCommandKeepsTheScreen() async {
    let fake = FakeRedis()
    let session = await connected(fake)
    fake.failure.withLock { $0 = .Database(message: "no permissions to run the 'hget' command") }
    await session.select(job: "1")
    #expect(session.state == .ready)
    #expect(session.errorMessage == "no permissions to run the 'hget' command")
    #expect(!session.jobGone)
    #expect(session.queues == ["emails", "invoices"])
}

@Test @MainActor func aLostConnectionFailsTheTab() async {
    let fake = FakeRedis()
    let session = await connected(fake)
    fake.failure.withLock { $0 = .ConnectionLost(message: "reset") }
    await session.select(state: .active)
    #expect(session.state == .failed("Connection lost: reset"))
    fake.failure.withLock { $0 = nil }
    await session.reconnect()
    #expect(session.state == .ready)
}

@Test @MainActor func redisTabsGetASessionAndLoseItWithTheTab() async throws {
    let fake = FakeRedis()
    let model = AppModel(store: temporaryStore(), secrets: InMemorySecretStore(), redis: fake.connector)
    var group = UUID()
    model.mutate { group = $0.addGroup(name: "Local", colorHex: "#6FB35A") }
    var connection = Connection(groupID: group, name: "c", engine: .redis, host: "h", port: 6379, queuePrefix: "jobs")
    model.save(connection, password: "pw")
    var tab = UUID()
    model.mutate { tab = $0.openTab(connection.id)! }

    let session = try #require(model.redisSession(for: tab))
    #expect(model.redisSession(for: tab) === session)
    #expect(model.session(for: tab) == nil)
    #expect(session.prefix == "jobs")
    await session.connect()

    connection.port = 6380
    model.save(connection, password: nil)
    await model.sessionsClosed()
    #expect(fake.data.withLock { $0.closes } == 1)

    let second = try #require(model.redisSession(for: tab))
    #expect(second !== session)
    await second.connect()
    model.mutate { $0.closeTab(tab) }
    await model.sessionsClosed()
    #expect(fake.data.withLock { $0.closes } == 2)
}
