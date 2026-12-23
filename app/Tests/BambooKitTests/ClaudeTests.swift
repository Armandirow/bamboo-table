import BambooCore
import Foundation
import Synchronization
import Testing
@testable import BambooKit

private func json(_ text: String) -> [String: Any] {
    (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any] ?? [:]
}

private let echo: @Sendable (String, [String: String]) async -> ToolReply = { name, arguments in
    ToolReply(text: "\(name) \(arguments["sql"] ?? "")", isError: false)
}

private func reply(_ body: String) async -> [String: Any]? {
    let tools = [ClaudeTool(name: "run_query", description: "d", parameters: ["sql": "SQL"])]
    guard let data = await mcpReply(Data(body.utf8), tools: tools, call: echo) else { return nil }
    return json(String(decoding: data, as: UTF8.self))
}

@Test func theToolServerSpeaksMCP() async {
    let hello = await reply(#"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-11-25"}}"#)
    #expect((hello?["result"] as? [String: Any])?["protocolVersion"] as? String == "2025-11-25")
    let listed = await reply(#"{"jsonrpc":"2.0","id":"a","method":"tools/list"}"#)
    let tools = (listed?["result"] as? [String: Any])?["tools"] as? [[String: Any]]
    #expect(listed?["id"] as? String == "a" && tools?.first?["name"] as? String == "run_query")
    #expect((tools?.first?["inputSchema"] as? [String: Any])?["required"] as? [String] == ["sql"])
    let called = await reply(#"{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"run_query","arguments":{"sql":"SELECT 1"}}}"#)
    let said = "\(called?["result"] ?? "")"
    #expect(said.contains("run_query SELECT 1"))
    #expect(await reply(#"{"jsonrpc":"2.0","method":"notifications/initialized"}"#) == nil)
    let unknown = await reply(#"{"jsonrpc":"2.0","id":3,"method":"server/discover"}"#)
    #expect((unknown?["error"] as? [String: Any])?["code"] as? Int == -32601)
}

@Test func theToolServerWantsItsToken() async throws {
    let server = try await MCPServer.start(tools: [], call: echo)
    defer { server.stop() }
    var request = URLRequest(url: server.url)
    request.httpMethod = "POST"
    request.httpBody = Data((#"{"jsonrpc":"2.0","id":1,"method":"ping","params":{"pad":""# + String(repeating: "é", count: 200_000) + #""}}"#).utf8)
    let (_, refused) = try await URLSession.shared.data(for: request)
    #expect((refused as? HTTPURLResponse)?.statusCode == 401)
    request.setValue("Bearer \(server.token)", forHTTPHeaderField: "Authorization")
    let (data, answered) = try await URLSession.shared.data(for: request)
    #expect((answered as? HTTPURLResponse)?.statusCode == 200)
    #expect(json(String(decoding: data, as: UTF8.self))["id"] as? Int == 1)
    request.httpMethod = "GET"
    request.httpBody = nil
    let (_, get) = try await URLSession.shared.data(for: request)
    #expect((get as? HTTPURLResponse)?.statusCode == 405)
}

@Test func claudeOutputBecomesEvents() {
    func event(_ line: String) -> ClaudeEvent? { claudeEvent(line) }
    #expect(event(#"{"type":"stream_event","event":{"type":"content_block_start","content_block":{"type":"text","text":""}}}"#) == .textStarted)
    #expect(event(#"{"type":"stream_event","event":{"type":"content_block_delta","delta":{"type":"text_delta","text":"hi"}}}"#) == .text("hi"))
    #expect(event(#"{"type":"result","subtype":"success","is_error":false,"result":"hi"}"#) == .done(error: nil))
    #expect(event(#"{"type":"result","subtype":"success","is_error":true,"result":"Please run /login"}"#) == .done(error: "Please run /login"))
    #expect(event(#"{"type":"result","subtype":"error_during_execution","is_error":true}"#) == .done(error: "Claude could not finish."))
    #expect(event(#"{"type":"system","subtype":"status"}"#) == nil)
    #expect(event("not json") == nil)
}

@Test func codeIsSetApartFromText() {
    let blocks = messageBlocks("Here:\n```sql\nSELECT 1\n```\nDone")
    #expect(blocks == [.text("Here:"), .code("SELECT 1"), .text("Done")])
    #expect(messageBlocks("```\nSELECT 2") == [.code("SELECT 2")])
}

@Test func claudeGetsNoToolsButTheApps() {
    let arguments = claudeArguments(mcpConfig: "/tmp/c.json", systemPrompt: "p")
    func value(_ flag: String) -> String? {
        arguments.firstIndex(of: flag).map { arguments[$0 + 1] }
    }
    #expect(value("--tools") == "" && value("--setting-sources") == "")
    #expect(value("--allowedTools") == "mcp__bamboo" && value("--mcp-config") == "/tmp/c.json")
    #expect(arguments.contains("--strict-mcp-config") && arguments.contains("--no-session-persistence"))
    #expect(!arguments.contains("--dangerously-skip-permissions") && !arguments.contains("--bare"))
    let environment = claudeEnvironment(["HOME": "/h", "ANTHROPIC_API_KEY": "k", "CLAUDECODE": "1", "CLAUDE_CODE_X": "1",
                                         "CLAUDE_CONFIG_DIR": "/c"])
    #expect(environment["ANTHROPIC_API_KEY"] == nil && environment["CLAUDECODE"] == nil && environment["CLAUDE_CODE_X"] == nil)
    #expect(environment["CLAUDE_CONFIG_DIR"] == "/c" && environment["PATH"]?.contains("/usr/bin") == true)
}

final class FakeClaude: ClaudeProcess {
    let written = Mutex<[String]>([])
    let ended = Mutex(false)
    let lines: AsyncStream<String>
    let output: AsyncStream<String>.Continuation

    init() { (lines, output) = AsyncStream.makeStream() }
    func write(_ line: String) { written.withLock { $0.append(line) } }
    func terminate() { ended.withLock { $0 = true }; output.finish() }
    var errors: String { "boom" }
}

final class FakeTools: DatabaseTools {
    let ran = Mutex<[String]>([])
    let cancels = Mutex(0)
    let closes = Mutex(0)
    func tables() async throws -> String { "orders" }
    func describe(table: String) async throws -> String { "id int" }
    func run(sql: String) async throws -> QueryResult {
        ran.withLock { $0.append(sql) }
        if sql == "bad" { throw CoreError.Database(message: "no such column") }
        let rows = (0..<150).map { [Cell.text(value: "\($0)", truncated: false)] }
        return QueryResult(columns: [ResultColumn(name: "id", typeName: "long", source: nil)], rows: rows,
                           capped: false, affectedRows: 0, elapsedMs: 1, target: .readOnly(reason: ""))
    }
    func cancel() async { cancels.withLock { $0 += 1 } }
    func close() async { closes.withLock { $0 += 1 } }
}

@MainActor private func chat(asks: Bool = false) -> (ClaudeChat, FakeClaude, FakeTools) {
    let (process, tools) = (FakeClaude(), FakeTools())
    let chat = ClaudeChat(engine: "MariaDB", tools: tools, asksFirst: { asks }) { _, _, _ in process }
    return (chat, process, tools)
}

@MainActor private func settle(_ until: () -> Bool) async {
    for _ in 0..<500 where !until() { try? await Task.sleep(for: .milliseconds(2)) }
}

@Test @MainActor func aQuestionIsSentAndTheAnswerGrows() async {
    let (chat, process, _) = chat()
    await chat.send("stats?", context: "Open table: orders")
    let sent = process.written.withLock { $0.first ?? "" }
    #expect(sent.contains("stats?") && sent.contains("Open table: orders") && chat.isBusy)
    process.output.yield(#"{"type":"stream_event","event":{"type":"content_block_start","content_block":{"type":"text"}}}"#)
    for part in ["12 ", "rows"] {
        process.output.yield(#"{"type":"stream_event","event":{"type":"content_block_delta","delta":{"type":"text_delta","text":"\#(part)"}}}"#)
    }
    process.output.yield(#"{"type":"result","is_error":false}"#)
    await settle { !chat.isBusy }
    #expect(chat.entries.map(\.kind) == [.user("stats?"), .claude("12 rows")])
    await chat.close()
    #expect(process.ended.withLock { $0 })
}

@Test @MainActor func queriesRunAndClaudeGetsTheFirstRows() async {
    let (chat, _, tools) = chat()
    let answer = await chat.call("run_query", ["sql": "SELECT id"])
    #expect(!answer.isError && answer.text.contains("150 rows") && answer.text.contains("\n99") && !answer.text.contains("\n100\n"))
    #expect(tools.ran.withLock { $0 } == ["SELECT id"])
    guard case .query(let sql, .done(_, let rows)) = chat.entries.last?.kind else { Issue.record("\(chat.entries)"); return }
    #expect(sql == "SELECT id" && rows == 150)
    let failed = await chat.call("run_query", ["sql": "bad"])
    #expect(failed.isError && failed.text == "no such column")
    #expect(await chat.call("list_tables", [:]).text == "orders")
    #expect(await chat.call("drop_table", [:]).isError)
    await chat.close()
}

@Test @MainActor func aCarefulGroupIsAskedBeforeEachQuery() async {
    let (chat, _, tools) = chat(asks: true)
    let first = Task { await chat.call("run_query", ["sql": "SELECT 1"]) }
    await settle { chat.waiting != nil }
    #expect(tools.ran.withLock { $0.isEmpty })
    chat.answer(chat.waiting!, allow: false)
    #expect(await first.value.isError && tools.ran.withLock { $0.isEmpty })
    let second = Task { await chat.call("run_query", ["sql": "SELECT 2"]) }
    await settle { chat.waiting != nil }
    chat.answer(chat.waiting!, allow: true)
    #expect(await !second.value.isError)
    #expect(tools.ran.withLock { $0 } == ["SELECT 2"])
    let third = Task { await chat.call("run_query", ["sql": "SELECT 3"]) }
    await settle { chat.waiting != nil }
    await chat.stop()
    #expect(await third.value.isError && chat.waiting == nil && tools.ran.withLock { $0.count } == 1)
    await chat.close()
}

@Test @MainActor func stopInterruptsAndClaudeDyingIsTold() async {
    let (chat, process, tools) = chat()
    await chat.send("go", context: "")
    await chat.stop()
    #expect(process.written.withLock { $0.last?.contains("interrupt") == true } && tools.cancels.withLock { $0 } == 1)
    process.output.yield(#"{"type":"result","subtype":"error_during_execution","is_error":true}"#)
    await settle { !chat.isBusy }
    // Stopping is not a failure.
    #expect(chat.entries.map(\.kind) == [.user("go")])
    await chat.send("again", context: "")
    process.output.finish()
    await settle { !chat.isBusy }
    #expect(chat.entries.last?.kind == .note("Claude Code stopped. boom"))
}

@Test @MainActor func eachSQLTabHasItsConversationAndClosesIt() async throws {
    let fake = FakeClickHouse()
    let model = AppModel(store: temporaryStore(), secrets: InMemorySecretStore(), clickhouse: fake.connector,
                         claude: { _, _, _ in FakeClaude() })
    var group = UUID()
    model.mutate { group = $0.addGroup(name: "Local", colorHex: "#6FB35A") }
    let house = Connection(groupID: group, name: "c", engine: .clickhouse, host: "h", port: 8123)
    let redis = Connection(groupID: group, name: "r", engine: .redis, host: "h", port: 6379)
    model.save(house, password: "pw")
    model.save(redis, password: "pw")
    var (one, two) = (UUID(), UUID())
    model.mutate { one = $0.openTab(house.id)!; two = $0.openTab(redis.id)! }
    let chat = try #require(model.claudeChat(for: one))
    #expect(model.claudeChat(for: one) === chat && model.claudeChat(for: two) == nil)
    _ = await chat.call("list_tables", [:])
    model.mutate { $0.closeTab(one) }
    await model.sessionsClosed()
    #expect(fake.closes.withLock { $0 } == 1)
}

@Test func markdownTablesAreRead() {
    let blocks = messageBlocks("Stats:\n| Country | n |\n|:--|--:|\n| BE | 1 |\n| a \\| b |\nend")
    #expect(blocks == [.text("Stats:"), .table([["Country", "n"], ["BE", "1"], ["a | b", ""]]), .text("end")])
    #expect(messageBlocks("| not a table") == [.text("| not a table")])
    #expect(messageBlocks("```\n| a |\n|---|\n```") == [.code("| a |\n|---|")])
}
