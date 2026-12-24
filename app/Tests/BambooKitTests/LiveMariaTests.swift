import BambooCore
import Foundation
import Testing
@testable import BambooKit

/// Against the throwaway container of `scripts/test-db.sh`, through the real bridge.
@Test(.enabled(if: ProcessInfo.processInfo.environment["BAMBOO_LIVE_DB"] != nil))
@MainActor func editsReachTheServerAndConflictsDoNot() async throws {
    let config = MariaConfig(host: "127.0.0.1", port: 33306, user: "root", password: "bamboo-test-pw",
                             database: nil, tls: false, tunnel: nil)
    let admin = try await RustMaria.connect(config)
    for sql in ["DROP DATABASE IF EXISTS bamboo_live", "CREATE DATABASE bamboo_live",
                "CREATE TABLE bamboo_live.t (id INT PRIMARY KEY, total DECIMAL(8,2), note TEXT)",
                "INSERT INTO bamboo_live.t VALUES (1, 1.50, NULL), (2, 2.00, 'x')"] {
        _ = try await admin.run(sql, access: .readWrite)
    }

    let session = TabSession(config: config, connector: RustMaria.connect, levels: { ConfirmationLevels(reads: .none, changes: .none) })
    session.restore(database: "bamboo_live", table: "t", mode: .content)
    await session.connect()
    let shape = try #require(session.content.flatMap(TableShape.init))
    var rows: [[Cell]] { session.content?.rows ?? [] }

    session.set(row: .existing(rows[0]), column: 1, value: "5", in: shape)
    await session.flush()
    #expect(rows[0][1] == .text(value: "5.00", truncated: false))
    // Editing the value the server normalised must not look like a conflict.
    session.set(row: .existing(rows[0]), column: 1, value: "6", in: shape)
    await session.flush()
    #expect(session.applyFailure == nil && session.pendingCount == 0)

    _ = try await admin.run("UPDATE bamboo_live.t SET note = 'theirs' WHERE id = 2", access: .readWrite)
    session.set(row: .existing(rows[1]), column: 2, value: "mine", in: shape)
    await session.flush()
    #expect(session.applyFailure?.isConflict == true && session.pendingCount == 1)
    await session.refreshAfterConflict(shape)
    #expect(rows[1][2] == .text(value: "theirs", truncated: false))
    #expect(await session.apply(shape, confirmed: 2))
    #expect(rows[1][2] == .text(value: "mine", truncated: false))

    session.delete(rows: [.existing(rows[0])], in: shape, confirmed: 2)
    await session.flush()
    session.addRow(in: shape)
    session.set(row: .draft(session.buffer(for: shape).drafts[0].id), column: 0, value: "3", in: shape)
    #expect(await session.apply(shape, confirmed: 2))
    #expect(rows.map { $0[0] } == [.text(value: "2", truncated: false), .text(value: "3", truncated: false)])

    await session.close()
    _ = try await admin.run("DROP DATABASE bamboo_live", access: .readWrite)
    await admin.close()
}

/// A procedure can leave a transaction open, which is what must keep an idle tab connected.
@Test(.enabled(if: ProcessInfo.processInfo.environment["BAMBOO_LIVE_DB"] != nil))
@MainActor func anOpenTransactionIsSeenOnTheServer() async throws {
    let maria = try await RustMaria.connect(MariaConfig(host: "127.0.0.1", port: 33306, user: "root", password: "bamboo-test-pw",
                                                        database: nil, tls: false, tunnel: nil))
    for sql in ["DROP DATABASE IF EXISTS bamboo_open", "CREATE DATABASE bamboo_open",
                "CREATE PROCEDURE bamboo_open.p() START TRANSACTION"] {
        _ = try await maria.run(sql, access: .readWrite)
    }
    #expect(try await !maria.holdsTransaction())
    _ = try await maria.run("CALL bamboo_open.p()", access: .readWrite)
    #expect(try await maria.holdsTransaction())
    _ = try await maria.run("ROLLBACK", access: .readWrite)
    #expect(try await !maria.holdsTransaction())
    _ = try await maria.run("DROP DATABASE bamboo_open", access: .readWrite)
    await maria.close()
}

/// Leaves no ssh behind: the system's threads block the signals that would end it.
@Test(.enabled(if: ProcessInfo.processInfo.environment["BAMBOO_LIVE_DB"] != nil))
func liveTunnelEndsWithItsConnection() async throws {
    let folder = URL(filePath: #filePath).appending(path: "../../../../core/target/test-ssh").standardized
    let copy = folder.appending(path: "config-app-\(UUID().uuidString)")
    try FileManager.default.copyItem(at: folder.appending(path: "config"), to: copy)
    defer { try? FileManager.default.removeItem(at: copy) }
    func ssh(_ tool: String, _ options: [String]) throws -> Int {
        let (process, pipe) = (Process(), Pipe())
        process.executableURL = URL(filePath: "/usr/bin/\(tool)")
        process.arguments = options + ["-f", "^/usr/bin/ssh .*\(copy.lastPathComponent)"]
        process.standardOutput = pipe
        try process.run()
        process.waitUntilExit()
        return String(decoding: pipe.fileHandleForReading.availableData, as: UTF8.self).split(separator: "\n").count
    }
    let service = try await RustMaria.connect(MariaConfig(
        host: "bambootable-test-mariadb", port: 3306, user: "root", password: "bamboo-test-pw", database: nil, tls: false,
        tunnel: TunnelConfig(host: "testssh", user: nil, port: nil, configFile: copy.path)))
    #expect(try ssh("pgrep", []) == 1)
    await service.close()
    try await Task.sleep(for: .seconds(1))
    let left = try ssh("pgrep", [])
    _ = try ssh("pkill", ["-KILL"])
    #expect(left == 0)
}
