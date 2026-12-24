import BambooCore
import Foundation
import Testing
@testable import BambooKit

/// Against the server of `scripts/test-db.sh`, through the real bridge.
@Test(.enabled(if: ProcessInfo.processInfo.environment["BAMBOO_LIVE_DB"] != nil))
@MainActor func liveClickHouseReads() async throws {
    let config = ClickHouseConfig(host: "127.0.0.1", port: 38123, user: nil, password: "bamboo-test-pw",
                                  database: nil, tls: false, tunnel: nil)
    let session = ClickHouseTabSession(config: config, connector: RustClickHouse.connect,
                                       levels: { ConfirmationLevels(reads: .none, changes: .none) })
    await session.connect()
    #expect(session.state == .ready && session.errorMessage == nil)
    await session.run(sql: "SELECT number FROM numbers(3)", selection: NSRange())
    #expect(session.queryResult?.rows.count == 3)
    await session.run(sql: "SYSTEM STOP MERGES", selection: NSRange())
    #expect(session.queryResult == nil && session.queryError?.contains("only reads") == true)
    await session.close()
}
