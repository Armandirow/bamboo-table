# BambooTable Query Tools Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Copy rows for chat, per-connection bookmarks and history, completion with SQL colouring, and tables in ⌘K.

**Architecture:** All rules (copy formats, library, completion) are plain values in `BambooKit` with Swift tests; the views only wire them up. The Rust core gains a column listing, a password check and its existing tokenizer exported.

**Tech Stack:** Swift 6.2 (SwiftUI, AppKit), Rust core over UniFFI, Swift Testing, MariaDB 10.11.

**Spec:** `docs/superpowers/specs/2026-12-23-bambootable-query-tools-design.md`

## Global Constraints

- macOS 26, Apple silicon. No new dependencies.
- Code is maintained by AI agents only: small modules, strong types, automated tests.
- Typing must never wait on the server.
- French AZERTY keyboard: match shortcuts by character, never by key code.
- Database tests use only the `bambootable-test-*` containers (`scripts/test-db.sh`). Never the dev services on :3306.
- The user may have their own BambooTable running: stop only instances you started, by PID.
- After any Rust change run `scripts/build-core.sh` before `swift test`.
- Commit after each task, ending the message with `Co-Authored-By: Claude Sonnet 5.6 <noreply@anthropic.com>`.
- Paths below: `Kit/` = `app/Sources/BambooKit/`, `UI/` = `app/Sources/BambooTable/`, `KitTests/` = `app/Tests/BambooKitTests/`.
- "Run the tests" means `cd app && swift test`; expected: all pass. A new test must first fail (missing symbol or assertion).

## Review Focus

1. The workspace file is unreadable or from a newer app: bookmarks must not be wiped (Task 3).
2. A finished word such as `FROM` followed by Enter must give a new line, not accept a suggestion (Task 6).
3. A copied value containing backticks, pipes or line breaks must not break the chat block (Task 1).
4. A bookmark added after text ending in a `--` comment must stay a separate, runnable statement (Task 4).
5. The database is switched while column names are still loading: the old names must be dropped (Task 7).

---

### Task 1: Copy formats

**Files:** Create `Kit/CopyFormats.swift`, `KitTests/CopyFormatTests.swift`.

**Interfaces — Produces:**
- `public enum CopyFormat { case tsv, chat, json, csv }`
- `public func copyText(_ format: CopyFormat, columns: [ResultColumn], rows: [[Cell]]) -> (text: String, incomplete: Bool)`

- [ ] **Step 1: Tests**

```swift
private func col(_ name: String, _ type: String = "var_string") -> ResultColumn {
    ResultColumn(name: name, typeName: type, source: nil)
}
private func t(_ value: String, cut: Bool = false) -> Cell { .text(value: value, truncated: cut) }
private let columns = [col("id", "long"), col("email"), col("deleted_at")]
private let rows: [[Cell]] = [[t("42"), t("ana@example.com"), .null], [t("43"), t(""), t("2026-12-01")]]

@Test func chatIsAFencedPaddedTable() {
    #expect(copyText(.chat, columns: columns, rows: rows).text == """
    ```
    | id | email           | deleted_at |
    |----|-----------------|------------|
    | 42 | ana@example.com | NULL       |
    | 43 |                 | 2026-12-01 |
    ```
    """)
}

@Test func chatSurvivesAwkwardValues() {
    let text = copyText(.chat, columns: [col("a")], rows: [[t("x|y\nz ``` w")]]).text
    #expect(text.hasPrefix("````\n") && text.hasSuffix("\n````"))
    #expect(text.contains(#"x\|y\nz ``` w"#))
}

@Test func jsonKeepsDigitsNullsAndRepeatedNames() {
    let text = copyText(.json, columns: [col("id", "longlong"), col("id"), col("n", "newdecimal"), col("z", "long")],
                        rows: [[t("9007199254740993"), .null, t("1.50"), t("007")]]).text
    #expect(text == """
    [
      {"id": 9007199254740993, "id_2": null, "n": 1.50, "z": "007"}
    ]
    """)
}

@Test func csvTellsNullFromEmpty() {
    let text = copyText(.csv, columns: [col("a"), col("b"), col("c")],
                        rows: [[.null, t(""), t("say \"hi\", ok\nbye")]]).text
    #expect(text == "a,b,c\n,\"\",\"say \"\"hi\"\", ok\nbye\"")
}

@Test func binaryAndCutValuesAreFlagged() {
    let blob = copyText(.csv, columns: [col("b", "blob")], rows: [[.binary(bytes: 3)]])
    #expect(blob.text == "b\n\"<binary, 3 bytes>\"" && blob.incomplete)
    #expect(copyText(.json, columns: [col("b")], rows: [[.binary(bytes: 3)]]).text.contains(#""b": null"#))
    #expect(copyText(.chat, columns: [col("a")], rows: [[t("x", cut: true)]]).incomplete)
    #expect(!copyText(.chat, columns: columns, rows: rows).incomplete)
}
```

- [ ] **Step 2:** Run the tests; they fail.
- [ ] **Step 3:** Implement `copyText`. `.tsv` returns the existing `tsv(rows)`, unchanged. JSON numeric type names: `tiny, short, int24, long, longlong, float, double, decimal, newdecimal, year`; a value is written bare only if it is a valid JSON number, and is never parsed into a `Double`. JSON strings are escaped with `JSONEncoder`. The chat fence is one backtick longer than the longest run in the content, at least three.
- [ ] **Step 4:** Run the tests; they pass.
- [ ] **Step 5:** Commit `feat: copy formats for chat, JSON and CSV`.

### Task 2: Copy commands in the grid

**Files:** Modify `UI/MariaDB/DataGrid.swift`, the places that build `DataGrid` (`UI/MariaDB/EditableGrid.swift`, `ContentView.swift`); test `app/Tests/BambooTableTests/GridEditingTests.swift`.

**Interfaces — Consumes:** `copyText`. **Produces:** `GridCoordinator.copySelection(_ format: CopyFormat = .tsv, to pasteboard: NSPasteboard = .general)`; `DataGrid.notify: (@MainActor (String) -> Void)?`.

- [ ] **Step 1: Tests**, built the way that file builds a grid, with a pasteboard from `NSPasteboard.withUniqueName()`: `copyForChatPutsNamedRowsOnThePasteboard` (select row 0, `.chat`, string starts with a fence and contains the column names); `copyingACutValueSaysSo` (`notify` receives `"Some copied values are incomplete: long text is cut off and binary data is left out."`); `copyWithOnlyDraftRowsLeavesThePasteboardAlone`.
- [ ] **Step 2:** Run the tests; they fail.
- [ ] **Step 3:** Right-click menu after "Copy rows": "Copy for chat" (shows ⇧⌘C), "Copy as JSON", "Copy as CSV", each acting on `actionRows` as "Copy rows" does. `GridTableView.performKeyEquivalent` handles ⇧⌘C only while it is first responder. `notify` sets `session.errorMessage`.
- [ ] **Step 4:** Run the tests; they pass.
- [ ] **Step 5:** Commit `feat: copy rows for chat, as JSON or CSV`.

### Task 3: Query library and history

**Files:** Create `Kit/QueryLibrary.swift`, `KitTests/QueryLibraryTests.swift`. Modify `core/src/mariadb/statements.rs`, `Kit/AppModel.swift`, `Kit/TabSession.swift`.

**Interfaces — Produces:**
- Rust, exported: `sets_password(sql: String) -> bool` (Swift `setsPassword(sql:)`).
- `public struct Bookmark: Identifiable, Codable, Equatable, Sendable { id: UUID; var name: String; let sql: String }`
- `public struct SavedQueries: Codable, Equatable, Sendable { var bookmarks: [Bookmark]; var history: [String] }`
- `public struct QueryLibrary: Codable, Equatable, Sendable` with `subscript(connection: UUID) -> SavedQueries`, `mutating record(_:connection:)`, `bookmark(_:name:connection:)`, `rename(_:to:connection:)`, `removeBookmark(_:connection:)`, `remove(connection:)`
- `AppModel.library: QueryLibrary` (read only) and `AppModel.editLibrary((inout QueryLibrary) -> Void)`, which saves.
- `TabSession.onRun: ((String) -> Void)?`

- [ ] **Step 1: Rust test** in `statements.rs`:

```rust
#[test]
fn finds_password_statements() {
    for sql in [
        "CREATE USER a IDENTIFIED BY 'x'", "GRANT SELECT ON *.* TO a IDENTIFIED BY 'x'",
        "SET PASSWORD = 'x'", "ALTER USER a IDENTIFIED VIA mysql_native_password USING 'h'",
        "CHANGE MASTER TO MASTER_PASSWORD='x'", "SELECT PASSWORD('x')",
        "UPDATE users SET `password_hash` = 'x'", "/*! SET PASSWORD = 'x' */",
    ] {
        assert!(sets_password(sql.into()), "{sql}");
    }
    for sql in ["SELECT password FROM users", "SELECT 'identified by'", "DELETE FROM t -- password"] {
        assert!(!sets_password(sql.into()), "{sql}");
    }
}
```

Rule: a statement that `classify` calls a write and has a word or backticked name containing `PASSWORD`, or the word `IDENTIFIED`; or any statement where the word `PASSWORD` is followed by `(`. Executable comments are searched as text. Over-skipping is fine.

- [ ] **Step 2: Swift tests**

```swift
@Test func historyIsNewestFirstWithoutRepeatsAndCappedAt100() {
    var library = QueryLibrary()
    let id = UUID()
    for n in 1...101 { library.record("SELECT \(n)", connection: id) }
    library.record("SELECT 50", connection: id)
    #expect(library[connection: id].history.count == 100)
    #expect(library[connection: id].history.prefix(2) == ["SELECT 50", "SELECT 101"])
    #expect(library[connection: UUID()].history.isEmpty)
}

@Test func passwordStatementsAreNotRecorded() {
    var library = QueryLibrary()
    let id = UUID()
    library.record("CREATE USER a IDENTIFIED BY 'x'", connection: id)
    #expect(library[connection: id].history.isEmpty)
}
```

With `makeModel`-style helpers: `libraryIsSavedAndReloaded` (second `AppModel` on the same store sees the bookmark); `deletingAConnectionOrGroupForgetsItsQueries`; `corruptLibraryIsSetAsideAndReported` (`notice` set, a `.corrupt-` file exists); `newerLibraryIsNotOverwritten`; `unreadableWorkspaceKeepsTheLibrary` (write `{oops` as workspace, make a change, library file is byte-identical). In `QueryRunTests`: `onRun` gets each statement sent, including a failing one, and nothing while a confirmation is waiting.

- [ ] **Step 3:** Run `scripts/test-db.sh test` for Rust and the Swift tests; the new ones fail.
- [ ] **Step 4:** Implement. File: `store.url.deletingPathExtension().appendingPathExtension("queries.json")`, with `version: 1`, loaded and set aside the way `WorkspaceStore` does it. `AppModel.mutate` removes queries only for connection ids present before the change and gone after it, never by comparing with the whole workspace. `AppModel.session(for:)` sets `onRun` to record under the connection. `TabSession.execute` calls `onRun` once, before sending the statement.
- [ ] **Step 5:** Run all tests; they pass. Commit `feat: bookmarks and query history per connection`.

### Task 4: Tables | Saved column

**Files:** Create `Kit/EditorInsertion.swift`, `UI/MariaDB/SavedList.swift`, `KitTests/SavedQueriesUITests.swift`. Modify `Kit/TabSession.swift`, `UI/MariaDB/{TableList,QueryView,SQLEditor,MariaTabView}.swift`, `UI/Components.swift`.

**Interfaces — Consumes:** Task 3. **Produces:**
- `public enum SidebarList { case tables, saved }`, `TabSession.sidebar`, `TabSession.insertion: String?`
- `public func appendedQuery(_ sql: String, to text: String) -> (addition: String, selection: NSRange)` (selection is in the resulting text, UTF-16)

- [ ] **Step 1: Tests**

```swift
@Test func appendedQueryStaysItsOwnStatement() {
    #expect(appendedQuery("SELECT 2", to: "").addition == "SELECT 2")
    #expect(appendedQuery("SELECT 2", to: "SELECT 1;").addition == "\n\nSELECT 2")
    for text in ["SELECT 1", "SELECT 1 -- note", "SELECT '🎋'"] {
        let (addition, selection) = appendedQuery("SELECT 2", to: text)
        let whole = text + addition
        #expect(splitStatements(sql: whole).map(\.text).last == "SELECT 2")
        #expect((whole as NSString).substring(with: selection) == "SELECT 2")
    }
}

@Test @MainActor func openingQueryShowsSaved() async {
    let session = await connectedSession(FakeMaria())
    #expect(session.sidebar == .tables)
    session.mode = .query
    #expect(session.sidebar == .saved)
    session.sidebar = .tables
    session.mode = .structure
    #expect(session.sidebar == .tables)
}
```

- [ ] **Step 2:** Run the tests; they fail.
- [ ] **Step 3:** Implement the two functions and properties (`sidebar` follows `mode` in its `didSet`). When the text does not end in `;`, the addition starts with `\n;\n\n` so a trailing comment cannot swallow the separator.
- [ ] **Step 4:** UI. Database picker stays on top; below it a two-segment "Tables | Saved" control styled like `BambooSegmented`. `SavedList`: filter field (matches name and SQL), BOOKMARKS, HISTORY; history rows are one monospaced line. Click sets `session.insertion`; bookmarks have "Rename" and "Delete" in a right-click menu. `SQLEditor` applies `insertion` with `insertText(_:replacementRange:)` at the end (so ⌘Z undoes it), selects it, takes focus and clears the request. "☆ Bookmark" button and ⌘D next to Run save the selection, or else the statement at the cursor, after an alert asking for a name; an empty name does nothing.
- [ ] **Step 5:** Run the tests; they pass. Commit `feat: saved queries column in the query view`.

### Task 5: Column names and tokens from the core

**Files:** Modify `core/src/mariadb/{schema,statements}.rs`, `Kit/MariaService.swift`, `KitTests/FakeMaria.swift`; test `core/tests/schema.rs`.

**Interfaces — Produces:**
- `MariaSession::columns(database: String) -> Result<Vec<TableColumns>, CoreError>`, `TableColumns { table: String, columns: Vec<String> }`, ordered by table then position; `MariaService.columns(_ database: String) async throws -> [TableColumns]`
- Exported `sql_tokens(sql: String) -> Vec<SqlToken>` with `SqlToken { kind: TokenKind, start: u32, end: u32, terminated: bool }` in UTF-16 units; `TokenKind` is the existing `Kind`, renamed and exported.

- [ ] **Step 1: Tests.** In `schema.rs` (ignored, like its neighbours): `columns_of_every_table_and_view` asserts the fixture's `big_orders` → `["id"]`, `orders` → `["id","customer","note","total"]`, ``we`ird name`` → `["a"]`. In `statements.rs`: `tokens_count_in_utf16`: `sql_tokens("'🎋' x")` gives `(Quoted,0,4), (Space,4,5), (Word,5,6)`.
- [ ] **Step 2:** `scripts/test-db.sh test`; they fail.
- [ ] **Step 3:** Implement. One `information_schema.COLUMNS` query through `catalogue`. Count UTF-16 offsets incrementally, not from the start for each token. `FakeMaria.columns` returns `people: id, name`.
- [ ] **Step 4:** All tests pass, after `scripts/build-core.sh`. Commit `feat: column names and SQL tokens from the core`.

### Task 6: Completion rules

**Files:** Create `Kit/Completion.swift`, `Kit/SQLKeywords.swift`, `KitTests/CompletionTests.swift`.

**Interfaces — Consumes:** `sqlTokens`, `splitStatements`. **Produces:**
- `public struct SQLSchema: Equatable, Sendable { var tables: [String]; var columns: [String: [String]] }`
- `public struct CompletionItem: Equatable, Sendable { enum Kind { case column, table, keyword }; label: String; insert: String; kind: Kind }`
- `public struct Completion: Equatable, Sendable { range: NSRange; items: [CompletionItem] }`
- `public func completion(sql: String, cursor: Int, schema: SQLSchema, forced: Bool = false) -> Completion?`
- `public let sqlKeywords: Set<String>` (uppercase; MariaDB's common statement, clause and function words)

- [ ] **Step 1: Tests**

```swift
private let schema = SQLSchema(
    tables: ["customers", "customer_notes", "orders", "odd name", "order"],
    columns: ["customers": ["id", "email"], "orders": ["id", "customer_id", "total"]])

/// `|` marks the cursor.
private func offer(_ marked: String, forced: Bool = false) -> [String] {
    let cursor = (marked as NSString).range(of: "|").location
    let sql = marked.replacingOccurrences(of: "|", with: "")
    return completion(sql: sql, cursor: cursor, schema: schema, forced: forced)?.items.map(\.label) ?? []
}

@Test func needsTwoLettersUnlessAskedFor() {
    #expect(offer("SELECT * FROM c|").isEmpty)
    #expect(offer("SELECT * FROM cust|") == ["customer_notes", "customers"])
    #expect(offer("SELECT * FROM c|", forced: true).contains("customers"))
}
@Test func columnsOfMentionedTablesAndAliases() {
    #expect(offer("SELECT em| FROM customers") == ["email"])
    #expect(offer("SELECT c.| FROM customers c") == ["id", "email"])
    #expect(offer("SELECT * FROM customers AS c JOIN orders o ON o.cu|") == ["customer_id"])
    #expect(offer("SELECT orders.to| FROM orders") == ["total"])
    #expect(!offer("SELECT to| FROM customers; SELECT 1 FROM orders").contains("total"))
}
@Test func quietInStringsAndComments() {
    for sql in ["SELECT 'cu|", "SELECT 'cu|'", "-- cu|", "/* cu| */", "SELECT \"cu|"] {
        #expect(offer(sql, forced: true).isEmpty, "\(sql)")
    }
}
@Test func finishedWordIsNotOffered() {
    #expect(offer("SELECT * FROM|").isEmpty)
    #expect(offer("SELECT * FROM customer_notes|").isEmpty)
}
@Test func insertsBackticksWhereNeededAndFollowsTypedCase() {
    func inserted(_ sql: String) -> [String] {
        completion(sql: sql, cursor: (sql as NSString).length, schema: schema)?.items.map(\.insert) ?? []
    }
    #expect(inserted("SELECT * FROM od") == ["`odd name`"])
    #expect(inserted("SELECT * FROM `od") == ["`odd name`"])
    #expect(inserted("SELECT * FROM orde").prefix(2) == ["`order`", "orders"])
    #expect(inserted("sel") == ["select"])
}
@Test func rangeCoversThePrefixInUTF16() {
    let sql = "SELECT '🎋', em FROM customers"
    let cursor = NSMaxRange((sql as NSString).range(of: "em"))
    #expect(completion(sql: sql, cursor: cursor, schema: schema)?.range == NSRange(location: cursor - 2, length: 2))
}
```

- [ ] **Step 2:** Run the tests; they fail.
- [ ] **Step 3:** Implement. Only the statement at the cursor counts. Tables are the names following `FROM`, `JOIN`, `UPDATE`, `INTO`, `DESCRIBE`, `TABLE` (and commas in a `FROM` list); an alias is the next word, after an optional `AS`, that is not a keyword. Names qualified by another database are ignored. Matching is a case-insensitive prefix. Order: columns, tables, keywords, each alphabetical, except after `x.`, where columns keep table order. Unless forced, return nil when what is typed already equals one of the matches, so that Enter after `FROM` gives a new line even though `FROM_DAYS` also matches. A name needs backticks when it is a keyword or has other characters than letters, digits, `_`, `$` and non-ASCII.
- [ ] **Step 4:** Run the tests; they pass. Commit `feat: SQL completion rules`.

### Task 7: Completion popup, name loading and colouring

**Files:** Create `UI/MariaDB/CompletionPopup.swift`, `Kit/Highlighting.swift`, `KitTests/SchemaNamesTests.swift`. Modify `Kit/TabSession.swift`, `Kit/Theme.swift`, `UI/MariaDB/{SQLEditor,QueryView}.swift`, `KitTests/ThemeTests.swift`, `KitTests/FakeMaria.swift`.

**Interfaces — Consumes:** Tasks 5 and 6. **Produces:**
- `TabSession.schema: SQLSchema`, `TabSession.namesLoaded() async`
- `public enum SyntaxStyle { case keyword, string, number, comment }`, `public func highlights(_ sql: String) -> [(range: NSRange, style: SyntaxStyle)]`, `Theme.color(_ style: SyntaxStyle) -> RGB`

- [ ] **Step 1: Tests.** `SchemaNamesTests`: after connect and `namesLoaded()`, `schema.tables == ["people"]` and `schema.columns["people"] == ["id","name"]`; a run of `CREATE TABLE x (a INT)` loads tables and columns again, a `SELECT` does not; a failed column load leaves `errorMessage` nil and `schema.tables` intact; `namesOfTheLeftDatabaseAreDropped` (give `FakeMaria` a gate holding `columns`, switch database while held, release: `schema.columns` holds only the new database's). `highlights("SELECT 'é', 12 -- x")` gives keyword, string, number, comment with their UTF-16 ranges. `ThemeTests`: each style has contrast ≥ 4.5 on `field`, dark and light.
- [ ] **Step 2:** Run the tests; they fail.
- [ ] **Step 3:** Implement. Columns load in an unstructured `Task` after tables, so `ready` and database selection do not wait; results are dropped if `database` changed; `ConnectionLost` goes through `fail`, other errors are ignored. Schema statements are those starting `CREATE`, `ALTER`, `DROP`, `RENAME`, and reload only after success. Colours: keyword = `accent`; string `#E0A63A`, number `#5AA9E6`, comment = `dim`, each passed through `legible(on: field)`. Words in `sqlKeywords` are keywords; words starting with a digit are numbers; backticked names stay plain.
- [ ] **Step 4:** Editor. Colour the `textStorage` (foreground only) after each change and theme switch, so undo is unaffected. The popup is a borderless non-activating child panel under the cursor, at most 8 rows, label left and kind right; the editor keeps focus. It opens or refreshes on typing only, never while `hasMarkedText()` (AZERTY dead keys). While open: ↑↓ move, Tab/Enter accept via `insertText(_:replacementRange:)`, Esc closes; clicking a row accepts. ⌘I (in the text view's `performKeyEquivalent`) calls `completion(..., forced: true)`. It closes on cursor movement by click or arrows, on focus loss, scroll, ⌘↩ and tab or view change. Closed, every key behaves as before.
- [ ] **Step 5:** Run the tests; they pass. Commit `feat: completion popup and SQL colouring`.

### Task 8: Tables in ⌘K and the check in the real app

**Files:** Modify `Kit/QuickJump.swift`, `UI/QuickJumpView.swift`; test `KitTests/QuickJumpTests.swift`.

**Interfaces — Produces:** `JumpTarget.table(String)`; `jumpItems(_:query:tables:database:)` with `tables: [String] = []`, `database: String = ""` (the subtitle).

- [ ] **Step 1: Tests:** with tables `["customers","orders"]`, query `"cus"` lists `customers` first even when a tab is also named `cus…`; an empty query lists groups and tabs first, then all tables; with no tables the result equals today's.
- [ ] **Step 2:** Run the tests; they fail.
- [ ] **Step 3:** Implement. `QuickJumpView` passes the tables of the active tab's session only when it is `.ready`; choosing one sets `mode = .content`, then `await select(table:)`. `Workspace.jump` ignores `.table`. Placeholder: "Jump to a group, tab or table…". The list becomes a `LazyVStack` (databases can have thousands of tables).
- [ ] **Step 4:** Run `scripts/test-db.sh test` and `BAMBOO_LIVE_DB=1 swift test`; all pass.
- [ ] **Step 5:** Commit `feat: tables in quick jump`.
- [ ] **Step 6:** Bundle with `scripts/bundle-app.sh` and run with `BAMBOO_WORKSPACE` pointing at a temporary file and a connection to port 33306. In dark and light, check and screenshot: the Saved column, the popup, colouring, ⌘K with tables; paste a "Copy for chat" result; try ⌘D, ⌘I, ⇧⌘C and Esc. Report anything that differs from the spec, then run `scripts/test-db.sh down`.
