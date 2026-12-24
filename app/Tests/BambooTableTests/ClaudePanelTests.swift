import AppKit
import BambooCore
@testable import BambooKit
import SwiftUI
import Testing
@testable import BambooTable

private struct StubTools: DatabaseTools {
    var canChange: Bool { true }
    @MainActor var place: String? { "warehouse" }
    func holdsTransaction() async -> Bool { false }
    func change(sql: String, on place: String?) async throws -> QueryResult { fatalError() }
    func tables() async throws -> String { "" }
    func describe(table: String) async throws -> String { "" }
    func run(sql: String, on place: String?) async throws -> QueryResult { fatalError() }
    func cancel() async {}
    func close() async {}
}

private struct SilentClaude: ClaudeProcess {
    let lines: AsyncStream<String>
    var errors: String { "" }
    func write(_ line: String) {}
    func terminate() {}
}

/// The answer shows with its code apart, and a query asks before it runs.
@Test @MainActor func claudePanelShowsTheAnswerAndAsksBeforeAQuery() async throws {
    let (lines, output) = AsyncStream.makeStream(of: String.self)
    let chat = ClaudeChat(engine: "MariaDB", tools: StubTools(), levels: { ConfirmationLevels(reads: .once, changes: .once) }) { _, _, _ in
        SilentClaude(lines: lines)
    }
    let host = NSHostingView(rootView: ClaudeConversation(chat: chat, context: { "" }, insert: { _ in }))
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 340, height: 700), styleMask: [.titled],
                          backing: .buffered, defer: false)
    window.contentView = host
    settle()
    var text = try drawnText(in: host).joined(separator: " ")
    #expect(text.contains("sent to Anthropic"), "\(text)")

    await chat.send("join them", context: "")
    for line in [
        #"{"type":"stream_event","event":{"type":"content_block_start","content_block":{"type":"text"}}}"#,
        #"{"type":"stream_event","event":{"type":"content_block_delta","delta":{"type":"text_delta","text":"Here is **the join**:\n```sql\nSELECT joined\n```"}}}"#,
    ] { output.yield(line) }
    for _ in 0..<200 where chat.entries.count < 2 { try await Task.sleep(for: .milliseconds(5)) }
    let asked = Task { await chat.call("run_query", ["sql": "SELECT waiting"]) }
    for _ in 0..<200 where chat.waiting == nil { try await Task.sleep(for: .milliseconds(5)) }
    settle()
    text = try drawnText(in: host).joined(separator: " ")
    for expected in ["join them", "the join", "SELECT joined", "To editor", "SELECT waiting", "Run this query?", "Stop"] {
        #expect(text.contains(expected), "\(expected) in: \(text)")
    }
    chat.answer(try #require(chat.waiting), allow: false)
    _ = await asked.value
    let change = Task { await chat.call("run_change", ["sql": "CALL mystery()"]) }
    for _ in 0..<200 where chat.waiting == nil { try await Task.sleep(for: .milliseconds(5)) }
    settle()
    let warned = try drawnText(in: host).joined(separator: " ")
    for expected in ["Run this change?", "does not recognise", "It runs in warehouse."] {
        #expect(warned.contains(expected), "\(expected) in: \(warned)")
    }
    #expect(!text.contains("**the") && !text.contains("```"), "\(text)")
    await chat.close()
    _ = await change.value
}
