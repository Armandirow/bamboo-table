# BambooTable Shell Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** A runnable BambooTable app with groups, tabs, group theming, saved connections and a working Swift to Rust bridge. No database queries yet.

**Architecture:** A Rust crate (`core/`) is built into an XCFramework with UniFFI bindings and consumed by a Swift package (`app/`). `BambooKit` holds all state and logic with tests; the `BambooTable` target holds only views.

**Tech Stack:** Rust stable, tokio, UniFFI; Swift 6.4, SwiftUI, Swift Testing, Swift Package Manager (no Xcode project).

**Spec:** `docs/superpowers/specs/2026-12-22-bambootable-design.md`

## Global Constraints

- App name: `BambooTable`. Bundle id: `dev.bambootable.app`.
- macOS 26 or later, Apple silicon only (`aarch64-apple-darwin`), not sandboxed.
- Secrets are stored in the macOS Keychain, never in config files.
- Small modules, strong types, automated tests.
- Engine badges: `MDB`, `CH`, `RDS`, `ES`. No connection type or safety text on group cards.
- Light and dark modes.
- App icon and bamboo motifs are NOT in this plan: they need mockup approval first.
- Commit messages end with `Co-Authored-By: Claude Sonnet 5.6 <noreply@anthropic.com>`.

## Review Focus

1. Workspace file corrupt, or written by a newer version: the app starts, says so, and never overwrites the file's content (Task 4).
2. Closing the last tab of a group, or deleting the active group: selection moves somewhere sensible or empty (Task 3).
3. Very light or very dark group colour: text on it stays readable (Task 5).
4. Deleting a connection or group with open tabs: asks first; tabs and Keychain entries go (Tasks 5, 7).
5. Testing an unresolvable host, a silent host, or an out-of-range port: ends within the timeout with a message, UI stays responsive (Tasks 1, 7).

## Files

```
core/Cargo.toml, core/src/lib.rs, core/src/endpoint.rs, core/src/bin/uniffi-bindgen.rs
scripts/build-core.sh, scripts/bundle-app.sh
app/Package.swift
app/Sources/BambooCore/            generated bindings (git-ignored)
app/Sources/BambooKit/{Models,Workspace,WorkspaceStore,SecretStore,AppModel,Theme,QuickJump}.swift
app/Sources/BambooTable/{BambooTableApp,MainView,SidebarView,GroupCard,EngineBadge,GroupBanner,TabView,GroupSettingsSheet,ConnectionSheet,QuickJumpView}.swift
app/Tests/BambooKitTests/
```

---

### Task 1: Rust core with endpoint check

**Files:** Create `core/Cargo.toml`, `core/src/lib.rs`, `core/src/endpoint.rs`; modify `.gitignore`.

**Interfaces:** Produces
- `core_version() -> String`
- `async fn check_endpoint(host: String, port: u16, timeout_ms: u64) -> Result<u64, CoreError>` (returns latency in ms)
- `enum CoreError { Unreachable { message: String }, Timeout, InvalidInput { message: String } }`

- [ ] **Step 1: Install Rust** (ask the user before installing): `brew install rustup && rustup default stable`, add `/opt/homebrew/opt/rustup/bin` to `PATH`. Verify with `cargo --version`.
- [ ] **Step 2: Create the crate** `bamboo-core` with `crate-type = ["lib", "staticlib", "cdylib"]`. `cargo add tokio --features net,time,rt-multi-thread,macros`, `cargo add uniffi --features tokio`, `cargo add thiserror`. Add `core/target/` to `.gitignore`. Commit `Cargo.lock`.
- [ ] **Step 3: Write failing tests** in `endpoint.rs`:

```rust
#[tokio::test]
async fn reachable_port_returns_latency() {
    let l = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
    let port = l.local_addr().unwrap().port();
    assert!(check_endpoint("127.0.0.1".into(), port, 1000).await.is_ok());
}
#[tokio::test]
async fn closed_port_is_unreachable() {
    let port = {
        std::net::TcpListener::bind("127.0.0.1:0").unwrap().local_addr().unwrap().port()
    };
    assert!(matches!(check_endpoint("127.0.0.1".into(), port, 1000).await, Err(CoreError::Unreachable { .. })));
}
#[tokio::test]
async fn unresolvable_host_is_unreachable() {
    assert!(matches!(check_endpoint("no-such-host.invalid".into(), 3306, 2000).await, Err(CoreError::Unreachable { .. })));
}
#[tokio::test]
async fn empty_host_and_port_zero_are_invalid() {
    for (h, p) in [("", 3306), ("   ", 3306), ("localhost", 0)] {
        assert!(matches!(check_endpoint(h.into(), p, 100).await, Err(CoreError::InvalidInput { .. })));
    }
}
#[tokio::test]
async fn silent_host_times_out_promptly() {
    let start = std::time::Instant::now();
    let r = check_endpoint("10.255.255.1".into(), 3306, 200).await;
    assert!(matches!(r, Err(CoreError::Timeout | CoreError::Unreachable { .. })));
    assert!(start.elapsed() < std::time::Duration::from_secs(2));
}
```

- [ ] **Step 4:** `cd core && cargo test` — FAIL, `check_endpoint` not found.
- [ ] **Step 5: Implement** with `tokio::time::timeout` around `TcpStream::connect((host, port))`. In `lib.rs`: `uniffi::setup_scaffolding!()`, export both functions (`async_runtime = "tokio"`), derive `uniffi::Error` on `CoreError`.
- [ ] **Step 6:** `cargo test` — 5 pass. `cargo clippy -- -D warnings` — clean.
- [ ] **Step 7: Commit** `feat(core): add endpoint check`

### Task 2: Swift bridge

**Files:** Create `core/src/bin/uniffi-bindgen.rs`, `scripts/build-core.sh`, `app/Package.swift`, `app/Tests/BambooKitTests/BridgeTests.swift`, empty placeholder `app/Sources/BambooKit/Models.swift`.

**Interfaces:**
- Consumes: Task 1 exports.
- Produces: Swift module `BambooCore` with `coreVersion() -> String` and `checkEndpoint(host:port:timeoutMs:) async throws -> UInt64`; package targets `BambooCore`, `BambooKit` (depends on `BambooCore`), `BambooKitTests`.

- [ ] **Step 1: Write the failing test**

```swift
import Testing
import BambooCore

@Test func rustCoreAnswers() { #expect(!coreVersion().isEmpty) }
@Test func asyncErrorsCrossTheBridge() async {
    await #expect(throws: CoreError.self) {
        _ = try await checkEndpoint(host: "", port: 3306, timeoutMs: 100)
    }
}
```

- [ ] **Step 2: Add the bindgen binary** (`uniffi::uniffi_bindgen_main()`, uniffi feature `cli`).
- [ ] **Step 3: Write `scripts/build-core.sh`** (`set -euo pipefail`): release build for `aarch64-apple-darwin`; generate Swift bindings from the built library (check `uniffi-bindgen generate --help` for the flags of the installed version); copy the `.swift` to `app/Sources/BambooCore/`; put the header and the modulemap, renamed `module.modulemap`, in a headers folder; `xcodebuild -create-xcframework` into `app/Frameworks/BambooCoreFFI.xcframework` (delete the old one first).
- [ ] **Step 4: Write `Package.swift`:** tools version 6.2, `.macOS(.v26)`, `binaryTarget` for the XCFramework, targets as above; `BambooCore` uses `.swiftLanguageMode(.v5)` because it is generated code. Git-ignore `app/Frameworks/`, `app/Sources/BambooCore/`, `app/.build/`, `build/`.
- [ ] **Step 5:** `scripts/build-core.sh && swift test --package-path app` — 2 tests pass.
- [ ] **Step 6: Commit** `feat: bridge Rust core to Swift`

### Task 3: Workspace model

**Files:** `app/Sources/BambooKit/Models.swift`, `Workspace.swift`; test `WorkspaceTests.swift`.

**Interfaces:** Produces (all `Codable, Equatable, Sendable`; ids are `UUID`)

```swift
enum Engine: String, CaseIterable { case mariadb, clickhouse, redis, elasticsearch
    var badge: String; func defaultPort(tls: Bool) -> Int }
struct ConnectionGroup: Identifiable { let id; var name: String; var colorHex: String
    var showsBanner: Bool; var confirmsWrites: Bool; var isCollapsed: Bool }
struct SSHTunnel { var host: String; var user: String?; var port: Int? }   // host may be a ~/.ssh/config alias
struct Connection: Identifiable { let id; var groupID; var name: String; var engine: Engine
    var host: String; var port: Int; var user: String?; var database: String?
    var usesTLS: Bool; var tunnel: SSHTunnel? }
struct WorkspaceTab: Identifiable { let id; let connectionID; var title: String; var text: String }
struct Workspace { static let currentVersion = 1; var version: Int
    private(set) var groups: [ConnectionGroup]; private(set) var connections: [Connection]
    private(set) var tabs: [WorkspaceTab]; private(set) var activeTabID: UUID?
    var activeTab: WorkspaceTab?; var activeGroup: ConnectionGroup?
    func connection(_ id) -> Connection?; func tabs(in groupID) -> [WorkspaceTab]
    mutating func addGroup(name: String, colorHex: String) -> UUID
    mutating func updateGroup(_: ConnectionGroup); mutating func deleteGroup(_ id); mutating func toggleCollapsed(_ id)
    mutating func saveConnection(_: Connection)            // insert or replace; ignored if group unknown
    mutating func deleteConnection(_ id)
    mutating func openTab(connectionID) -> UUID?           // title = connection name; becomes active
    mutating func selectTab(_ id)                          // also expands its group
    mutating func closeTab(_ id); mutating func setText(_: String, tab id) }
```

New groups default to banner off, confirm writes off, expanded. Default ports: MariaDB 3306, ClickHouse 8123 (TLS 8443), Redis 6379, Elasticsearch 9200.

Closing the active tab selects the next tab in the same group, else the previous one there, else the first tab of any group, else nil. Deleting a group or connection removes its tabs and applies the same fallback. A tab's group is derived from its connection, so moving a connection moves its tabs.

- [ ] **Step 1: Write failing tests**, one per rule. Each builds a `Workspace` with groups Local and Prod:
  - `openTabActivatesAndExpandsGroup`: `activeGroup?.id == prod` and `isCollapsed == false`.
  - `closingActiveSelectsNextThenPreviousInGroup`: tabs a, b, c in Local; close b → c; close c → a.
  - `closingLastTabOfGroupFallsBackToOtherGroup`; `closingOnlyTabLeavesNil`.
  - `closingInactiveTabKeepsSelection`.
  - `deletingActiveGroupRemovesConnectionsAndTabs`: nothing references the group; active is a Local tab.
  - `movingConnectionMovesItsTabs`: `tabs(in: prod)` contains the tab after `saveConnection` with new `groupID`.
  - `openTabForUnknownConnectionReturnsNil`.
  - `defaultPorts`: the five values above.
  - `codableRoundTrip`: encode then decode equals the original.
- [ ] **Step 2:** `swift test --package-path app` — FAIL, types not found.
- [ ] **Step 3: Implement** to the interface.
- [ ] **Step 4:** tests pass.
- [ ] **Step 5: Commit** `feat: add workspace model`

### Task 4: Persistence and secrets

**Files:** `WorkspaceStore.swift`, `SecretStore.swift`; test `StorageTests.swift`.

**Interfaces:**
- Consumes: `Workspace`.
- Produces:

```swift
enum LoadOutcome { case loaded(Workspace), empty, recovered(Workspace, backup: URL), newerVersion(Int) }
struct WorkspaceStore { init(url: URL); static var defaultURL: URL   // Application Support/BambooTable/workspace.json
    func load() throws -> LoadOutcome; func save(_: Workspace) throws }
protocol SecretStore: Sendable { func secret(for id: UUID) throws -> String?; func setSecret(_: String?, for id: UUID) throws }
struct KeychainSecretStore: SecretStore { init(service: String = "dev.bambootable.app") }
final class InMemorySecretStore: SecretStore
```

A corrupt file is moved to `workspace.json.corrupt-<timestamp>` and `.recovered` returns an empty workspace. A version above `currentVersion` returns `.newerVersion` and the file is not touched. Saves are atomic.

- [ ] **Step 1: Write failing tests** in a temporary directory: `missingFileIsEmpty`; `savedWorkspaceLoadsBack`; `corruptFileIsBackedUpNotLost` (write `{oops`; outcome `.recovered`; backup contains `{oops`); `newerVersionIsLeftUntouched` (file with `"version": 99`; outcome `.newerVersion(99)`; bytes unchanged); `savedFileContainsNoSecret` (set secret `s3cr3t` in the store, save, file text lacks it); `secretCanBeSetAndRemoved` (in-memory).
- [ ] **Step 2:** run — FAIL.
- [ ] **Step 3: Implement.** Keychain uses `kSecClassGenericPassword`, account = id string; `nil` deletes; a missing item returns nil, not an error.
- [ ] **Step 4:** tests pass.
- [ ] **Step 5: Commit** `feat: persist workspace and secrets`

### Task 5: App model and theme

**Files:** `AppModel.swift`, `Theme.swift`; test `AppModelTests.swift`, `ThemeTests.swift`.

**Interfaces:**
- Consumes: Tasks 3, 4.
- Produces:

```swift
@MainActor @Observable final class AppModel {
    init(store: WorkspaceStore, secrets: SecretStore)
    private(set) var workspace: Workspace; var notice: String?
    func mutate(_ change: (inout Workspace) -> Void)     // applies, then saves
    func save(_ connection: Connection, password: String?) // nil = unchanged, "" = remove
    func deleteConnection(_ id: UUID); func deleteGroup(_ id: UUID)  // also removes secrets
    func openTabCount(group: UUID) -> Int; func openTabCount(connection: UUID) -> Int
    func flush() }
struct RGB { let r, g, b: Double; init?(hex: String)
    var relativeLuminance: Double; func contrast(with: RGB) -> Double
    var readableText: RGB }                               // black or white, higher contrast
enum Palette { static let groupColors: [String] }         // ["#6FB35A","#E5534B","#E0A63A","#5AA9E6","#B48AE8","#E87FB0"]
```

`notice` is set for `.recovered`, `.newerVersion` and failed saves. After `.newerVersion` the model never saves. Text edits may be saved with a delay of at most 1 s; `flush()` writes immediately.

- [ ] **Step 1: Write failing tests:** `mutationPersists`; `deletingGroupRemovesSecrets`; `emptyPasswordRemovesSecretNilKeepsIt`; `newerVersionFileIsNeverOverwritten` (mutate, flush, bytes unchanged, `notice != nil`); `flushWritesPendingText`; `readableTextOnExtremes` (`#FFFFF0` → black, `#101020` → white); `readableTextMeetsContrast` (every palette colour plus `#808080` gives ≥ 4.5); `badHexReturnsNil` (`""`, `"#12"`, `"zzzzzz"`).
- [ ] **Step 2:** run — FAIL.
- [ ] **Step 3: Implement** (WCAG relative luminance).
- [ ] **Step 4:** tests pass.
- [ ] **Step 5: Commit** `feat: add app model and theme`

### Task 6: Window, sidebar and tabs

**Files:** `BambooTableApp.swift`, `MainView.swift`, `SidebarView.swift`, `GroupCard.swift`, `EngineBadge.swift`, `GroupBanner.swift`, `TabView.swift`, `scripts/bundle-app.sh`; add the executable target to `Package.swift`.

**Interfaces:**
- Consumes: `AppModel`, `RGB`, `Palette`.
- Produces: `GroupCard(group:)`, `EngineBadge(engine:)`, `TabContentView(tab:)`; `scripts/bundle-app.sh` producing `build/BambooTable.app`.

Layout, from the spec:
- Sidebar of group cards. Active group: card filled with its colour, text `readableText`. Others: outline at 40% opacity, header text in the group colour. Header shows chevron, name, tab count, and ＋ (menu of the group's connections, plus "New connection…").
- Window takes the active group's colour: 2 pt border, title area mixed at 26%, background at 7%. With no active tab, neutral.
- Banner: diagonal stripes in the group colour with the name uppercased, only if `showsBanner`.
- Badge colours: MDB `#4A90D9`, CH `#F2C94C`, RDS `#EF6F61`, ES `#B5D334`.
- One tab at a time. Its content for now is a monospaced `TextEditor` bound to the tab text, plus the connection name and engine.
- With no groups: an empty state with a "New group" button.
- `notice` shows as a dismissible alert. Quitting calls `flush()`.

- [ ] **Step 1: Write the views** to the layout above.
- [ ] **Step 2: Write `bundle-app.sh`:** runs `build-core.sh`, `swift build -c release`, assembles the `.app` with an `Info.plist` (name, bundle id, `LSMinimumSystemVersion` 26.0), ad-hoc `codesign`.
- [ ] **Step 3: Verify:** `scripts/bundle-app.sh && open build/BambooTable.app`. Add a temporary seed workspace file with two groups and three tabs, screenshot light and dark, and check each layout bullet. Restore any real workspace file afterwards.
- [ ] **Step 4: Commit** `feat: add themed window, sidebar and tabs`

### Task 7: Group settings and connection editor

**Files:** `GroupSettingsSheet.swift`, `ConnectionSheet.swift`; modify `GroupCard.swift`; add `ConnectionDraft` to `AppModel.swift`; test `ConnectionDraftTests.swift`.

**Interfaces:**
- Consumes: `AppModel.save`, `checkEndpoint`, `Engine.defaultPort`.
- Produces:

```swift
struct ConnectionDraft { init(groupID: UUID); init(_ existing: Connection)
    var name, host, port, user, database, tunnelHost, tunnelUser, tunnelPort: String
    var engine: Engine; var usesTLS: Bool; var usesTunnel: Bool; var groupID: UUID
    var errors: [String]; func connection() -> Connection?
    mutating func setEngine(_: Engine); mutating func setTLS(_: Bool) }  // update port only if it was the default
```

- [ ] **Step 1: Write failing tests:** `portMustBe1To65535` (`""`, `"0"`, `"70000"`, `"abc"` give `connection() == nil`); `nameAndHostRequired`; `tunnelHostRequiredWhenEnabled`; `engineChangeKeepsCustomPort`; `whitespaceIsTrimmed`; `editKeepsID`.
- [ ] **Step 2:** run — FAIL.
- [ ] **Step 3: Implement the draft**, then the sheets. Group sheet: name, palette plus colour picker, banner toggle, "confirm before write" toggle, delete. Connection sheet: draft fields, secure password field (labelled "API key or password" for Elasticsearch). Context menus on group header and tab rows for edit, delete, close. Deletes show a confirmation naming the number of open tabs.
- [ ] **Step 4: Test connection button:** calls `checkEndpoint` (5000 ms) and shows "Reachable (N ms)" or the error. It says "reachable", not "connected": it does not log in. Disabled while running; disabled with a tunnel, with the text "Tunnel testing arrives with MariaDB support".
- [ ] **Step 5:** tests pass; bundle and check by hand: create a group and connection, test against a closed port, delete a group with open tabs.
- [ ] **Step 6: Commit** `feat: add group and connection editing`

### Task 8: Quick jump and shortcuts

**Files:** `QuickJump.swift`, `QuickJumpView.swift`; modify `BambooTableApp.swift`; test `QuickJumpTests.swift`.

**Interfaces:**
- Consumes: `Workspace`.
- Produces: `enum JumpTarget: Equatable { case group(UUID), tab(UUID) }`; `struct JumpItem { let target: JumpTarget; let title: String; let subtitle: String }`; `func jumpItems(_ workspace: Workspace, query: String) -> [JumpItem]`.

Matching is case and diacritic insensitive: every query word must occur in title or subtitle (a tab's subtitle is its group name). Title prefix matches come first. Choosing a group selects its first tab, or expands it if it has none. Table names are added in the MariaDB plan.

- [ ] **Step 1: Write failing tests:** `emptyQueryListsEverything`; `wordsMatchAcrossTitleAndGroup` (`"prod ord"` finds only the Prod orders tab); `prefixMatchesFirst`; `accentsIgnored` (`"ecole"` finds `"École"`); `noMatchIsEmpty`.
- [ ] **Step 2:** run — FAIL.
- [ ] **Step 3: Implement** the function, the ⌘K overlay (arrows, Enter, Esc), and menu commands: ⌘T new tab on the active connection, ⌘W close tab (closes the window only when no tab is open), ⌘1–⌘9 jump to the nth group.
- [ ] **Step 4:** tests pass; bundle and try each shortcut.
- [ ] **Step 5: Commit** `feat: add quick jump and shortcuts`
