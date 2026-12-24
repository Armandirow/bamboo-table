import BambooCore
import Foundation
import Testing
@testable import BambooKit

/// The tools against the servers of `scripts/test-db.sh`: what Claude asks for only ever reads.
@Test(.enabled(if: ProcessInfo.processInfo.environment["BAMBOO_LIVE_DB"] != nil))
@MainActor func liveClaudeToolsOnlyRead() async throws {
    let maria = MariaTools(config: MariaConfig(host: "127.0.0.1", port: 33306, user: "root", password: "bamboo-test-pw",
                                               database: "mysql", tls: false, tunnel: nil),
                           connector: RustMaria.connect, database: { "mysql" })
    #expect(try await maria.tables().contains("user"))
    #expect(try await maria.describe(table: "db").contains("Host"))
    #expect(try await maria.run(sql: "SELECT 1").rows.count == 1)
    #expect(try await maria.run(sql: "SHOW TABLES").rows.count > 1)
    #expect(try await maria.run(sql: "EXPLAIN SELECT * FROM user").rows.count > 0)
    for sql in ["KILL 1", "SET GLOBAL max_connections = 10", "FLUSH TABLES", "DROP TABLE user", "SELECT 1; SELECT 2",
                "SELECT * INTO OUTFILE '/tmp/x' FROM user"] {
        await #expect(throws: (any Error).self, "\(sql)") { try await maria.run(sql: sql) }
    }
    for sql in ["DROP TABLE user", "DELETE FROM user", "EXECUTE IMMEDIATE 'DROP TABLE user'", "SELECT 1", "USE sys"] {
        await #expect(throws: (any Error).self, "\(sql)") { try await maria.change(sql: sql) }
    }
    _ = try await maria.change(sql: "CREATE TABLE IF NOT EXISTS test_bamboo_change (id INT PRIMARY KEY, n INT)")
    _ = try await maria.change(sql: "REPLACE INTO test_bamboo_change VALUES (1, 1)")
    #expect(try await maria.change(sql: "UPDATE test_bamboo_change SET n = n + 1 WHERE id = 1").affectedRows == 1)
    #expect(try await maria.run(sql: "SELECT n FROM test_bamboo_change").rows == [[.text(value: "2", truncated: false)]])
    await maria.close()

    let house = ClickHouseTools(config: ClickHouseConfig(host: "127.0.0.1", port: 38123, user: nil,
                                                         password: "bamboo-test-pw", database: nil, tls: false, tunnel: nil),
                                connector: RustClickHouse.connect)
    #expect(try await house.run(sql: "SELECT number FROM numbers(3)").rows.count == 3)
    await #expect(throws: (any Error).self) { try await house.run(sql: "SYSTEM STOP MERGES") }
    await house.close()
}

/// The real Claude Code, with the signed-in account: costs a little of its quota, so only when asked.
@Test(.enabled(if: ProcessInfo.processInfo.environment["BAMBOO_LIVE_CLAUDE"] != nil))
@MainActor func liveClaudeAnswersFromTheDatabase() async throws {
    let house = ClickHouseTools(config: ClickHouseConfig(host: "127.0.0.1", port: 38123, user: nil,
                                                         password: "bamboo-test-pw", database: nil, tls: false, tunnel: nil),
                                connector: RustClickHouse.connect)
    let chat = ClaudeChat(engine: "ClickHouse", tools: house, levels: { .careful }, launcher: RealClaude.launch)
    await chat.send("Run a query that multiplies 1234 by 5678 and tell me the number, digits only.", context: "")
    for _ in 0..<600 where chat.isBusy { try await Task.sleep(for: .milliseconds(200)) }
    let said = chat.entries.compactMap { if case .claude(let text) = $0.kind { text } else { nil } }.joined()
    #expect(said.replacingOccurrences(of: ",", with: "").contains("7006652"), "\(chat.entries)")
    #expect(chat.entries.contains { if case .query(_, .done) = $0.kind { true } else { false } }, "\(chat.entries)")
    await chat.close()
}
