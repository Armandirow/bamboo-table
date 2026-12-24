import BambooCore
import Foundation
import Synchronization
import Testing
@testable import BambooKit

private func job(_ id: String, _ error: String?, at ms: UInt64 = 1) -> JobSummary {
    JobSummary(id: id, name: "n", createdMs: 1, finishedMs: ms, delayedUntilMs: nil, attempts: 1, error: error, missing: false)
}

@Test func failuresGroupByReasonWhateverTheIds() {
    let groups = failureGroups(queue: "q", jobs: [
        job("9", "Timeout after 3012 ms for a@b.fr", at: 9), job("8", "Boom"),
        job("7", "Timeout after 12 ms for c.d@e.com"),
        job("6", "No row f47ac10b-58cc-4372-a567-0e02b2c3d479"), job("5", nil),
    ])
    #expect(groups.map(\.count) == [2, 1, 1, 1] && groups[0].newestJob == "9" && groups[0].lastMs == 9)
    #expect(groups[0].message.contains("3012") && groups.contains { $0.message == "No reason given" })
    #expect(failurePattern("feedback 1") == "feedback …")
}

@Test @MainActor func failuresAreReadForEveryQueueAndOpenTheirJob() async throws {
    let fake = FakeRedis()
    let config = redisConfig(Connection(groupID: UUID(), name: "c", engine: .redis, host: "h", port: 1), password: nil)
    let session = RedisTabSession(config: config, prefix: "bull", connector: fake.connector)
    await session.connect()
    session.side = .failed
    await session.loadFailures()
    #expect(session.failures.map(\.queue) == ["emails"] && !session.isLoadingFailures)
    let group = try #require(session.failures.first?.groups.first)
    await session.open(group)
    #expect(session.side == .queues && session.queue == "emails" && session.jobState == .failed && session.job != nil)
}

@Test func idsAreOnlySearchedWhereTheyFit() {
    #expect(!TraceSession.canHold("5e-uuid", mariaType: "int") && TraceSession.canHold("5", mariaType: "bigint"))
    #expect(TraceSession.canHold("x", mariaType: "char") && !TraceSession.canHold("x", mariaType: "datetime"))
    #expect(TraceSession.clickHouseLiteral("x", type: "UUID") == nil)
    #expect(TraceSession.clickHouseLiteral(#"a'\"#, type: "LowCardinality(Nullable(String))") == #"'a\'\\'"#)
    #expect(TraceSession.clickHouseLiteral("12", type: "Nullable(UInt32)") == "12")
    for type in ["Array(String)", "Array(Int32)", "Map(String, String)", "DateTime"] {
        #expect(TraceSession.clickHouseLiteral("12", type: type) == nil, "\(type)")
    }
}

/// A search that is no longer wanted leaves no connection behind and shows nothing.
@Test @MainActor func closingATraceClosesItsConnections() async {
    let fake = FakeClickHouse()
    let gate = Turnstile()
    fake.hook.withLock { $0 = { _ in await gate.pass() } }
    let connection = Connection(groupID: UUID(), name: "c", engine: .clickhouse, host: "h", port: 1, hints: DataHints(traced: ["id"]))
    let connect = fake.connector
    let session = TraceSession(sources: [TraceSource(connection, .clickhouse {
        try await connect(clickHouseConfig(connection, password: nil))
    })])
    let search = Task { await session.search("x") }
    await gate.reached()
    await session.close()
    #expect(fake.closes.withLock { $0 } == 1)
    gate.open()
    await search.value
    #expect(fake.closes.withLock { $0 } == 1 && session.rows.isEmpty && session.notes.isEmpty && !session.isSearching)
}

/// A server that cannot be reached is told, and the others still answer.
@Test @MainActor func aTraceGoesOnWithoutAServer() async {
    let redis = FakeRedis()
    redis.data.withLock { $0.details = ["m-1": FakeRedis.detail("m-1")] }
    let group = UUID()
    let one = Connection(groupID: group, name: "queues", engine: .redis, host: "h", port: 1)
    let two = Connection(groupID: group, name: "down", engine: .mariadb, host: "h", port: 1, hints: DataHints(traced: ["id"]))
    let untraced = Connection(groupID: group, name: "plain", engine: .mariadb, host: "h", port: 1)
    let connect = redis.connector
    let session = TraceSession(sources: [
        TraceSource(one, .redis { try await connect(redisConfig(one, password: nil)) }),
        TraceSource(two, .mariadb { throw CoreError.Unreachable(message: "no route") }),
        TraceSource(untraced, .mariadb { throw CoreError.Timeout }),
    ])
    await session.search(" m-1 ")
    #expect(session.jobs.count == 2 && session.notes.map(\.connection.name) == ["down"])
    #expect(session.searchedNames == ["queues", "down"] && redis.data.withLock { $0.closes } == 1)
    await session.search("meta")
    #expect(session.jobs.isEmpty)
}

/// One mail through ClickHouse, MariaDB and Redis, against the servers of `scripts/test-db.sh`.
@Test(.enabled(if: ProcessInfo.processInfo.environment["BAMBOO_LIVE_DB"] != nil))
@MainActor func liveTraceFollowsAMail() async throws {
    let id = "f47ac10b-58cc-4372-a567-0e02b2c3d479"
    func clickhouse(_ sql: String) async throws {
        var request = URLRequest(url: try #require(URL(string: "http://127.0.0.1:38123/")))
        request.httpMethod = "POST"
        request.setValue("default", forHTTPHeaderField: "X-ClickHouse-User")
        request.setValue("bamboo-test-pw", forHTTPHeaderField: "X-ClickHouse-Key")
        request.httpBody = Data(sql.utf8)
        let (data, response) = try await URLSession.shared.data(for: request)
        #expect((response as? HTTPURLResponse)?.statusCode == 200, "\(String(decoding: data, as: UTF8.self))")
    }
    for sql in ["DROP DATABASE IF EXISTS bamboo_trace", "CREATE DATABASE bamboo_trace",
                "CREATE TABLE bamboo_trace.mail_sent (mail_id UUID, provider_id String, user_id Int32) ENGINE = MergeTree ORDER BY mail_id",
                "CREATE TABLE bamboo_trace.mail_delivered (provider_id String, n UInt8) ENGINE = MergeTree ORDER BY provider_id",
                "INSERT INTO bamboo_trace.mail_sent VALUES ('\(id)', '<p-1@x>', 7)",
                "INSERT INTO bamboo_trace.mail_delivered VALUES ('<p-1@x>', 1), ('other', 2)"] { try await clickhouse(sql) }
    let login = MariaConfig(host: "127.0.0.1", port: 33306, user: "root", password: "bamboo-test-pw",
                            database: nil, tls: false, tunnel: nil)
    let admin = try await RustMaria.connect(login)
    for sql in ["DROP DATABASE IF EXISTS bamboo_trace", "CREATE DATABASE bamboo_trace",
                "CREATE TABLE bamboo_trace.steps (id INT PRIMARY KEY, mail_id CHAR(36), KEY (mail_id))",
                "CREATE TABLE bamboo_trace.notes (id INT PRIMARY KEY, mail_id VARCHAR(50))",
                "CREATE TABLE bamboo_trace.counts (mail_id INT PRIMARY KEY)",
                "INSERT INTO bamboo_trace.steps VALUES (1, '\(id)'), (2, 'x')", "INSERT INTO bamboo_trace.counts VALUES (0)"] {
        _ = try await admin.run(sql, access: .readWrite)
    }
    let group = UUID()
    let ch = Connection(groupID: group, name: "events", engine: .clickhouse, host: "127.0.0.1", port: 38123, user: "reader",
                        hints: DataHints(traced: ["mail_id", "provider_id"]))
    let db = Connection(groupID: group, name: "shop", engine: .mariadb, host: "127.0.0.1", port: 33306, user: "root",
                        database: "bamboo_trace", hints: DataHints(traced: ["mail_id"]))
    let session = TraceSession(sources: [
        TraceSource(ch, .clickhouse { try await RustClickHouse.connect(clickHouseConfig(ch, password: "reader-pw")) }),
        TraceSource(db, .mariadb { try await RustMaria.connect(mariaConfig(db, password: "bamboo-test-pw")) }),
    ])
    await session.search(id)
    #expect(session.rows.map { "\($0.table) \($0.rows.count)" }.sorted() == ["mail_delivered 1", "mail_sent 1", "steps 1"])
    #expect(session.notes.map(\.text) == ["Not searched, as no index starts with it: notes.mail_id"], "\(session.notes.map(\.text))")

    let redis = Connection(groupID: group, name: "queues", engine: .redis, host: "127.0.0.1", port: 36379, user: "reader", database: "1")
    let jobs = TraceSession(sources: [TraceSource(redis, .redis {
        try await RustRedis.connect(redisConfig(redis, password: "reader-pw"))
    })])
    await jobs.search("1")
    #expect(!jobs.jobs.isEmpty && jobs.notes.isEmpty, "\(jobs.notes.map(\.text))")
    try await clickhouse("DROP DATABASE bamboo_trace")
    _ = try await admin.run("DROP DATABASE bamboo_trace", access: .readWrite)
    await admin.close()
}
