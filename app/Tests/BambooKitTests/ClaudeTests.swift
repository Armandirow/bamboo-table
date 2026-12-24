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

@Test func claudeGetsColumnNamesNullsAndWholeRows() {
    let columns = ["id", "note"].map { ResultColumn(name: $0, typeName: "", source: nil) }
    let text = Cell.text(value: "a\tb\nc", truncated: false)
    let table = claudeTable(columns, [[text, .null], [.text(value: "", truncated: false), .binary(bytes: 4)]])
    #expect(table.text == "id\tnote\na\\tb\\nc\tNULL\n\t<4 bytes>" && table.rows == 2)
    let wide = claudeTable(columns, Array(repeating: [.text(value: String(repeating: "x", count: 900), truncated: false), .null], count: 100))
    #expect(wide.rows < 100 && wide.rows > 10 && wide.text.hasSuffix("\tNULL") && wide.text.count <= 20_000)
}

@Test func claudeWaitsAsLongAsTheUserDoes() throws {
    let data = try claudeToolConfig(url: URL(string: "http://127.0.0.1:1/mcp")!, token: "t")
    let config = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    let server = (config["mcpServers"] as? [String: Any])?["bamboo"] as? [String: Any]
    #expect(server?["timeout"] as? Int == 3_600_000)
}

@Test @MainActor func anApprovalDiesWithClaude() async {
    let (chat, process, tools) = chat(asks: true)
    await chat.send("go", context: "")
    let asked = Task { await chat.call("run_query", ["sql": "SELECT 1"]) }
    await settle { chat.waiting != nil }
    process.output.finish()
    #expect(await asked.value.isError && chat.waiting == nil && tools.ran.withLock { $0.isEmpty })
    await chat.close()
}

@Test @MainActor func aLostConnectionIsOpenedAgain() async throws {
    let fake = FakeMaria()
    let config = mariaConfig(Connection(groupID: UUID(), name: "m", engine: .mariadb, host: "h", port: 3306), password: nil)
    let tools = MariaTools(config: config, connector: fake.connector, database: { "shop" })
    _ = try await tools.tables()
    fake.failure.withLock { $0 = .ConnectionLost(message: "gone") }
    await #expect(throws: CoreError.self) { try await tools.tables() }
    fake.failure.withLock { $0 = nil }
    _ = try await tools.tables()
    #expect(fake.log.withLock { $0.connects } == 2 && fake.log.withLock { $0.runs.filter { $0.0.hasPrefix("USE") }.count } == 2)
    for sql in ["SELECT * FROM people LOCK IN SHARE MODE", "SELECT get_lock('deploy', 10)"] {
        await #expect(throws: (any Error).self, "\(sql)") { try await tools.run(sql: sql, on: nil) }
    }
}

@Test @MainActor func aCancelledQueryIsNotSentAfterConnecting() async throws {
    let fake = FakeClickHouse()
    let (gate, open) = AsyncStream.makeStream(of: Void.self)
    let (arrived, arrive) = AsyncStream.makeStream(of: Void.self)
    let config = clickHouseConfig(Connection(groupID: UUID(), name: "c", engine: .clickhouse, host: "h", port: 8123), password: nil)
    let tools = ClickHouseTools(config: config) { config in
        arrive.yield()
        for await _ in gate { break }
        return try await fake.connector(config)
    }
    let work = Task { try await tools.run(sql: "SELECT late", on: nil) }
    for await _ in arrived { break }
    await tools.cancel()
    open.yield()
    await #expect(throws: (any Error).self) { try await work.value }
    #expect(fake.calls.withLock { !$0.contains("SELECT late") })
}

@Test @MainActor func claudeIsHeldBackWhereItCouldReachOutAndTablesAreCut() async throws {
    let fake = FakeClickHouse()
    fake.isConfined.withLock { $0 = false }
    let config = clickHouseConfig(Connection(groupID: UUID(), name: "c", engine: .clickhouse, host: "h", port: 8123), password: nil)
    let tools = ClickHouseTools(config: config, connector: fake.connector)
    await #expect(throws: (any Error).self) { try await tools.run(sql: "SELECT 1", on: nil) }
    #expect(fake.calls.withLock { !$0.contains("SELECT 1") })
    let long = clipped(String(repeating: "t\n", count: 100_000))
    #expect(long.count < 41_000 && long.contains("cut"))
}

final class FakeTools: DatabaseTools {
    let canChange: Bool
    let ran = Mutex<[String]>([])
    let changed = Mutex<[String]>([])
    let cancels = Mutex(0)
    let closes = Mutex(0)
    init(canChange: Bool = true) { self.canChange = canChange }
    @MainActor var place: String? { "shop" }
    func holdsTransaction() async -> Bool { false }
    func change(sql: String, on place: String?) async throws -> QueryResult {
        changed.withLock { $0.append(sql) }
        if sql.contains("lost") { throw CoreError.ConnectionLost(message: "gone") }
        return QueryResult(columns: [], rows: [], capped: false, affectedRows: 3, elapsedMs: 1, target: .readOnly(reason: ""))
    }
    func tables() async throws -> String { "orders" }
    func describe(table: String) async throws -> String { "id int" }
    func run(sql: String, on place: String?) async throws -> QueryResult {
        ran.withLock { $0.append(sql) }
        if sql == "SELECT bad" { throw CoreError.Database(message: "no such column") }
        let rows = (0..<150).map { [Cell.text(value: "\($0)", truncated: false)] }
        return QueryResult(columns: [ResultColumn(name: "id", typeName: "long", source: nil)], rows: rows,
                           capped: false, affectedRows: 0, elapsedMs: 1, target: .readOnly(reason: ""))
    }
    func cancel() async { cancels.withLock { $0 += 1 } }
    func close() async { closes.withLock { $0 += 1 } }
}

@MainActor private func chat(asks: Bool = false, changes: Confirmations = .once,
                             canChange: Bool = true) -> (ClaudeChat, FakeClaude, FakeTools) {
    let (process, tools) = (FakeClaude(), FakeTools(canChange: canChange))
    let levels = ConfirmationLevels(reads: asks ? .once : .none, changes: changes)
    let chat = ClaudeChat(engine: "MariaDB", tools: tools, levels: { levels }) { _, _, _ in process }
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
    let failed = await chat.call("run_query", ["sql": "SELECT bad"])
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

// MARK: Changes

private let removals = [
    "DELETE FROM t WHERE id=1", "drop table t", "TRUNCATE t", "ALTER TABLE t DROP COLUMN a", "SELECT 'drop'",
    "EXECUTE IMMEDIATE 'DROP TABLE t'", "CREATE OR REPLACE TABLE t (a int)", "/*! DROP TABLE t */",
    "SET STATEMENT max_statement_time=5 FOR CREATE OR REPLACE TABLE t (id INT)", "CREATE /*!OR REPLACE*/ TABLE t (id INT)",
    "EXECUTE IMMEDIATE 'CREATE OR REPLACE TABLE t (id INT)'", "ALTER IGNORE TABLE t ADD UNIQUE (a)",
    "/*!50000DROP TABLE t */",
]

@Test @MainActor func claudeNeverRemoves() async throws {
    let (chat, _, tools) = chat()
    for sql in removals {
        for tool in ["run_query", "run_change"] {
            let answer = await chat.call(tool, ["sql": sql])
            #expect(answer.isError && answer.text.hasPrefix("Removing data is never run from here."), "\(tool) \(sql): \(answer.text)")
        }
    }
    #expect(tools.ran.withLock { $0.isEmpty } && tools.changed.withLock { $0.isEmpty } && chat.waiting == nil)
    await chat.close()

    // The tools hold by themselves too.
    let (maria, house) = (FakeMaria(), FakeClickHouse())
    let config = clickHouseConfig(Connection(groupID: UUID(), name: "c", engine: .clickhouse, host: "h", port: 8123), password: nil)
    let mariaTools = MariaTools(config: testConfig, connector: maria.connector, database: { "shop" })
    let houseTools = ClickHouseTools(config: config, connector: house.connector)
    for sql in removals {
        await #expect(throws: (any Error).self, "\(sql)") { try await mariaTools.run(sql: sql, on: nil) }
        await #expect(throws: (any Error).self, "\(sql)") { try await mariaTools.change(sql: sql, on: nil) }
        await #expect(throws: (any Error).self, "\(sql)") { try await houseTools.run(sql: sql, on: nil) }
        await #expect(throws: (any Error).self, "\(sql)") { try await houseTools.change(sql: sql, on: nil) }
    }
    #expect(maria.log.withLock { $0.runs.isEmpty } && house.calls.withLock { $0.isEmpty })
}

@Test @MainActor func changesGoThroughTheirOwnToolOnly() async {
    let (chat, _, tools) = chat()
    for (tool, sql) in [("run_query", "INSERT INTO t VALUES (1)"), ("run_query", "CALL p()"), ("run_change", "SELECT 1"),
                        ("run_change", "USE other"), ("run_change", "INSERT INTO t VALUES (1); INSERT INTO t VALUES (2)"),
                        ("run_change", ""), ("run_change", #"EXECUTE IMMEDIATE 'DR\OP TABLE t'"#),
                        ("run_change", "PREPARE s FROM @a")] {
        #expect(await chat.call(tool, ["sql": sql]).isError, "\(tool) \(sql)")
    }
    #expect(tools.ran.withLock { $0.isEmpty } && tools.changed.withLock { $0.isEmpty } && chat.waiting == nil)
    await chat.close()
}

@Test @MainActor func aChangeWaitsForTheUser() async {
    let (chat, _, tools) = chat()
    let sql = "INSERT INTO t VALUES (1)"
    for allow in [false, true] {
        let asked = Task { await chat.call("run_change", ["sql": sql]) }
        await settle { chat.waiting != nil }
        #expect(chat.entries.last?.kind == .query(sql, .waiting(given: 0, total: 1, kind: .change, place: "shop")))
        #expect(tools.changed.withLock { $0.isEmpty })
        if let id = chat.waiting { chat.answer(id, allow: allow) }
        let answer = await asked.value
        #expect(answer.isError != allow)
        if allow { #expect(answer.text == "3 rows affected") }
    }
    #expect(tools.changed.withLock { $0 } == [sql] && chat.entries.last?.kind == .query(sql, .changed(rows: 3)))
    await chat.close()
}

@Test @MainActor func aWideUpdateIsAskedTwice() async {
    let (chat, _, tools) = chat()
    let asked = Task { await chat.call("run_change", ["sql": "UPDATE t SET a = 1"]) }
    await settle { chat.waiting != nil }
    if let id = chat.waiting { chat.answer(id, allow: true) }
    await settle { chat.waiting != nil }
    #expect(chat.entries.last?.kind == .query("UPDATE t SET a = 1", .waiting(given: 1, total: 2, kind: .wideUpdate, place: "shop")))
    #expect(tools.changed.withLock { $0.isEmpty })
    if let id = chat.waiting { chat.answer(id, allow: true) }
    #expect(await !asked.value.isError && tools.changed.withLock { $0.count } == 1)
    await chat.close()
}

@Test @MainActor func whatIsNotRecognisedIsAskedWithAWarning() async {
    let (chat, _, tools) = chat()
    let asked = Task { await chat.call("run_change", ["sql": "CALL p()"]) }
    await settle { chat.waiting != nil }
    #expect(chat.entries.last?.kind == .query("CALL p()", .waiting(given: 0, total: 1, kind: .unknown, place: "shop")))
    await chat.stop()
    #expect(await asked.value.isError && tools.changed.withLock { $0.isEmpty })
    await chat.close()
}

@Test @MainActor func onlyMariaDBOffersChanges() async {
    let (chat, _, tools) = chat(canChange: false)
    let answer = await chat.call("run_change", ["sql": "INSERT INTO t VALUES (1)"])
    #expect(answer.isError && answer.text == "There is no tool run_change." && tools.changed.withLock { $0.isEmpty })
    #expect(chat.toolList.map(\.name) == ["list_tables", "describe_table", "run_query"])
    #expect(!chat.prompt.contains("run_change"))
    await chat.close()
    let (other, _, _) = changingChat()
    #expect(other.toolList.last?.name == "run_change" && other.prompt.contains("You cannot remove anything"))
    await other.close()
}

@MainActor private func changingChat() -> (ClaudeChat, FakeClaude, FakeTools) { chat() }

@Test @MainActor func aLostConnectionDuringAChangeIsNotRetried() async {
    let (chat, _, tools) = chat()
    let asked = Task { await chat.call("run_change", ["sql": "INSERT INTO lost VALUES (1)"]) }
    await settle { chat.waiting != nil }
    if let id = chat.waiting { chat.answer(id, allow: true) }
    let answer = await asked.value
    #expect(answer.isError && answer.text.contains("It may or may not have run"))
    #expect(tools.changed.withLock { $0.count } == 1)
    await chat.close()
}

@Test @MainActor func anAcceptedChangeIsSentToWrite() async throws {
    let fake = FakeMaria()
    let tools = MariaTools(config: testConfig, connector: fake.connector, database: { "shop" })
    _ = try await tools.change(sql: "INSERT INTO t VALUES (1)", on: nil)
    #expect(fake.log.withLock { $0.runs.map(\.0) } == ["USE `shop`", "INSERT INTO t VALUES (1)"])
    #expect(fake.log.withLock { $0.runs.last?.1 } == .readWrite)
}

/// The user looks at another database before answering.
@Test @MainActor func aChangeRunsOnTheDatabaseItWasProposedFor() async {
    let fake = FakeMaria()
    let shown = Mutex<String?>("dev")
    let tools = MariaTools(config: testConfig, connector: fake.connector, database: { shown.withLock { $0 } })
    let chat = ClaudeChat(engine: "MariaDB", tools: tools, levels: { .careful }) { _, _, _ in FakeClaude() }
    let asked = Task { await chat.call("run_change", ["sql": "UPDATE t SET a = 1 WHERE id = 1"]) }
    await settle { chat.waiting != nil }
    shown.withLock { $0 = "prod" }
    if let id = chat.waiting { chat.answer(id, allow: true) }
    #expect(await !asked.value.isError)
    #expect(fake.log.withLock { $0.runs.map(\.0) } == ["USE `dev`", "UPDATE t SET a = 1 WHERE id = 1"])
    await chat.close()
}
