# BambooTable Redis (read only) Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** A Redis tab that shows Bull/BullMQ queues and jobs, and cache keys with their values, without any command typing and without changing anything.

**Architecture:** A `redis` module in the Rust core exposes typed read calls over UniFFI; every command goes through one allow list. BambooKit holds a `RedisTabSession` per tab (like `TabSession`), and SwiftUI draws it.

**Tech Stack:** Rust `redis` 1.8 (`default-features = false`, `tokio-comp`, `tokio-native-tls-comp`), UniFFI, Swift 6, SwiftUI, Redis 7.4 and Node 22 containers for tests.

**Spec:** `docs/superpowers/specs/2026-12-23-bambootable-redis-design.md`

## Global Constraints

- Read only. `KEYS` is never sent. Only these commands: `AUTH SELECT CLIENT PING SCAN TYPE PTTL STRLEN GETRANGE HLEN HSTRLEN HGET HSCAN EXISTS LLEN LINDEX LRANGE SCARD SSCAN ZCARD ZSCORE ZRANGE ZREVRANGE XLEN XREVRANGE`.
- Limits: 200 items per collection value, 1 MB (1_048_576 bytes) of text, 50 jobs per page, key list pauses past 10 000 keys.
- Queue prefix `bull` by default; database number 0 by default.
- Auto refresh of counts every 5 s, off by default. ⌘R refreshes.
- Tests use only `bambootable-test-*` containers; never the user's Docker services.
- New saved fields are optional, so existing workspace files still load.
- Commits end with `Co-Authored-By: Claude Sonnet 5.6 <noreply@anthropic.com>`. Nothing is pushed or merged without the user's say.
- `scripts/bundle-app.sh` is not run while the user's BambooTable runs from `build/`.

## Review Focus

- No queue found under the prefix: the Queues side says so and names the prefix (Task 5).
- A very large keyspace: results show as they arrive; closing the tab or changing the filter stops the scan (Task 5).
- Clicking another queue, job or key before the answer arrives: the late answer is dropped (Task 5).
- A job field or key value that is binary or over 1 MB: shown as such, never a failure (Tasks 2, 3).
- A server whose access rules forbid a command: its message shows, the rest keeps working (Tasks 1, 5).

---

### Task 1: Core Redis session and test server

**Files:**
- Create: `core/src/redis/mod.rs`, `core/src/redis/session.rs`
- Modify: `core/Cargo.toml`, `core/src/lib.rs` (`pub mod redis;`), `scripts/test-db.sh`, `core/src/tunnel.rs` and `core/src/mariadb/*` (move `TunnelConfig` to `tunnel.rs`, still exported)

**Interfaces — Produces:**

```rust
pub struct RedisConfig { host: String, port: u16, user: Option<String>, password: Option<String>,
                         database: u32, tls: bool, tunnel: Option<TunnelConfig> }   // uniffi::Record
pub struct RedisSession;                                                            // uniffi::Object
  async fn connect(config: RedisConfig) -> Result<Arc<Self>, CoreError>   // constructor; ends with PING
  async fn ping(&self) -> Result<(), CoreError>
  async fn close(&self)
  pub(crate) async fn read<T: FromRedisValue>(&self, cmds: Vec<redis::Cmd>) -> Result<Vec<T>, CoreError>
```

`read` pipelines, refuses any command not in the allow list with `CoreError::InvalidInput` before sending, waits at most 30 s (then drops the connection, like `give_up`). Errors: `WRONGPASS`/`NOAUTH` → `Auth`; I/O → `ConnectionLost`; `MOVED`/`ASK` → `Database { "Redis Cluster is not supported" }`; other server errors → `Database`. Connect timeout 10 s. TLS through a tunnel verifies the server's name, as MariaDB does.

`test-db.sh up` also runs `bambootable-test-redis` (`redis:7.4`, `127.0.0.1:36379`, `--requirepass bamboo-test-pw`), waits for `PING`, and creates ACL user `reader` / `reader-pw` with `~* -@all` plus exactly the allowed commands (`CLIENT` only as `+client|setinfo`, which the library sends on connect). `down` removes it.

- [ ] **Step 1: Write failing tests** (all `#[ignore]` except the first)

```rust
#[test] fn writes_are_not_on_the_list()          // allowed("GET"), allowed("SET"), allowed("KEYS"), allowed("DEL") all false; allowed("scan") true
#[tokio::test] async fn connects_as_a_reader_and_pings()   // reader/reader-pw → ping Ok
#[tokio::test] async fn wrong_password_is_auth()           // matches Err(CoreError::Auth { .. })
#[tokio::test] async fn database_out_of_range_is_refused() // database: 9999 → Err(CoreError::Database { .. })
#[tokio::test] async fn a_command_outside_the_list_is_never_sent() // read(cmd("SET")) → InvalidInput; EXISTS of that key == 0
#[tokio::test] async fn connects_through_the_tunnel()      // host bambootable-test-redis:6379 via testssh, as the MariaDB tunnel test does
```

- [ ] **Step 2:** `scripts/test-db.sh test redis` — Expected: does not compile (no `redis` module).
- [ ] **Step 3:** Implement. Hold `Mutex<Option<(MultiplexedConnection, Option<Arc<Tunnel>>)>>`.
- [ ] **Step 4:** `scripts/test-db.sh test` — Expected: all pass, MariaDB tests included.
- [ ] **Step 5:** Commit `feat: read-only Redis session in the core`.

### Task 2: Core keys and values

**Files:** Create `core/src/redis/keys.rs`.

**Interfaces — Consumes:** `RedisSession::read`. **Produces:**

```rust
pub struct RedisText { text: String, binary: bool, cut: bool }   // binary shown as \xNN escapes
pub struct ScanPage { keys: Vec<Vec<u8>>, cursor: u64 }          // cursor 0 = finished
pub enum RedisValue { Text{value: RedisText}, Fields{fields: Vec<RedisField>}, Items{items: Vec<RedisText>},
                      Scored{items: Vec<RedisScored>}, Entries{entries: Vec<RedisEntry>}, Unsupported }
pub struct RedisField { name: RedisText, value: RedisText }
pub struct RedisScored { member: RedisText, score: f64 }
pub struct RedisEntry { id: String, fields: Vec<RedisField> }
pub struct KeyDetail { type_name: String, ttl_ms: Option<u64>, size: u64, value: RedisValue, more: bool }
async fn scan_keys(&self, pattern: String, cursor: u64) -> Result<ScanPage, CoreError>   // one SCAN, COUNT 1000
async fn key(&self, name: Vec<u8>) -> Result<Option<KeyDetail>, CoreError>               // None when missing
pub(crate) fn text(bytes: &[u8], limit: usize) -> RedisText   // cuts on a UTF-8 boundary
```

`size` is bytes for strings, element count otherwise. Lists and sorted sets give the first 200; streams the newest 200; hashes and sets stop after 200 gathered by `HSCAN`/`SSCAN`. Every element is cut to 1 MB.

- [ ] **Step 1: Failing tests** (seed each test under its own random prefix, using a root-password connection for writes)

```rust
#[test] fn text_marks_binary_and_cuts_on_a_boundary()  // [0xff,0x00] → binary, "\\xff\\x00"; "é"*3 limit 3 → "é", cut
#[tokio::test] async fn scan_finds_matching_keys()     // loop until cursor 0: exactly the 3 seeded "p:cache:*"
#[tokio::test] async fn reads_each_type()              // string, hash, list, set, zset, stream: type_name, size, value
#[tokio::test] async fn long_values_say_there_is_more()// 500-item list → 200 items, more, size 500; 2 MB string → cut, size 2097152
#[tokio::test] async fn expiry_and_missing_keys()      // no TTL → None; EX 100 → Some(<=100000); absent → Ok(None)
```

- [ ] **Step 2:** `scripts/test-db.sh test redis` — Expected: fails to compile.
- [ ] **Step 3:** Implement.
- [ ] **Step 4:** Same command — Expected: PASS.
- [ ] **Step 5:** Commit `feat: browse Redis keys and values`.

### Task 3: Core Bull queues and jobs

**Files:** Create `core/src/redis/bull.rs`, `core/tests/bullseed/{Dockerfile,package.json,seed.js}`; modify `scripts/test-db.sh` (build the seeder, `FLUSHDB` database 1, run it against database 1 on every `up`).

`seed.js` uses current `bull` and `bullmq`, prefix `bull`: queue `legacy` (Bull) and `modern` (BullMQ), each with 2 waiting, 1 active (worker takes it and the process exits without closing), 1 delayed by 1 h, 1 completed with a return value, 1 failed with error `SMTP connection refused` after 1 attempt; queue `paused` (BullMQ) paused with 1 job. Job names `send-welcome`, data `{"to":"ana@example.com"}`.

**Interfaces — Consumes:** `read`, `text`, `RedisText`. **Produces:**

```rust
pub enum JobState { Waiting, Active, Delayed, Completed, Failed, Paused, Prioritized, WaitingChildren }
pub struct QueuePage { names: Vec<String>, cursor: u64 }
pub struct StateCount { state: JobState, count: u64 }                 // all eight, in the enum's order
pub struct JobSummary { id: String, name: String, created_ms: Option<u64>, finished_ms: Option<u64>,
                        delayed_until_ms: Option<u64>, attempts: u32, error: Option<String>, missing: bool }
pub struct JobDetail { summary: JobSummary, data: RedisText, options: RedisText, progress: RedisText,
                       return_value: RedisText, failure: RedisText, stacktrace: RedisText,
                       processed_ms: Option<u64> }                    // absent field → empty text
async fn scan_queues(&self, prefix: String, cursor: u64) -> Result<QueuePage, CoreError>
async fn queue_counts(&self, prefix: String, queue: String) -> Result<Vec<StateCount>, CoreError>
async fn jobs(&self, prefix: String, queue: String, state: JobState, offset: u64) -> Result<Vec<JobSummary>, CoreError>
async fn job(&self, prefix: String, queue: String, id: String) -> Result<Option<JobDetail>, CoreError>
```

- Queues come from `SCAN MATCH <prefix>:*:id` and `:meta` (glob characters in the prefix escaped), COUNT 1000, one step per call.
- Lists: `wait`, `active`, `paused`; sorted sets: `delayed`, `completed`, `failed`, `prioritized`, `waiting-children`.
- Order: waiting and paused next-to-run first (list tail); completed and failed newest first; delayed and prioritized lowest score first.
- BullMQ markers (`0:…`) in `wait` are neither counted nor listed.
- Delayed run time is `floor(score / 4096)`. Attempts read `attemptsMade`, else `atm`.
- A field over 1 MB is not fetched: `text` says `too large to show (N bytes)`, `cut` true.
- `error` is the first line of `failedReason`, at most 300 characters. A listed id without a hash is `missing`.

- [ ] **Step 1: Failing tests** (each runs for `legacy` and `modern`, as `reader`, database 1)

```rust
async fn finds_the_queues()            // all pages: {"legacy","modern","paused"}
async fn counts_every_state()          // waiting 2, active 1, delayed 1, completed 1, failed 1; paused queue: paused 1, waiting 0
async fn lists_and_reads_a_failed_job()// error "SMTP connection refused", attempts 1, data contains ana@example.com, stacktrace not empty
async fn delayed_job_says_when()       // delayed_until_ms within 60 s of seed time + 1 h
async fn completed_job_has_a_result()  // return_value not empty, finished_ms Some
async fn waiting_jobs_come_next_first()// first listed id is the first added
async fn an_oversized_field_and_a_vanished_job() // HSET data 2 MB by admin → cut text; job("nope") → None
```

- [ ] **Step 2:** `scripts/test-db.sh test bull` — Expected: fails to compile.
- [ ] **Step 3:** Implement. If a test contradicts a layout rule above, the real libraries win; ledger a ruling.
- [ ] **Step 4:** `scripts/test-db.sh test` — Expected: all pass.
- [ ] **Step 5:** Commit `feat: read Bull and BullMQ queues`.

### Task 4: Redis connections in Swift

**Files:**
- Create: `app/Sources/BambooKit/RedisService.swift`
- Modify: `Models.swift` (`Connection.queuePrefix: String?`), `ConnectionDraft.swift` (`queuePrefix = ""`), `AppModel.swift` (`testLogin`, injected `redis:` connector), `ConnectionSheet.swift`
- Test: `ConnectionDraftTests.swift`, new `RedisConnectionTests.swift`, new `FakeRedis.swift`

Run `scripts/build-core.sh` first.

**Interfaces — Produces:**

```swift
public protocol RedisService: Sendable {   // one method per core call of Tasks 1–3, same names in camelCase, plus close()
    func scanKeys(pattern: String, cursor: UInt64) async throws -> ScanPage
    func key(_ name: Data) async throws -> KeyDetail?
    func scanQueues(prefix: String, cursor: UInt64) async throws -> QueuePage
    func queueCounts(prefix: String, queue: String) async throws -> [StateCount]
    func jobs(prefix: String, queue: String, state: JobState, offset: Int) async throws -> [JobSummary]
    func job(prefix: String, queue: String, id: String) async throws -> JobDetail?
    func close() async
}
public typealias RedisConnector = @Sendable (RedisConfig) async throws -> any RedisService
public func redisConfig(_ connection: Connection, password: String?) -> RedisConfig
// AppModel.init(store:secrets:maria:redis: = RustRedis.connect)
// final class FakeRedis: RedisService — canned answers, a call log, hooks to delay or throw
```

- [ ] **Step 1: Failing tests**

```swift
redisDraftKeepsPrefixAndDatabase()   // round trip; empty prefix → nil
redisDatabaseMustBeANumber()         // "x" and "-1" give "Database must be a number."; "" and "3" none
oldWorkspaceWithoutPrefixLoads()
redisConfigDefaults()                // no user → nil, database "" → 0, tunnel passed through
testingARedisConnectionLogsIn()      // model.testLogin → "Connected" through FakeRedis; failure → its message
```

- [ ] **Step 2:** `cd app && swift test --filter "redis|Redis|Prefix"` — Expected: fails to compile.
- [ ] **Step 3:** Implement. In the sheet, for Redis: "Database" prompt `0`, a "Queue prefix" row prompt `bull`, Test connection logs in and works with a tunnel.
- [ ] **Step 4:** `swift test` — Expected: all pass.
- [ ] **Step 5:** Commit `feat: Redis connection settings and service`.

### Task 5: Redis tab session

**Files:** Create `app/Sources/BambooKit/RedisTabSession.swift`; modify `AppModel.swift`. Test: `RedisSessionTests.swift`.

**Interfaces — Consumes:** `RedisService`, `FakeRedis`, `message(of:)`. **Produces:**

```swift
@MainActor protocol LiveSession: AnyObject { var pendingCount: Int { get }; func close() async }  // TabSession and RedisTabSession
public func AppModel.redisSession(for tabID: UUID) -> RedisTabSession?
public enum RedisSide: Sendable { case queues, keys }
@MainActor @Observable public final class RedisTabSession {
    public enum State: Equatable { case connecting, ready, failed(String) }
    public let prefix: String
    public private(set) var state: State
    public var side: RedisSide                       // .queues at first
    public var errorMessage: String?
    public private(set) var queues: [String]         // sorted
    public private(set) var counts: [String: [JobState: Int]]
    public private(set) var queue: String?; public private(set) var jobState: JobState
    public private(set) var jobs: [JobSummary]; public private(set) var page: Int
    public private(set) var job: JobDetail?; public private(set) var jobGone: Bool
    public var keyFilter: String
    public private(set) var keys: [Data]; public private(set) var keysPaused: Bool
    public private(set) var isScanning: Bool
    public private(set) var selectedKey: Data?; public private(set) var keyDetail: KeyDetail?
    public var autoRefresh: Bool                     // false
    public func connect() async, reconnect() async, close() async
    public func select(queue: String) async, select(state: JobState) async, show(page: Int) async
    public func select(job id: String) async, select(key: Data) async
    public func scanKeys() async                     // from the start, with keyFilter
    public func continueScan() async
    public func refresh() async, refreshCounts() async
}
```

Rules: after connecting, queues are scanned page by page and listed as found, each with its counts; the first queue is selected. A new selection opens on `.failed` when it has failed jobs, else `.waiting`. A filter without `*` matches as `*text*` (glob characters escaped). Scanning stops at the first page that brings the total past 10 000 and sets `keysPaused`; `continueScan` allows 10 000 more. Keys are sorted, without duplicates (SCAN may repeat). A new scan, a new selection or `close()` makes older answers be ignored and older scans stop. `ConnectionLost` → `.failed`; other errors → `errorMessage`, the rest stays.

- [ ] **Step 1: Failing tests**

```swift
connectingListsQueuesWithCountsAndOpensTheFirst()
aQueueWithFailuresOpensOnThem()
noQueueLeavesAnEmptyList()
aLateAnswerForAnotherQueueIsDropped()
aVanishedJobIsReported()                 // job → nil sets jobGone
scanPausesPastTheLimitAndContinues()
aNewFilterStopsTheOlderScan()            // and the pattern sent is "*cache*"
closingStopsTheScan()
aRefusedCommandKeepsTheScreen()          // Database error → errorMessage, state .ready
aLostConnectionFailsTheTab()
redisTabsGetASessionAndLoseItWithTheTab() // AppModel: session once, closed on closeTab and on connection change
```

- [ ] **Step 2:** `swift test --filter RedisSession` — Expected: fails to compile.
- [ ] **Step 3:** Implement, with one generation counter per thing shown (queues, jobs, job, keys, key).
- [ ] **Step 4:** `swift test` — Expected: all pass.
- [ ] **Step 5:** Commit `feat: Redis tab state`.

### Task 6: Presentation helpers

**Files:** Create `app/Sources/BambooKit/RedisPresentation.swift`. Test: `RedisPresentationTests.swift`.

**Interfaces — Produces:**

```swift
public struct KeyNode: Identifiable { public let id: String; public let label: String; public let key: Data?; public var children: [KeyNode]?; public var count: Int }
public func keyTree(_ keys: [Data]) -> [KeyNode]        // folders split on ":", folders first, then by name
public func indentedJSON(_ text: String) -> String?     // nil when not an object or array; keeps key order and numbers as written
public func copyJSON(_ job: JobDetail) -> String
public func copyText(_ detail: KeyDetail) -> String     // string: the value; otherwise JSON
```

- [ ] **Step 1: Failing tests**

```swift
keysBecomeFolders()              // ["cache:user:1","cache:user:2","session"] → cache(2)/user(2)/1,2 then session
aKeyThatIsAlsoAFolderShowsTwice()// ["a","a:b"]
binaryKeyNamesStillShow()
jsonIsIndentedAsWritten()        // {"b":12345678901234567890,"a":"x,{y}"} keeps order, digits, the string intact
plainTextIsNotJSON()             // "hello", "12" → nil
aJobCopiesAsValidJSON()          // parses; data is nested JSON when it is JSON, else a string
```

- [ ] **Step 2:** `swift test --filter "keys|json|JSON|Copies"` — Expected: fails to compile.
- [ ] **Step 3:** Implement. `indentedJSON` validates with `JSONSerialization`, then re-indents by walking the characters (never re-encodes).
- [ ] **Step 4:** `swift test` — Expected: all pass.
- [ ] **Step 5:** Commit `feat: key folders and JSON text for Redis`.

### Task 7: Queue screens

**Files:** Create `app/Sources/BambooTable/Redis/{RedisTabView,QueueList,JobViews}.swift`; modify `TabView.swift`. Test: `app/Tests/BambooTableTests/RedisViewTests.swift`.

**Interfaces — Consumes:** `RedisTabSession`, `indentedJSON`, `copyJSON`. Follow `MariaTabView` and `TableList` for states, spacing, `BambooSegmented`, `EmptyArt`, `ErrorStrip`.

Layout: left column 200 pt with "db N", Queues | Keys switch, queues with a red failed count. Right: state buttons with counts (empty paused, prioritized and waiting-on-children hidden), refresh (⌘R) and "Auto refresh" switch, job list with 50 per page, job detail below with "Copy as JSON". Times relative ("2 min ago"), exact time on hover. Empty queue list: `No queue found with the prefix "bull".` Auto refresh is a `.task` that calls `refreshCounts()` every 5 s while on.

- [ ] **Step 1: Failing test** — render `RedisTabView` over a `FakeRedis` session in an off-screen window and read the drawn text (as `QuickJumpViewTests` does; move `drawnText` to a shared test file):

```swift
queuesShowTheirNamesStatesAndFailedJobs()  // "emails", "Failed", "send-welcome", "SMTP connection refused"
anEmptyServerNamesThePrefix()              // contains "bull"
```

- [ ] **Step 2:** `swift test --filter "queues|Prefix"` — Expected: fails to compile.
- [ ] **Step 3:** Implement the views.
- [ ] **Step 4:** `swift test` — Expected: all pass.
- [ ] **Step 5:** Commit `feat: Bull queue screens`.

### Task 8: Keys screen and live check

**Files:** Create `app/Sources/BambooTable/Redis/{KeyList,KeyDetailView}.swift`. Test: `RedisViewTests.swift`, new `app/Tests/BambooKitTests/LiveRedisTests.swift`.

**Interfaces — Consumes:** `keyTree`, `copyText`, `RedisTabSession`.

Left: filter box (runs on Return), folder tree with counts, "Show more keys" when paused, a spinner while scanning. Right: type, TTL ("no expiry" when none), size, "Copy", the value by type, "Only part is shown" when cut or more, "binary" marks.

- [ ] **Step 1: Failing tests**

```swift
aSelectedKeyShowsItsTypeExpiryAndValue()     // view: "string", "no expiry", the value
@Test(.enabled(if: BAMBOO_LIVE_DB)) liveQueuesAndKeysRead()  // RustRedis as reader, db 1: queues == ["legacy","modern","paused"], one failed job read, scan finds "bull:legacy:id"
```

- [ ] **Step 2:** `swift test --filter "Key|key"` — Expected: fails to compile.
- [ ] **Step 3:** Implement.
- [ ] **Step 4:** `BAMBOO_LIVE_DB=1 swift test` with the test containers up — Expected: all pass.
- [ ] **Step 5:** Build a check copy of the app into the scratchpad (bundle id `dev.bambootable.check`, own `BAMBOO_WORKSPACE`), look at both sides in dark and light against the seeded server, then quit it by PID. Commit `feat: Redis key browser`.
