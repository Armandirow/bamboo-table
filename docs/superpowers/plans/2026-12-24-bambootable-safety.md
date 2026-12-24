# BambooTable Safety Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Connections that really close, confirmation levels per group for the user and the agent, an agent that can never remove data by itself, and a panel to watch and kill a slow query.

**Architecture:** The Rust core sorts each statement into a kind. BambooKit turns kind, group levels and actor into a number of confirmations, and enforces it in the sessions rather than in the views. Sessions can sleep (connection closed, screen kept) and wake on the next request; `AppModel` owns the idle check and the shutdown.

**Tech Stack:** Rust, mysql_async, UniFFI, Swift 6, SwiftUI, Swift Testing.

**Spec:** `docs/superpowers/specs/2026-12-24-bambootable-safety-design.md`

## Global Constraints

- Quit takes 3 seconds at most. Idle choices: Never, 5, 15, 30, 60 minutes; default 15.
- Removals: always two confirmations for the user, never run for the agent. No setting changes that.
- The agent's Changes level is Once or Twice, never None.
- ClickHouse, Redis and Elasticsearch stay read-only. Writes are never retried.
- New saved fields are optional, so existing workspace files still load.
- Interface text is in English, like the rest of the app.
- Tests use only `bambootable-test-*` containers. Stop only app instances started by the session, by PID.
- `scripts/bundle-app.sh` is not run while the user's BambooTable runs from `build/`.
- Work happens on branch `feat/safety`. Commits end with `Co-Authored-By: Claude Opus 5.6 <noreply@anthropic.com>`. Nothing is pushed or merged without the user's say.

**Checks.** After any change in `core/`, run `scripts/build-core.sh` first. Then run the two suites at the same time; they share no build folder:
`scripts/test-db.sh test` and `cd app && swift test`. Expected: no failures in either.

## Review Focus

- A tab closed, or the app quit, while it is still connecting: the late connection is closed, not leaked (Task 4).
- Two requests at once on a sleeping tab: one reconnection, and each runs once (Task 4).
- Kill pressed just as the query ends: the next query is not the one killed (Task 6).
- Group levels changed while a confirmation is open: the count fixed when it opened still applies (Task 2).
- Rows deleted in the grid, then an apply that fails and is applied again: it still takes two confirmations (Task 3).

---

### Task 1: Kinds of statement in the core

**Files:** Modify `core/src/mariadb/statements.rs` (function and unit tests).

**Interfaces, produces:**
```rust
pub enum SqlKind { Read, Change, WideUpdate, Removal, Unknown }          // uniffi::Enum
pub struct SqlReview {                                                    // uniffi::Record
    pub kind: SqlKind,
    pub verb: String,            // first word, upper case
    pub target: Option<String>,  // last part of the name, unquoted: `shop`.`people` -> people
    pub needs_name: bool,        // DROP, TRUNCATE, ALTER … DROP
}
pub fn review_sql(sql: String) -> SqlReview
pub fn names_removal(sql: String) -> bool  // DELETE, DROP or TRUNCATE as a whole word anywhere, any case
```
`classify` stays and decides `Read`. An executable comment, an unterminated token or several statements give `Unknown`. `names_removal` reads the raw text, with letters, digits and `_` as word characters.

- [ ] **Step 1: Write the failing tests** `reviews_statements`, `finds_targets`, `finds_removal_words`:

| SQL | Kind |
|---|---|
| `SELECT 1`, `-- DROP\nSELECT 1` | Read |
| `INSERT INTO t VALUES (1)`, `REPLACE INTO t VALUES (1)`, `update t set a=1 where id=1`, `CREATE TABLE t (a int)`, `ALTER TABLE t ADD b int`, ``ALTER TABLE t ADD `drop` int`` | Change |
| `UPDATE t SET a=1`, `UPDATE t SET a=(SELECT b FROM u WHERE u.id=1)`, `UPDATE t SET a=1 -- WHERE` | WideUpdate |
| `DELETE FROM t WHERE id=1`, `DROP TABLE t`, `TRUNCATE t`, `ALTER TABLE t DROP COLUMN a`, `ALTER TABLE t TRUNCATE PARTITION p`, `CREATE OR REPLACE TABLE t (a int)` | Removal |
| `CALL p()`, `SET @a=1`, `GRANT ALL ON *.* TO a`, `EXECUTE IMMEDIATE 'x'`, `ANALYZE UPDATE t SET a=1`, `/*! DROP TABLE t */`, `SELECT 1; SELECT 2`, empty | Unknown |

Targets: ``DROP TABLE IF EXISTS `shop`.`people` `` → `people`; `DROP DATABASE shop` → `shop`; `TRUNCATE TABLE t` → `t`; `ALTER TABLE a.b DROP COLUMN c` → `b`; `DROP TABLE a, b` → `None`. `needs_name` is false for `DELETE` and `CREATE OR REPLACE`.
`names_removal` is true for `SELECT 'drop'`, `/* Delete */ SELECT 1`, `EXECUTE IMMEDIATE 'DROP TABLE t'`; false for `SELECT is_deleted, dropped FROM t`, `SELECT delete_at FROM t`.

- [ ] **Step 2:** Run `cargo test --lib statements` in `core/`. Expected: fails to compile, `review_sql` not found.
- [ ] **Step 3: Implement.** `WHERE` counts only outside parentheses.
- [ ] **Step 4:** Same command. Expected: PASS. Run `scripts/build-core.sh`.
- [ ] **Step 5: Commit** `feat: sort SQL statements by what they can do`

### Task 2: Levels per group, applied to the user's queries

**Files:**
- Create `app/Sources/BambooKit/Confirmations.swift`, `app/Tests/BambooKitTests/ConfirmationTests.swift`
- Modify `Models.swift`, `TabSession.swift`, `ClickHouseTabSession.swift`, `AppModel.swift` in BambooKit; `GroupSettingsSheet.swift`, `MariaDB/QueryView.swift`, `ClickHouse/ClickHouseQueryView.swift` in BambooTable; create `app/Sources/BambooTable/ConfirmRun.swift` (both dialogs, shared by the two query views)
- Update tests that pass `confirmsWrites:`, including `FakeMaria.swift`

**Interfaces, produces:**
```swift
public enum Confirmations: Int, Codable, Sendable { case none, once, twice }
public struct ConfirmationLevels: Codable, Equatable, Sendable { public var reads, changes: Confirmations }
public enum Actor: Sendable { case user, agent }
extension ConfirmationLevels {
    /// How many times to ask; nil when it must not run at all.
    public func confirmations(for kind: SqlKind, by actor: Actor) -> Int?
}
// ConnectionGroup: stored `userLevels`, `agentLevels: ConfirmationLevels?`
//   computed `levels` (falls back on confirmsWrites) and `agent` (falls back on reads none, changes once)
public struct PendingRun: Equatable, Sendable {
    public let statement: String, review: SqlReview, total: Int
    public var given: Int
    public var nameToType: String?   // only on the last step, when review.needs_name: target ?? verb
}
// Both sessions: `confirmation: PendingRun?`, `func confirm(typed: String = "") async`, `func decline()`
// TabSession.init(config:connector:levels: @escaping () -> ConfirmationLevels)
// ClickHouseTabSession.init(config:connector:levels: @escaping () -> ConfirmationLevels)
```
An unknown group counts as reads none, changes once. `confirmsWrites` stays in the file and is saved as `levels.changes != .none`, for older versions of the app.

- [ ] **Step 1: Write the failing tests**
  - `theTableOfLevels`: user Read and Change give the level; WideUpdate, Removal, Unknown give 2. Agent Read and Change give the level, `.none` for Change gives 1; WideUpdate 2; Removal nil; Unknown 1, or 2 when changes is twice.
  - `oldGroupsLoad`: JSON without the new fields, `confirmsWrites` true → changes once; false → none; agent changes once in both.
  - `aDeleteAsksTwiceEvenWithNoLevels`: levels none/none, run `DELETE FROM people`: nothing sent; `confirm()` → still nothing, `given == 1`; `confirm()` → sent once.
  - `aDropWantsItsName`: `DROP TABLE people`; second `confirm(typed: "peple")` sends nothing and keeps the question; `confirm(typed: "people")` sends it.
  - `readsCanAsk`: reads once, `SELECT 1` waits, then runs `.readOnly`. The same on a ClickHouse session.
  - `readsAlwaysRunReadOnly`: levels none, `SELECT 1` has access `.readOnly`, so a function that writes cannot slip through.
  - `useNeverAsks`: levels twice/twice, ``USE `information_schema` `` runs at once with `.readWrite`.
  - `levelsAreFixedWhenAsked`: levels change to none after the first question; two confirmations are still needed.
- [ ] **Step 2:** `swift test --filter ConfirmationTests` in `app/`. Expected: does not compile.
- [ ] **Step 3: Implement.** The statement kept in `PendingRun` is the one sent, wherever the cursor has moved.
- [ ] **Step 4: Views.** Group settings: headings "You" and "Claude", each with pickers "Reads" and "Changes" (None, Once, Twice; no None for Claude's changes), then the line "Removing data always asks you twice. Claude can never do it." First dialog: today's "Run this statement?" with SQL and database. Second: "Really run it?", default button Cancel; with a name to type, Run stays disabled until it matches.
- [ ] **Step 5:** `swift test`. Expected: PASS, with older tests updated for two confirmations on `DELETE`.
- [ ] **Step 6: Commit** `feat: confirmation levels per group`

### Task 3: Two confirmations for deleted rows

**Files:** Modify `TabSession.swift`, `MariaDB/EditableGrid.swift`, `MariaDB/ReviewSheet.swift`. Tests in `ConfirmationTests.swift`; update `GridEditingTests.swift`, `TabSessionTests.swift` where they apply.

**Interfaces, produces:**
```swift
// TabSession
public func confirmationsToApply(_ shape: TableShape) -> Int   // 2 with any delete, else max(level, 1)
public func apply(_ shape: TableShape, confirmed: Int) async -> Bool  // false, nothing sent, when too few
public func delete(rows: [EditRow], in shape: TableShape, confirmed: Int)  // immediate mode: ignored below 2
```
When changes wait for review, deleting only marks rows, so `delete` accepts 0 there. Discarding a new, unwritten row never asks.

- [ ] **Step 1: Write the failing tests**
  - `oneRowIsNotDeletedWithoutTwoConfirmations`: immediate mode, `delete(confirmed: 1)` then `flush()` sends nothing and marks nothing; with 2 it sends one delete.
  - `applyingDeletesTakesTwo`: `apply(confirmed: 1)` sends nothing; 2 sends it.
  - `aFailedDeleteStillTakesTwo`: immediate mode, the write fails, the row stays pending; `apply(confirmed: 1)` sends nothing.
  - `plainEditsTakeTheLevel`: changes once → 1; twice → 2.
- [ ] **Step 2:** `swift test --filter ConfirmationTests`. Expected: does not compile.
- [ ] **Step 3: Implement**, with views: immediate deletes show the SQL from `previewSql` ("Delete 1 row?"), then "Really delete 1 row from shop.people?" with Cancel as default. The review sheet's Apply opens the same second dialog when two are needed. In immediate mode, Apply on leftovers goes through the review sheet when they hold deletes.
- [ ] **Step 4:** `swift test`. Expected: PASS.
- [ ] **Step 5: Commit** `feat: ask twice before deleting rows`

### Task 4: Sleep, wake and quit

**Files:**
- Create `app/Sources/BambooKit/IdleClock.swift`, `app/Sources/BambooTable/SettingsView.swift`, `app/Tests/BambooKitTests/IdleTests.swift`
- Modify the four tab sessions, `ClaudeChat.swift`, `AppModel.swift`, `BambooTableApp.swift`, and the tab views for the note

**Interfaces, produces:**
```swift
@MainActor final class IdleClock {
    init(now: @escaping () -> Date = { Date() })
    func begin(); func end()                      // around every request; both restart the clock
    func isIdle(for seconds: TimeInterval) -> Bool   // false while a request runs
}
// LiveSession gains:
var idle: IdleClock { get }
var isWriting: Bool { get }          // TabSession: applying, or running anything but a read. ClaudeChat: run_change
func sleep() async                   // closes the connection, keeps everything on screen
// Tab sessions: public private(set) var closedForInactivity: Bool
// AppModel
public var idleMinutes: () -> Int    // 0 is never; reads UserDefaults "idleMinutes", default 15
func closeIdle() async               // called every 15 s
public var isWriting: Bool
public func shutDown(limit: Duration = .seconds(3)) async
```
A sleeping session stays `.ready`. Every request, including `run`, `write` and paging, first gets its service from one shared `wake()` task, which connects without reloading lists. MariaDB forgets `serverDatabase`, so `USE` is sent again. A failed wake gives `.failed`, and the request is not sent. `ClaudeChat.sleep()` closes only its tools, which already reconnect.

- [ ] **Step 1: Write the failing tests**
  - `anIdleTabSleepsAndWakes`: past 15 min on a fake clock, `closeIdle()` closes once; results, edits and table stay; the next `run` connects once more, sends `USE`, then the statement exactly once.
  - `aRunningQueryKeepsTheConnection`, `neverMeansNever` (0), `eachTabHasItsClock`.
  - `twoRequestsWakeOnce`: two concurrent requests on a sleeping tab → one more connect, each sent once.
  - `closingWhileConnectingClosesTheLateConnection`: gate the connector, close the tab, open the gate → `closes == 1`. MariaDB lacks this check today.
  - `shutDownClosesEverything`: two tabs and a chat → all closed, Claude's process ended.
  - `shutDownDoesNotWaitForever`: a `close()` that hangs, limit 50 ms → returns within 1 s.
  - One sleep and wake test each for Redis, Elasticsearch and ClickHouse.
- [ ] **Step 2:** `swift test --filter IdleTests`. Expected: does not compile.
- [ ] **Step 3: Implement.** `shutDown` races `closeSessions()` against the limit without awaiting the loser: a task group would wait for it.
- [ ] **Step 4: App.** `applicationShouldTerminate`: unwritten changes ask as today; then, if `isWriting`, "A change is still being written. Quit anyway?" (Cancel default). Then `flush()`, return `.terminateLater`, `shutDown()`, `reply(toApplicationShouldTerminate: true)`. Settings scene (⌘,): picker "Close idle connections after". Note in a tab after waking: "Reconnected after being idle. Session variables and temporary tables were reset." (second sentence on MariaDB only), dismissible.
- [ ] **Step 5:** Core test `closing_stops_a_running_query` in `core/tests/query.rs`: run `SELECT SLEEP(30)`, `close()`, and `information_schema.PROCESSLIST` no longer has its thread within 3 s.
- [ ] **Step 6:** Run both suites. Expected: PASS.
- [ ] **Step 7: Commit** `feat: close connections on quit and when idle`

### Task 5: The agent's changes

**Files:** Modify `ClaudeTools.swift`, `ClaudeChat.swift`, `AppModel.swift`, `BambooTable/ClaudePanel.swift`. Tests in `ClaudeTests.swift`.

**Interfaces:**
- Consumes: `reviewSql`, `namesRemoval`, `ConfirmationLevels.confirmations(for:by: .agent)`.
- Produces:
```swift
// DatabaseTools gains:
var canChange: Bool { get }                          // MariaDB true, ClickHouse false
func change(sql: String) async throws -> QueryResult // runs .readWrite, once
// ClaudeChat.init(engine:tools:levels: @escaping @MainActor () -> ConfirmationLevels, launcher:)
// QueryState.waiting becomes .waiting(given: Int, total: Int, unrecognised: Bool)
```
The removal check sits in `ClaudeChat.perform` and again in both `DatabaseTools`, so neither depends on the other. `change` also refuses reads, `USE`, several statements, and the lock words `run` refuses.

- [ ] **Step 1: Write the failing tests**
  - `claudeNeverRemoves`: for `DELETE FROM t WHERE id=1`, `drop table t`, `TRUNCATE t`, `ALTER TABLE t DROP COLUMN a`, `SELECT 'drop'`, `EXECUTE IMMEDIATE 'DROP TABLE t'`, through `run_query` and `run_change`: an error, nothing waiting, nothing sent. The same directly on `MariaTools` and `ClickHouseTools`. The reply is "Removing data is never run from here. Write the SQL in a ```sql block for the user to run."
  - `createOrReplaceIsARemovalToo`: refused, though it has none of the three words.
  - `claudeReadsWithoutAsking`: default levels → runs at once.
  - `aChangeWaitsForTheUser`: `INSERT` waits; refused → nothing sent; allowed → sent once.
  - `aWideUpdateIsAskedTwice`: first allow keeps it waiting with `given == 1`.
  - `whatIsNotRecognisedIsAskedWithAWarning`: `CALL p()` → `unrecognised == true`.
  - `onlyMariaDBOffersChanges`: `run_change` on ClickHouse is an unknown tool, and is not in the tool list.
  - `aLostConnectionDuringAChange`: the reply says "It may or may not have run", sent once.
- [ ] **Step 2:** `swift test --filter ClaudeTests`. Expected: does not compile.
- [ ] **Step 3: Implement.** Prompt: replace "Nothing can be changed from here…" with: "run_change runs one statement that adds or changes data, after the user accepts it. You cannot remove anything: never try to run DELETE, DROP or TRUNCATE in any form. Write that SQL in a ```sql block and the user decides." On ClickHouse, keep today's sentence.
- [ ] **Step 4: Panel.** First question "Run this change?" with Run and Don't run; the second is a dialog, Cancel default. Warning: "BambooTable does not recognise this statement. It could remove data." The welcome text says Claude can propose changes that the user accepts, and never removes data.
- [ ] **Step 5:** `swift test`. Expected: PASS.
- [ ] **Step 6: Commit** `feat: Claude can propose changes, never removals`

### Task 6: The running query panel

**Files:**
- Create `app/Sources/BambooTable/RunningPanel.swift`, `app/Tests/BambooKitTests/KillTests.swift`
- Modify `MariaService.swift` (`cancel() async throws`), `TabSession.swift`, `ClickHouseTabSession.swift`, both query views, `core/src/clickhouse/session.rs`

**Interfaces, produces:**
```swift
public struct RunningQuery: Equatable, Sendable {
    public let sql: String, since: Date
    public var isStopping = false
    public var problem: String?     // why the last Kill failed
}
// Both sessions: public private(set) var running: RunningQuery?; isRunning is running != nil
//                public private(set) var wasStopped: Bool
```
ClickHouse keeps `running` until the core answers, instead of forgetting the query at once. The core drops the request before it sends `KILL`, so there a failed Kill cannot leave the panel open: the query ends with "The query may still be running on the server: <reason>". It counts as failed only when the server also refused `cancel_http_readonly_queries_on_client_close`; otherwise closing the request already stops it.

- [ ] **Step 1: Write the failing tests**
  - `killSaysStoppingThenStopped`: gated run; `cancel()` → `isStopping`; the run fails with "Query execution was interrupted" → `running == nil`, `wasStopped`, `queryError == nil`.
  - `aFailedKillIsShown`: `cancel` throws → `problem` set, `isStopping` false, still running, and Kill works again.
  - `killNeverHitsTheNextQuery`: the query ends while `cancel` is in flight → `isRunning` stays true until `cancel` returns, so a second `run` is not sent before.
  - `aQueryThatEndsAnywayShowsItsResult`: Kill, but the run succeeds → the result shows, `wasStopped` false.
- [ ] **Step 2:** `swift test --filter KillTests`. Expected: does not compile.
- [ ] **Step 3: Implement** both sessions and the core.
- [ ] **Step 4: Panel** over the results, shown once `since` is 1 second old: title "Query running", time as `m:ss` from a `TimelineView`, the first 600 characters of SQL, a red Kill button, "Stopping…" while it stops. It replaces the spinner and Cancel. After a Kill, the results area says "Query stopped".
- [ ] **Step 5:** Run both suites. Expected: PASS, including the existing ClickHouse cancel tests.
- [ ] **Step 6: Commit** `feat: panel to watch and kill a running query`

### Task 7: Try it for real

- [ ] **Step 1:** Run the app with `BAMBOO_WORKSPACE` set to a new file in the scratchpad, against the test containers. Check by hand: `SELECT SLEEP(20)` shows the panel after a second and Kill ends it; one row deleted asks twice; `DROP` wants the name; quitting during `SELECT SLEEP(60)` takes under 4 s and leaves no thread in `SHOW PROCESSLIST`.
- [ ] **Step 2:** Ask the Claude panel to delete a row in a test table: it writes the SQL in the chat and runs nothing. Needs the installed `claude`; if it cannot run, say so.
- [ ] **Step 3:** Update the "Asking first" and "Reads only" lines of `docs/superpowers/specs/2026-12-23-bambootable-claude-panel-design.md` to point to the new spec. Commit `docs: point the Claude panel design to the safety design`.
