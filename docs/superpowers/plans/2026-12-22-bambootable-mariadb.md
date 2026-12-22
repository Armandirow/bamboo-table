# BambooTable MariaDB Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Browse, query and directly edit MariaDB, locally or through an SSH tunnel.

**Architecture:** The Rust core owns tunnels, sessions, queries, write detection and row changes, one session per open tab. `BambooKit` holds tab state and pending edits with tests; the app target adds an AppKit grid and editor.

**Tech Stack:** `mysql_async` 0.37, system `/usr/bin/ssh`, UniFFI, SwiftUI with `NSTableView` and `NSTextView`, Docker for integration tests.

**Spec:** `docs/superpowers/specs/2026-12-22-bambootable-design.md`

**Not in this plan (next one):** query history, completion, CSV/JSON export, tables in ⌘K.

## Global Constraints

- Target server: MariaDB 10.11.16 (local and production).
- macOS 26 or later, Apple silicon. Secrets only in the Keychain; never in files, logs, error messages or process arguments.
- Automated tests use their own throwaway containers (`bambootable-test-*`), never the user's databases.
- Enter applies a cell edit, Tab applies and moves to the next cell, Esc cancels. No clicking outside.
- Confirm before write off: applying writes immediately. On: the change is pending; ⌘↩ with the grid focused shows the SQL, then writes all pending changes in one transaction.
- Editable only when rows come from one table and include its primary or unique key; otherwise read-only, saying why.
- A write must match exactly one row with its previous value, else nothing is written and the conflict is shown.
- `NULL` and empty string are set and displayed differently.
- Writes are never retried automatically. The UI never blocks on the database.
- Workspace files written by the shell version must still load.
- Commit messages end with `Co-Authored-By: Claude Sonnet 5.6 <noreply@anthropic.com>`.

## Review Focus

1. Table without a unique key, a view, a join or self-join: read-only with a reason (Task 6).
2. A value the grid cannot show in full (long text, binary): never written back shortened (Tasks 4, 6).
3. Old-value check with floats, decimals, `latin1` accents and case-only changes by someone else: no false conflict, no missed one (Task 6).
4. A non-transactional table (MyISAM): read-only with a reason, so no write can be left half done (Task 6).
5. Tunnel dies or server restarts mid-session: clear error, Reconnect button, no retry (Tasks 2, 7).

## Files

```
core/src/{lib,error,tunnel}.rs
core/src/mariadb/{mod,session,schema,value,query,statements,edit}.rs
core/tests/{common/mod,connect,tunnel,schema,query,edit}.rs
scripts/test-db.sh, core/tests/sshd/Dockerfile
app/Sources/BambooKit/{TabSession,EditBuffer,GridData}.swift   (+ Models.swift, Workspace.swift)
app/Sources/BambooTable/MariaDB/{MariaTabView,TableList,StructureView,ContentView,QueryView,DataGrid,SQLEditor,ReviewSheet}.swift
```

---

### Task 1: Test server and connection

**Files:** `scripts/test-db.sh`, `core/src/error.rs` (move `CoreError`), `core/src/mariadb/{mod,session}.rs`, `core/tests/common/mod.rs`, `core/tests/connect.rs`.

**Interfaces:** Produces
```rust
struct TunnelConfig { host: String, user: Option<String>, port: Option<u16>, config_file: Option<String> }
struct MariaConfig { host: String, port: u16, user: String, password: Option<String>, database: Option<String>, tls: bool, tunnel: Option<TunnelConfig> }
#[uniffi::Object] struct MariaSession;
async fn MariaSession::connect(config: MariaConfig) -> Result<Arc<MariaSession>, CoreError>
fn server_version(&self) -> String
async fn close(&self)
```
`CoreError` gains `Auth { message }`, `Database { message }`, `ConnectionLost { message }`, `Tunnel { message }`, `Conflict { message }`.

- [ ] **Step 1:** `scripts/test-db.sh up|down|test`: starts `bambootable-test-mariadb` (`mariadb:10.11.16`, 127.0.0.1:33306, throwaway password), waits until it accepts logins; `test` runs `cargo test -- --ignored --test-threads=4`. Integration tests are `#[ignore]` so plain `cargo test` needs no Docker.
- [ ] **Step 2: Failing tests:** `connects_and_reports_version` (starts with `10.11`); `wrong_password_is_auth_error` and the message does not contain the password; `closed_port_is_unreachable`; `unknown_database_is_database_error`; `connect_times_out` (10.255.255.1, under 15 s).
- [ ] **Step 3:** `scripts/test-db.sh up && scripts/test-db.sh test` — FAIL.
- [ ] **Step 4: Implement.** utf8mb4, `client_found_rows(true)`, no multi-statements, 10 s connect timeout. TLS verifies the certificate.
- [ ] **Step 5:** tests pass. **Commit** `feat(core): connect to MariaDB`

### Task 2: SSH tunnel

**Files:** `core/src/tunnel.rs`, `core/tests/tunnel.rs`, `core/tests/sshd/Dockerfile`; extend `test-db.sh`.

**Interfaces:**
- Consumes: `TunnelConfig`.
- Produces: `async fn open_tunnel(cfg: &TunnelConfig, target_host: &str, target_port: u16) -> Result<Arc<Tunnel>, CoreError>`; `Tunnel::local_port() -> u16`. Equal config and target share one tunnel; the `ssh` process dies with the last `Arc`. `MariaSession::connect` uses it.

`ssh -N -L 127.0.0.1:<free>:<target>:<port> -o BatchMode=yes -o ExitOnForwardFailure=yes -o ServerAliveInterval=15 [-F file] [-p port] [-l user] -- <host>`. BatchMode: keys or agent only, no password prompts. The error carries ssh's stderr.

- [ ] **Step 1:** test containers: `bambootable-test-sshd` on the same Docker network, port 32222; `test-db.sh` generates a throwaway key and ssh config under `core/target/test-ssh/`.
- [ ] **Step 2: Failing tests:** `queries_through_tunnel`; `two_sessions_share_one_ssh_process`; `process_gone_after_close`; `bad_key_is_tunnel_error_with_reason`; `host_starting_with_dash_is_rejected`; `killed_tunnel_gives_connection_lost`.
- [ ] **Step 3:** FAIL. **Step 4:** implement. **Step 5:** pass. **Commit** `feat(core): SSH tunnel`

### Task 3: Schema

**Files:** `core/src/mariadb/schema.rs`, `core/tests/schema.rs`.

**Interfaces:** Produces on `MariaSession`
```rust
async fn databases() -> Vec<String>
async fn tables(db) -> Vec<TableInfo>          // { name, kind: Table|View, engine: Option<String>, approx_rows: Option<u64> }
async fn structure(db, table) -> TableStructure // { columns: Vec<ColumnInfo>, indexes: Vec<IndexInfo> }
// ColumnInfo { name, type_name, nullable, default: Option<String>, extra }, IndexInfo { name, columns, unique, primary }
```
(all `Result<_, CoreError>`). Values come from `information_schema` with bound parameters.

- [ ] **Step 1: Failing tests** on a fixture schema: `lists_tables_and_views_sorted`; `structure_has_columns_in_order`; `composite_index_columns_in_order`; `quoted_names_work` (table ``we`ird name``).
- [ ] **Step 2:** FAIL. **Step 3:** implement. **Step 4:** pass. **Commit** `feat(core): MariaDB schema`

### Task 4: Queries

**Files:** `core/src/mariadb/{value,query,statements}.rs`, `core/tests/query.rs`.

**Interfaces:** Produces
```rust
enum Cell { Null, Text { value: String, truncated: bool }, Binary { bytes: u64 } }
struct ResultColumn { name, type_name, source: Option<ColumnSource> }   // ColumnSource { database, table, alias, column }
#[uniffi::Object] ResultSet: columns() -> Vec<ResultColumn>; row_count() -> u64; rows(offset, limit) -> Vec<Vec<Cell>>; capped() -> bool; affected_rows() -> u64; elapsed_ms() -> u64
async fn MariaSession::run(sql: String, access: Access) -> Arc<ResultSet>   // enum Access { ReadOnly, ReadWrite }
async fn MariaSession::browse(db, table, filter: Option<String>, sort: Option<Sort>, offset: u64) -> Arc<ResultSet>  // 500 rows; Sort { column, descending }
async fn MariaSession::cancel()
fn split_statements(sql: String) -> Vec<Statement>   // { text, start: u32, end: u32 } in UTF-16 units
```
`run` keeps at most 10 000 rows and sets `capped`. Text over 10 000 characters is cut with `truncated`. `ReadOnly` wraps the statement in `START TRANSACTION READ ONLY`. `cancel` sends `KILL QUERY` on a second connection. `filter` is the user's `WHERE` text, run read-only as a single statement.

- [ ] **Step 1: Failing tests:** `null_and_empty_differ`; `types_render_as_server_text` (decimal, datetime(6), float, unsigned bigint, json, enum, latin1 accent); `blob_is_binary`; `long_text_is_truncated`; `result_is_capped`; `source_columns_reported` (alias `SELECT name AS n`); `browse_pages_sorts_filters`; `bad_filter_is_database_error`; `filter_with_second_statement_fails`; `cancel_stops_sleep` (`SELECT SLEEP(30)` ends in under 5 s and the session stays usable); `split_ignores_semicolons_in_strings_and_comments`; `split_offsets_with_emoji`.
- [ ] **Step 2:** FAIL. **Step 3:** implement. **Step 4:** pass. **Commit** `feat(core): run queries`

### Task 5: Write detection

**Files:** extend `core/src/mariadb/statements.rs`.

**Interfaces:** Produces `fn classify(sql: String) -> StatementKind` (`Read | Write`).

`Read` only for `SELECT`, `SHOW`, `DESCRIBE`, `DESC`, `EXPLAIN`, `WITH … SELECT`, after comments. Everything else is `Write`, including: `INTO` outside strings, executable comments `/*!` `/*M!`, `ANALYZE`, `EXPLAIN ANALYZE`, `CALL`, `SET`, and anything unrecognised or unterminated.

- [ ] **Step 1: Failing table test** `classifies` with every case above plus `-- DROP\nSELECT 1` (Read), `SELECT 'into'` (Read), `(SELECT 1)` (Read), `WITH a AS (SELECT 1) DELETE FROM t` (Write), empty (Write). Integration: `read_only_run_blocks_writing_function`.
- [ ] **Step 2:** FAIL. **Step 3:** implement. **Step 4:** pass. **Commit** `feat(core): classify statements`

### Task 6: Row changes

**Files:** `core/src/mariadb/edit.rs`, `core/tests/edit.rs`.

**Interfaces:** Produces
```rust
enum EditTarget { Editable { database, table, key: Vec<u32>, editable: Vec<bool> }, ReadOnly { reason: String } }
async fn MariaSession::edit_target(result: Arc<ResultSet>) -> EditTarget
struct ColumnValue { column: String, value: Option<String> }   // None = NULL
enum RowChange { Update { database, table, key, old, new: Vec<ColumnValue> }, Insert { database, table, values }, Delete { database, table, key, old } }
fn preview_sql(changes: Vec<RowChange>) -> Vec<String>
async fn MariaSession::apply(changes: Vec<RowChange>) -> u32   // Err(Conflict) rolls back
```
`key` indexes the result columns of the primary key, else a unique key with no nullable column. Binary and truncated cells, expressions and generated columns are not editable. Transactional base tables only, one alias.

Old values are compared byte for byte: `CAST(CAST(col AS CHAR) AS BINARY) <=> CAST(? AS BINARY)`; each update or delete must match exactly one row. Values are bound, identifiers backtick-escaped. The transaction runs with `STRICT_ALL_TABLES`, so nothing is silently cut.

- [ ] **Step 1: Failing tests:** `edit_target_reasons` (no key, view, join, self-join, key not selected); `composite_key_is_editable`; `update_applies`; `changed_row_is_conflict_and_writes_nothing`; `case_only_change_is_conflict`; `float_decimal_latin1_no_false_conflict`; `deleted_row_is_conflict`; `second_failure_rolls_back_first`; `insert_uses_defaults_for_omitted_columns`; `null_and_empty_written_distinctly`; `too_long_value_is_error`; `myisam_is_read_only`.
- [ ] **Step 2:** FAIL. **Step 3:** implement. **Step 4:** pass. **Commit** `feat(core): row editing`

### Task 7: Tab session and browsing UI

**Files:** `TabSession.swift`, `Models.swift`, `TabView.swift`, `MariaDB/{MariaTabView,TableList,StructureView}.swift`, `ConnectionSheet.swift`; tests `TabSessionTests.swift`.

**Interfaces:**
- Consumes: Tasks 1, 3; `AppModel`, `SecretStore`.
- Produces: `protocol MariaService` (the session calls above, so tests use a fake) ; `@MainActor @Observable final class TabSession { enum State { connecting, ready, failed(String) }; func connect() async; func reconnect() async; func select(database:table:) }`; `AppModel.session(for tab:) -> TabSession`, closed with the tab or when its connection is edited. `WorkspaceTab` gains optional `database`, `table`, `mode: ViewMode?` (`structure|content|query`).

The tab shows a table list with filter on the left and `Structure | Content | Query` on top. Failures show the message and Reconnect. "Test connection" now logs in for MariaDB, tunnel included.

- [ ] **Step 1: Failing tests:** `failedConnectShowsMessage`; `connectionLostOffersReconnectWithoutRetrying` (one connect call); `editingConnectionClosesSession`; `selectionIsSaved`; `shellWorkspaceStillLoads`.
- [ ] **Step 2:** FAIL. **Step 3:** implement. **Step 4:** pass; bundle and screenshot against the test container, direct and tunnelled.
- [ ] **Step 5: Commit** `feat: browse MariaDB`

### Task 8: Grid and Content

**Files:** `GridData.swift`, `MariaDB/{DataGrid,ContentView}.swift`; tests `GridDataTests.swift`.

**Interfaces:** Produces `struct GridData { columns; rows: [[Cell]]; mutating func append(page:) ; func tsv(rows:columns:) -> String }` and `DataGrid(data:editing:onCommit:)` wrapping `NSTableView`.

Header click sorts, a `WHERE` field filters, scrolling to the end loads the next 500. `NULL` is grey italic, empty is blank, binary shows its size, truncated ends with `…`. ⌘C copies the selection as TSV.

- [ ] **Step 1: Failing tests:** `appendingPageKeepsRows`; `tsvEscapesTabsAndNewlines`; `tsvCopiesNullAsEmpty`.
- [ ] **Step 2:** FAIL. **Step 3:** implement. **Step 4:** pass; check 100 000 rows scroll smoothly in the bundled app. **Commit** `feat: table content grid`

### Task 9: Query view

**Files:** `MariaDB/{QueryView,SQLEditor}.swift`; extend `TabSession.swift`.

**Interfaces:** Produces `TabSession.run(sql:selection:) async`, `TabSession.cancel()`, `var confirmation: String?`, `func confirm()`.

`SQLEditor` is an `NSTextView` with smart quotes, dashes and spelling correction off. ⌘↩ runs the selection, else the statement at the cursor. With confirm before write on, a `Write` statement asks first and reads run `ReadOnly`; with it off, everything runs `ReadWrite`. Shows rows, affected rows, time, the 10 000-row cap, errors, and a Cancel button.

- [ ] **Step 1: Failing tests:** `runsStatementAtCursor`; `runsSelection`; `writeOnConfirmGroupWaitsForConfirmation` (no run call until `confirm()`); `readOnConfirmGroupRunsReadOnly`; `movingCursorDoesNotChangeWhatIsConfirmed`; `secondRunWhileRunningIsIgnored`.
- [ ] **Step 2:** FAIL. **Step 3:** implement. **Step 4:** pass; check typing `'` stays straight. **Commit** `feat: query view`

### Task 10: Editing UI

**Files:** `EditBuffer.swift`, `MariaDB/{DataGrid,ReviewSheet,ContentView,QueryView}.swift`; tests `EditBufferTests.swift`.

**Interfaces:**
- Consumes: `EditTarget`, `RowChange`, `preview_sql`, `apply`.
- Produces: `struct EditBuffer { mutating func set(row:column:value:); addRow(); delete(rows:); discard(); var changes: [RowChange] }`, keyed by primary key so sorting, paging and refresh keep it.

Content and editable query results use it. NULL is set from the cell's context menu. ⌥↩ inserts a newline. A new row stays a draft until ⌘↩, even with confirm off. Deleting several rows asks first, even with confirm off. Closing a tab or quitting with pending changes asks. A conflict keeps the changes and offers Refresh.

- [ ] **Step 1: Failing tests:** `editBackToOriginalIsNoChange`; `twoEditsSameRowMakeOneUpdate`; `editThenDeleteIsOneDelete`; `deletingNewRowDropsIt`; `emptyAndNullAreDifferentChanges`; `changesSurviveReorder`; `immediateModeAppliesOnCommit`; `confirmModeHoldsUntilApply`; `failedApplyKeepsChanges`.
- [ ] **Step 2:** FAIL. **Step 3:** implement. **Step 4:** pass; in the bundled app against the test container check Enter, Tab, Esc, add, delete, review and conflict.
- [ ] **Step 5: Commit** `feat: edit MariaDB data`
