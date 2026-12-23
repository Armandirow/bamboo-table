import BambooCore
import Foundation
import Synchronization
@testable import BambooKit

/// Records calls and answers from canned data.
final class FakeRedis: RedisService {
    struct Data_: Sendable {
        var connects = 0
        var closes = 0
        /// Each request, as "name argument…".
        var calls: [String] = []
        var configs: [RedisConfig] = []
        /// Queue pages by cursor.
        var queuePages: [UInt64: QueuePage] = [0: QueuePage(names: ["emails", "invoices"], cursor: 0)]
        /// Key pages by cursor.
        var keyPages: [UInt64: ScanPage] = [0: ScanPage(keys: [Data("cache:1".utf8), Data("session".utf8)], cursor: 0)]
        var counts: [String: [JobState: UInt64]] = ["emails": [.waiting: 2, .failed: 1], "invoices": [.waiting: 1]]
        var jobs: [JobSummary] = [FakeRedis.summary("1")]
        var details: [String: JobDetail] = ["1": FakeRedis.detail("1")]
        var keys: [Data: KeyDetail] = [Data("cache:1".utf8): FakeRedis.text("cached value")]
    }

    let data = Mutex(Data_())
    let failure = Mutex<CoreError?>(nil)
    /// Runs before an answer, and may wait or throw.
    let hook = Mutex<(@Sendable (String) async throws -> Void)?>(nil)

    static func summary(_ id: String, error: String? = "SMTP connection refused") -> JobSummary {
        JobSummary(id: id, name: "send-welcome", createdMs: 1_000, finishedMs: 2_000, delayedUntilMs: nil,
                   attempts: 3, error: error, missing: false)
    }

    static func plain(_ text: String) -> RedisText { RedisText(text: text, binary: false, cut: false) }

    static func detail(_ id: String) -> JobDetail {
        JobDetail(summary: summary(id), data: plain(#"{"to":"ana@example.com"}"#), options: plain(#"{"attempts":3}"#),
                  progress: plain("0"), returnValue: plain(""), failure: plain("SMTP connection refused"),
                  stacktrace: plain(#"["Error: SMTP connection refused\n    at send"]"#), processedMs: 1_500)
    }

    static func text(_ value: String) -> KeyDetail {
        KeyDetail(typeName: "string", ttlMs: nil, size: UInt64(value.utf8.count),
                  value: .text(value: plain(value)), more: false)
    }

    var connector: RedisConnector {
        { [self] config in
            data.withLock { $0.connects += 1; $0.configs.append(config) }
            try check()
            return self
        }
    }

    private func check() throws {
        if let error = failure.withLock({ $0 }) { throw error }
    }

    private func called(_ call: String) async throws {
        data.withLock { $0.calls.append(call) }
        if let hook = hook.withLock({ $0 }) { try await hook(call) }
        try check()
    }

    func scanKeys(pattern: String, cursor: UInt64) async throws -> ScanPage {
        try await called("scanKeys \(pattern) \(cursor)")
        return data.withLock { $0.keyPages[cursor] ?? ScanPage(keys: [], cursor: 0) }
    }

    func key(_ name: Data) async throws -> KeyDetail? {
        try await called("key \(String(decoding: name, as: UTF8.self))")
        return data.withLock { $0.keys[name] }
    }

    func scanQueues(prefix: String, cursor: UInt64) async throws -> QueuePage {
        try await called("scanQueues \(prefix) \(cursor)")
        return data.withLock { $0.queuePages[cursor] ?? QueuePage(names: [], cursor: 0) }
    }

    func queueCounts(prefix: String, queue: String) async throws -> [StateCount] {
        try await called("queueCounts \(queue)")
        return data.withLock { data in (data.counts[queue] ?? [:]).map { StateCount(state: $0.key, count: $0.value) } }
    }

    func jobs(prefix: String, queue: String, state: JobState, offset: Int) async throws -> [JobSummary] {
        try await called("jobs \(queue) \(state) \(offset)")
        return data.withLock { $0.jobs }
    }

    func job(prefix: String, queue: String, id: String) async throws -> JobDetail? {
        try await called("job \(queue) \(id)")
        return data.withLock { $0.details[id] }
    }

    func close() async {
        data.withLock { $0.closes += 1 }
    }
}
