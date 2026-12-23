import AppKit
import BambooCore
import BambooKit
import SwiftUI
import Testing
@testable import BambooTable

private struct StubRedis: RedisService {
    var queueNames: [String] = ["emails"]

    static func plain(_ text: String) -> RedisText { RedisText(text: text, binary: false, cut: false) }
    static let failed = JobSummary(id: "481", name: "send-welcome", createdMs: 1_000, finishedMs: 2_000,
                                   delayedUntilMs: nil, attempts: 3, error: "SMTP connection refused", missing: false)

    func scanKeys(pattern: String, cursor: UInt64) async throws -> ScanPage {
        ScanPage(keys: [Data("cache:greeting".utf8)], cursor: 0)
    }
    func key(_ name: Data) async throws -> KeyDetail? {
        KeyDetail(typeName: "string", ttlMs: nil, size: 11, value: .text(value: Self.plain("hello there")), more: false)
    }
    func scanQueues(prefix: String, cursor: UInt64) async throws -> QueuePage {
        QueuePage(names: queueNames, cursor: 0)
    }
    func queueCounts(prefix: String, queue: String) async throws -> [StateCount] {
        [StateCount(state: .waiting, count: 12), StateCount(state: .failed, count: 3)]
    }
    func jobs(prefix: String, queue: String, state: JobState, offset: Int) async throws -> [JobSummary] {
        [Self.failed]
    }
    func job(prefix: String, queue: String, id: String) async throws -> JobDetail? {
        JobDetail(summary: Self.failed, data: Self.plain(#"{"to":"ana@example.com"}"#), options: Self.plain("{}"),
                  progress: Self.plain(""), returnValue: Self.plain(""), failure: Self.plain("SMTP connection refused"),
                  stacktrace: Self.plain(#"["Error: boom\n    at sendMail"]"#), processedMs: 1_500)
    }
    func close() async {}
}

@MainActor private func connected(_ stub: StubRedis = StubRedis()) async -> RedisTabSession {
    let config = redisConfig(Connection(groupID: UUID(), name: "c", engine: .redis, host: "h", port: 6379),
                             password: nil)
    let session = RedisTabSession(config: config, prefix: "bull") { _ in stub }
    await session.connect()
    return session
}

/// Everything the tab draws, as one text.
@MainActor private func drawn(_ session: RedisTabSession) throws -> String {
    let host = NSHostingView(rootView: RedisTabView(session: session))
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 960, height: 720), styleMask: [.titled],
                          backing: .buffered, defer: false)
    window.contentView = host
    settle()
    return try drawnText(in: host).joined(separator: "\n")
}

@Test @MainActor func queuesShowTheirNamesStatesAndFailedJobs() async throws {
    let session = await connected()
    await session.select(job: "481")
    let text = try drawn(session)
    for expected in ["emails", "Failed", "Waiting", "send-welcome", "SMTP connection refused",
                     "ana@example.com", "at sendMail"] {
        #expect(text.contains(expected), "\(expected) in:\n\(text)")
    }
}

@Test @MainActor func anEmptyServerNamesThePrefix() async throws {
    let text = try drawn(await connected(StubRedis(queueNames: [])))
    #expect(text.contains("No queue found"))
    #expect(text.contains("bull"))
}

@Test @MainActor func aSelectedKeyShowsItsTypeExpiryAndValue() async throws {
    let session = await connected()
    session.side = .keys
    await session.scanKeys()
    await session.select(key: Data("cache:greeting".utf8))
    let text = try drawn(session)
    for expected in ["cache", "string", "no expiry", "hello there"] {
        #expect(text.contains(expected), "\(expected) in:\n\(text)")
    }
}
