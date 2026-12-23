import BambooCore
import Foundation
import Testing
@testable import BambooKit

/// Against the seeded server of `scripts/test-db.sh`, through the real bridge.
@Test(.enabled(if: ProcessInfo.processInfo.environment["BAMBOO_LIVE_DB"] != nil))
@MainActor func liveQueuesAndKeysRead() async throws {
    let config = RedisConfig(host: "127.0.0.1", port: 36379, user: "reader", password: "reader-pw",
                             database: 1, tls: false, tunnel: nil)
    let session = RedisTabSession(config: config, prefix: "bull", connector: RustRedis.connect)
    await session.connect()
    #expect(session.queues == ["legacy", "modern", "paused", "paused5"])
    await session.select(queue: "legacy")
    #expect(session.jobState == .failed)
    await session.select(job: try #require(session.jobs.first).id)
    #expect(session.job?.failure.text == "SMTP connection refused")
    await session.scanKeys()
    #expect(session.keys.contains(Data("bull:legacy:id".utf8)))
    await session.select(key: Data("bull:legacy:id".utf8))
    #expect(session.keyDetail?.typeName == "string")
    #expect(session.errorMessage == nil)
    await session.close()
}
