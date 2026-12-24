import BambooCore
import Foundation
import Testing
@testable import BambooKit

private let start = NSRange(location: 0, length: 0)
private let interrupted = CoreError.Database(message: "Query execution was interrupted")

/// A session with `SELECT slow` held at the turnstile, which then fails with `error`.
@MainActor private func slow(_ error: CoreError?) async -> (FakeMaria, TabSession, Turnstile, Task<Void, Never>) {
    let (fake, gate) = (FakeMaria(), Turnstile())
    let session = await connectedSession(fake)
    fake.runHook.withLock {
        $0 = { sql in
            guard sql == "SELECT slow" else { return }
            await gate.pass()
            if let error { throw error }
        }
    }
    let work = Task { await session.run(sql: "SELECT slow", selection: start) }
    await gate.reached()
    return (fake, session, gate, work)
}

@Test @MainActor func aRunningQuerySaysWhatItIs() async {
    let (_, session, gate, work) = await slow(nil)
    #expect(session.running?.sql == "SELECT slow" && session.isRunning)
    #expect(abs(session.running?.since.timeIntervalSinceNow ?? 99) < 5)
    gate.open()
    await work.value
    #expect(session.running == nil && !session.isRunning)
}

@Test @MainActor func killSaysStoppingThenStopped() async {
    let (fake, session, gate, work) = await slow(interrupted)
    await session.cancel()
    await session.cancel()
    #expect(session.running?.isStopping == true && fake.log.withLock { $0.cancels } == 1)
    gate.open()
    await work.value
    #expect(session.running == nil && session.wasStopped && session.queryError == nil && session.state == .ready)
    await session.run(sql: "SELECT 1", selection: start)
    #expect(!session.wasStopped && session.queryResult != nil)
}

@Test @MainActor func aFailedKillIsShownAndCanBeTriedAgain() async {
    let (fake, session, gate, work) = await slow(interrupted)
    fake.cancelHook.withLock { $0 = { throw CoreError.Database(message: "Too many connections") } }
    await session.cancel()
    #expect(session.running?.problem == "Too many connections" && session.running?.isStopping == false)
    fake.cancelHook.withLock { $0 = nil }
    await session.cancel()
    #expect(session.running?.problem == nil && session.running?.isStopping == true)
    gate.open()
    await work.value
    #expect(session.wasStopped && fake.log.withLock { $0.cancels } == 2)
}

@Test @MainActor func aKillTheServerIgnoresCanBeTriedAgain() async {
    let (_, session, gate, work) = await slow(nil)
    session.killPatience = .milliseconds(20)
    await session.cancel()
    for _ in 0..<500 where session.running?.problem == nil { try? await Task.sleep(for: .milliseconds(2)) }
    #expect(session.running?.isStopping == false && session.running?.problem == "The server has not stopped it yet.")
    gate.open()
    await work.value
}

/// `KILL QUERY` names the connection, so one that arrives late would stop whatever runs next.
@Test @MainActor func killNeverHitsTheNextQuery() async {
    let (fake, session, gate, work) = await slow(nil)
    let kill = Turnstile()
    fake.cancelHook.withLock { $0 = { await kill.pass() } }
    let killing = Task { await session.cancel() }
    await kill.reached()
    gate.open()
    for _ in 0..<50 { await Task.yield() }
    #expect(session.isRunning)
    await session.run(sql: "SELECT next", selection: start)
    #expect(fake.log.withLock { !$0.runs.contains { $0.0 == "SELECT next" } })
    kill.open()
    await killing.value
    await work.value
    #expect(!session.isRunning)
}

@Test @MainActor func aQueryThatEndsAnywayShowsItsResult() async {
    let (_, session, gate, work) = await slow(nil)
    await session.cancel()
    gate.open()
    await work.value
    #expect(session.queryResult != nil && !session.wasStopped && session.queryError == nil)
}

@Test @MainActor func killWhileWakingSendsNothing() async {
    let (fake, gate) = (FakeMaria(), Turnstile())
    let session = TabSession(config: testConfig, connector: { _ in
        if fake.log.withLock({ $0.connects += 1; return $0.connects }) > 1 { await gate.pass() }
        return fake
    }, levels: { ConfirmationLevels(reads: .none, changes: .none) })
    await session.connect()
    await session.namesLoaded()
    await session.sleep()
    let work = Task { await session.run(sql: "INSERT INTO people VALUES (3)", selection: start) }
    await gate.reached()
    await session.cancel()
    gate.open()
    await work.value
    #expect(fake.log.withLock { $0.runs.isEmpty && $0.cancels == 0 } && session.wasStopped && !session.isRunning)
}

/// The panel is still there while the tables are listed again, or the database is chosen.
@Test(arguments: ["CREATE TABLE t (a int)", "SELECT 1"]) @MainActor
func aKillAroundTheStatementIsWaitedForToo(sql: String) async {
    let (fake, held, kill) = (FakeMaria(), Turnstile(), Turnstile())
    let session = await connectedSession(fake)
    await session.namesLoaded()
    if sql.hasPrefix("CREATE") {
        fake.tablesHook.withLock { $0 = { await held.pass() } }
    } else {
        fake.runHook.withLock { $0 = { if $0.hasPrefix("USE") { await held.pass() } } }
    }
    fake.cancelHook.withLock { $0 = { await kill.pass() } }
    let work = Task { await session.run(sql: sql, selection: start) }
    await held.reached()
    let killing = Task { await session.cancel() }
    await kill.reached()
    held.open()
    for _ in 0..<200 { await Task.yield() }
    #expect(session.isRunning)
    await session.run(sql: "UPDATE t SET a = 1 WHERE a = 2", selection: start)
    #expect(fake.log.withLock { !$0.runs.contains { $0.0.hasPrefix("UPDATE") } })
    kill.open()
    await killing.value
    await work.value
    #expect(!session.isRunning)
}
