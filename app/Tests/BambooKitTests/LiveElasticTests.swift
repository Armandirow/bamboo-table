import BambooCore
import Foundation
import Testing
@testable import BambooKit

/// Against the server of `scripts/test-db.sh`, through the real bridge, as a user who cannot write.
@Test(.enabled(if: ProcessInfo.processInfo.environment["BAMBOO_LIVE_DB"] != nil))
@MainActor func liveElasticReads() async throws {
    let config = ElasticConfig(host: "127.0.0.1", port: 39200, user: "reader", password: "reader-pw",
                               tls: false, tunnel: nil)
    let session = ElasticTabSession(config: config, connector: RustElastic.connect)
    await session.connect()
    #expect(session.state == .ready && session.health != nil)
    await session.send("GET _cluster/health")
    #expect(session.response?.status == 200)
    await session.send("DELETE nothing")
    #expect(session.response == nil && session.errorMessage?.contains("only sends requests that read") == true)
    await session.close()
}
