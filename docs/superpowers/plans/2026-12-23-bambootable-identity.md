# BambooTable Identity Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Give the app the approved bamboo identity without changing layout or behaviour.

**Architecture:** One `Theme` value in BambooKit holds every colour and is handed to views through the SwiftUI environment. Artwork is SVG text embedded in Swift and drawn by `NSImage`, so the app needs no resource bundle.

**Tech Stack:** Swift 6.4, SwiftUI, AppKit, Swift Testing, macOS 26+.

**Spec:** `docs/superpowers/specs/2026-12-23-bambootable-identity-design.md` (artwork in `specs/assets/`)

## Global Constraints

- Change of look only: layout, behaviour and shortcuts stay as they are. Existing workspace files still load.
- Light and dark follow the system.
- Dark: background `#101114`, sidebar `#16181C`, fields `#1C1F24`, text `#ECEEE9`, secondary `#83877F`.
- Light: background `#FBFAF6`, sidebar `#F2F0E9`, fields `#EFEDE5`, text `#1B1C19`, secondary `#85847C`.
- Sheet inputs: dark fill `#0C0D10` border `#4A515C`; light fill `#FFFFFF` border `#B9B4A4`.
- Shoot green `#B6F23C` is a group colour choice and the default for new groups. Text in group colours meets 4.5:1.
- No coloured border around the window. Edited cells stay amber.
- Not in this plan: SQL syntax colouring (shown in mockups; a new feature).

## Review Focus

- A custom group colour near white or black: accent text stays readable in both modes.
- A workspace file with an unreadable colour string: the group still shows, in grey.
- The system switches light/dark while running: grid, artwork and sheets follow.
- Smallest window with many tabs: the grove never covers or blocks a tab.
- Very long group or tab names: title bar and sidebar truncate.

---

### Task 1: Theme

**Files:** Modify `app/Sources/BambooKit/Theme.swift`, `app/Tests/BambooKitTests/ThemeTests.swift`; Create `app/Sources/BambooTable/Theming.swift` (replaces `Colors.swift`)

**Produces:** `Theme(dark: Bool, accentHex: String?)` with `RGB` fields `background, sidebar, field, line, text, dim, input, inputBorder, accent, onAccent`; `Palette.shoot = "#B6F23C"`, first in `Palette.groupColors`; `EnvironmentValues.theme`; `extension View { func themed(_ group: ConnectionGroup?) }` which reads `colorScheme` and sets `theme`, `tint` and `foregroundStyle`.

- [ ] Write failing tests: dark and light tokens equal the constants above; `accent` contrast ≥ 4.5 against `background`, `sidebar` and `field` for every group colour plus `#FFFFFF`, `#000000`, in both modes; `onAccent` ≥ 4.5 on `accent`; dark shoot accent is exactly `#B6F23C`; light shoot accent derives from `#3F7D22`; `accentHex: "nonsense"` gives a grey-based accent, `nil` gives shoot; `Palette.groupColors.first == Palette.shoot`.
- [ ] Run `swift test --package-path app --filter Theme`; expect compile failure on `Theme`.
- [ ] Implement. `accent` = base colour made `legible(on:)` the hardest surface (dark: `field`; light: `sidebar`); light mode maps shoot to `#3F7D22` first. Keep `Tint` and `selectedRow` until Task 3 removes their last users.
- [ ] Both `New group` buttons (`MainView`, `SidebarView`) use `Palette.shoot`.
- [ ] Tests pass; commit `feat: identity colours`.

### Task 2: Artwork and app icon

**Files:** Create `app/Sources/BambooTable/Artwork.swift`, `app/Tests/BambooTableTests/ArtworkTests.swift`, `scripts/make-icon.swift`, `app/AppIcon.icns`; Modify `scripts/bundle-app.sh`

**Produces:** `enum Artwork { static func mark(dark: Bool) -> NSImage; static func grove(_ color: RGB) -> NSImage; static func shoot(fill: RGB, cut: RGB) -> NSImage }`

- [ ] Write failing tests: each image renders into a bitmap with some opaque pixels; `grove` pixels have the given colour.
- [ ] Run `swift test --package-path app --filter Artwork`; expect compile failure.
- [ ] Implement from `specs/assets/{icon,icon-paper,grove,sprout}.svg`, with colours written as attributes (`CoreSVG` ignores `<style>` and `currentColor`).
- [ ] `make-icon.swift` draws `assets/icon.svg` at 824/1024 of the canvas into an iconset; `iconutil -c icns` gives `app/AppIcon.icns`. `bundle-app.sh` copies it to `Contents/Resources` and sets `CFBundleIconFile` = `AppIcon`.
- [ ] Tests pass; `scripts/bundle-app.sh` succeeds and `codesign --verify build/BambooTable.app` is silent. Commit `feat: bamboo artwork and app icon`.

### Task 3: Window shell

**Files:** Modify `MainView.swift`, `SidebarView.swift`, `GroupCard.swift`, `GroupBanner.swift`, `EngineBadge.swift`, `TabView.swift`, `QuickJumpView.swift`, `MariaDB/MariaTabView.swift` (failed state), `BambooTableApp.swift`, `Theme.swift`, `ThemeTests.swift`; Create `Components.swift`

**Consumes:** Task 1, Task 2. **Produces:** `BambooButtonStyle(.primary|.plain|.danger)` as `.buttonStyle(.bamboo)`, `.bambooPlain`, `.bambooDanger`; `EmptyArt(title:message:faded:actions:)`.

- [ ] Title bar: mark, "bamboo" + "table" (accent) heavy lowercase, then `group / tab` in `dim`; accent tint fading from the left (22%). Window border overlay removed.
- [ ] Sidebar: `sidebar` fill; grove bottom-left, 216×250, opacity .17 dark / .16 light, behind the scroll view, `allowsHitTesting(false)`.
- [ ] Groups: spaced capitals in the group's own accent, chevron, count, `+` menu (same actions and context menu). Selected tab: `field` fill, accent outline at 55%. Remove `Tint` and `selectedRow` with their tests.
- [ ] Badges: fixed width 30; MDB `#3F7FC4`, CH `#B88F10`, RDS `#C9483F`, ES `#8A5FC4`, text `readableText`.
- [ ] Banner: solid accent, spaced capitals.
- [ ] Welcome (when there are no connections and no open tab): shoot, "Plant your first connection", "MariaDB, ClickHouse, Redis or Elasticsearch", "New connection" which creates the "Local" group if none exists and opens the sheet. Not connected: faded shoot above the error and "Reconnect".
- [ ] Quick jump: `background` panel, `line` border, accent-tinted selection, engine badge not required.
- [ ] `BAMBOO_APPEARANCE=dark|light` forces `NSApp.appearance` (for screenshots).
- [ ] `swift test --package-path app` passes; commit `feat: bamboo window shell`.

### Task 4: Sheets

**Files:** Modify `ConnectionSheet.swift`, `GroupSettingsSheet.swift`, `MariaDB/ReviewSheet.swift`, `Components.swift`

**Produces:** `.bambooInput()` view modifier (input fill and border, accent border when focused); `FormRow(_ label: String) { content }`.

- [ ] Connection sheet: title, four equal-width engine chips (badge + name) calling `draft.setEngine`, labelled rows with `.bambooInput()`, switches for TLS, SSH and "Remove saved password"; SSH fields only when on; scrolls if taller than 620. Same validation, test, save, discard and `.cancelAction`/`.defaultAction` shortcuts.
- [ ] Group settings: same rows and buttons; colour swatches from `Palette.groupColors` plus the custom picker.
- [ ] Review sheet: themed background, SQL on `field`, `.bamboo` Apply keeping `⌘↩`.
- [ ] Each sheet applies `.themed(group)` with its own group.
- [ ] `swift test --package-path app` passes; commit `feat: bamboo sheets`.

### Task 5: MariaDB views

**Files:** Modify `MariaDB/{MariaTabView,TableList,ContentView,PageBar,QueryView,SQLEditor,StructureView,EditableGrid}.swift`, `Components.swift`

**Produces:** `BambooSegmented(selection: Binding<ViewMode>)`.

- [ ] Segmented control: `field` capsule, selected segment filled with accent.
- [ ] Table list: themed rows replacing `List` styling, selected name in accent on `field`, pending dot kept, up/down arrows still move the selection.
- [ ] WHERE, filter and page fields on `field`; buttons use the bamboo styles; "Count" in accent.
- [ ] Pending bar: amber fill and border, `.bamboo` Review/Apply.
- [ ] SQL editor: `field` background, `text` colour, accent caret. Structure headers: small spaced capitals with `line` rules.
- [ ] `swift test --package-path app` passes; commit `feat: bamboo database views`.

### Task 6: Grid

**Files:** Modify `MariaDB/DataGrid.swift`, `MariaDB/EditableGrid.swift`, `app/Tests/BambooTableTests/GridEditingTests.swift`

**Produces:** `DataGrid.theme: Theme` (stored property, default dark shoot).

- [ ] Write failing tests: the table's `backgroundColor` matches `theme.background`; updating the grid with a light theme changes it; `GridRowView` is what `tableView(_:rowViewForRow:)` returns.
- [ ] Run `swift test --package-path app --filter Grid`; expect failure.
- [ ] Implement: no alternating rows, horizontal `line` rules, `GridRowView` draws selection as accent at 17%, header cell draws small spaced capitals and a two-part tick, keeping the sort indicator.
- [ ] Tests pass; commit `feat: bamboo grid`.

### Task 7: On-screen check

- [ ] `scripts/bundle-app.sh`; `BAMBOO_LIVE_DB=1 swift test --package-path app` passes.
- [ ] Launch with a demo workspace against the test containers, in dark and light, local and production; screenshot the window and compare with the mockups. Fix what differs. Stop only the instance started here.
