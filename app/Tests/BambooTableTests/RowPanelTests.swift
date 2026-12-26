import AppKit
import BambooCore
@testable import BambooKit
import SwiftUI
import Testing
@testable import BambooTable

@MainActor private func drawn(_ view: some View, _ name: String, width: CGFloat = 760, height: CGFloat = 560) throws -> String {
    let theme = Theme(dark: true, accentHex: nil)
    let host = NSHostingView(rootView: view.background(Color(theme.background)).environment(\.theme, theme)
        .foregroundStyle(Color(theme.text), Color(theme.dim)).environment(\.colorScheme, .dark))
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: height), styleMask: [.titled],
                          backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = host
    settle()
    if let folder = ProcessInfo.processInfo.environment["BAMBOO_PICTURES"] {
        let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        try bitmap.representation(using: .png, properties: [:])?.write(to: URL(filePath: folder).appending(path: name + ".png"))
    }
    return try drawnText(in: host).joined(separator: "\n")
}

@MainActor private func emptyModel() -> AppModel {
    let url = FileManager.default.temporaryDirectory.appending(path: "row-\(UUID().uuidString).json")
    return AppModel(store: WorkspaceStore(url: url), secrets: InMemorySecretStore())
}

private func cell(_ value: String) -> Cell { .text(value: value, truncated: false) }

private let hints = DataHints(links: [ColumnLink(column: "userId", table: "Auth_users")],
                              names: [ValueNames(column: "status", names: ["2": "delivered"])])
private let names = ["id", "userId", "status", "createdAt", "metadata"]
private let cells = [cell("81"), cell("48213"), cell("2"), cell("1766570400"), cell(#"{"source":"import","pages":2}"#)]

@Test @MainActor func aRowShowsItsLinksNamesTimesAndJSON() throws {
    let columns = names.map { ResultColumn(name: $0, typeName: "long", source: nil) }
    let fields = rowFields(columns: columns, cells: cells, table: "mails", hints: hints)
    let result = QueryResult(columns: columns, rows: [cells], capped: false, affectedRows: 0, elapsedMs: 0,
                             target: .readOnly(reason: ""))
    let text = try drawn(HStack(spacing: 0) {
        DataGrid(result: result, names: columns.map { hints.names(column: $0.name, table: nil) })
            .tellsRow { ShownRow(owner: $0, fields: fields) }
        SidePanel(tabID: UUID()).frame(width: 340)
    }.environment(UIState()).environment(emptyModel()), "row")
    for expected in ["Row details", "Linked items", "delivered", "2025", "source"] {
        #expect(text.contains(expected), "\(expected) in:\n\(text)")
    }
}

/// The row beside the grid is the selected one, and stays so when the rows move.
@Test @MainActor func theGridTellsTheOneSelectedRow() async throws {
    let columns = [ResultColumn(name: "id", typeName: "long", source: nil)]
    func result(_ ids: [String]) -> QueryResult {
        QueryResult(columns: columns, rows: ids.map { [cell($0)] }, capped: false, affectedRows: 0, elapsedMs: 0,
                    target: .readOnly(reason: ""))
    }
    var told: [[Cell]?] = []
    var grid = DataGrid(result: result(["1", "2", "3"]), onRow: { cells, _ in told.append(cells) })
    let coordinator = GridCoordinator(grid)
    let scroll = DataGrid.makeScrollView(coordinator)
    coordinator.update(to: grid)
    let table = try #require(scroll.documentView as? NSTableView)
    table.selectRowIndexes([0], byExtendingSelection: false)
    try await Task.sleep(for: .milliseconds(50))
    // Nothing first, in case another grid left a row behind.
    #expect(told == [nil, [cell("1")]])
    grid = DataGrid(result: result(["3", "2", "1"]), onRow: { cells, _ in told.append(cells) })
    coordinator.update(to: grid)
    try await Task.sleep(for: .milliseconds(50))
    #expect(table.selectedRow == 2 && told.count == 2)
    table.selectRowIndexes([0, 1], byExtendingSelection: false)
    try await Task.sleep(for: .milliseconds(50))
    #expect(told.count == 3 && told[2] == nil)
}

@Test @MainActor func theDataPageShowsItsThreeParts() throws {
    var draft = ConnectionDraft(groupID: UUID())
    draft.links = [LinkDraft(ColumnLink(column: "userId", table: "Auth_users"))]
    draft.valueNames = [NamesDraft(ValueNames(column: "status", names: ["1": "draft", "2": "sent"]))]
    draft.traced = "cvdr_mail_id"
    let other = Connection(groupID: draft.groupID, name: "shop", engine: .mariadb, host: "h", port: 1)
    let text = try drawn(HintsEditor(draft: .constant(draft), targets: [other]).padding(), "data", width: 560)
    for expected in ["Links", "Import from Prisma", "Names of codes", "Traced columns"] {
        #expect(text.contains(expected), "\(expected) in:\n\(text)")
    }
}

private struct FailingRedis: RedisService {
    func scanKeys(pattern: String, cursor: UInt64) async throws -> ScanPage { ScanPage(keys: [], cursor: 0) }
    func key(_ name: Data) async throws -> KeyDetail? { nil }
    func scanQueues(prefix: String, cursor: UInt64) async throws -> QueuePage { QueuePage(names: ["mail", "webhook"], cursor: 0) }
    func queueCounts(prefix: String, queue: String) async throws -> [StateCount] { [StateCount(state: .failed, count: 3)] }
    func jobs(prefix: String, queue: String, state: JobState, offset: Int) async throws -> [JobSummary] {
        ["Timeout after 12 ms", "Timeout after 40 ms", "Bad address"].enumerated().map {
            JobSummary(id: "\($0)", name: "send", createdMs: 1, finishedMs: 2, delayedUntilMs: nil, attempts: 3, error: $1, missing: false)
        }
    }
    func job(prefix: String, queue: String, id: String) async throws -> JobDetail? {
        let plain = { RedisText(text: $0, binary: false, cut: false) }
        return JobDetail(summary: try await jobs(prefix: "", queue: "", state: .failed, offset: 0)[0], data: plain(#"{"to":"ana"}"#),
                         options: plain(""), progress: plain(""), returnValue: plain(""), failure: plain("Timeout"),
                         stacktrace: plain(""), processedMs: 1)
    }
    func close() async {}
}

@Test @MainActor func failedJobsShowTheirReasonsByQueue() async throws {
    let config = redisConfig(Connection(groupID: UUID(), name: "c", engine: .redis, host: "h", port: 1), password: nil)
    let session = RedisTabSession(config: config, prefix: "bull") { _ in FailingRedis() }
    await session.connect()
    session.side = .failed
    await session.loadFailures()
    let text = try drawn(RedisTabView(session: session), "failed", width: 960)
    for expected in ["Failed jobs", "webhook", "Timeout after 12 ms", "Bad address"] {
        #expect(text.contains(expected), "\(expected) in:\n\(text)")
    }
}

@Test @MainActor func aTraceShowsWhatItFound() async throws {
    let model = emptyModel()
    let connection = Connection(groupID: UUID(), name: "queues", engine: .redis, host: "h", port: 1)
    let session = TraceSession(sources: [TraceSource(connection, .redis { FailingRedis() })])
    await session.search("m-1")
    let text = try drawn(TraceSheet(session: session, group: ConnectionGroup(name: "Local", colorHex: "#8A5"), text: "")
        .environment(model), "trace", height: 620)
    for expected in ["Trace an id in Local", "queues", "webhook", "Traced columns"] {
        #expect(text.contains(expected), "\(expected) in:\n\(text)")
    }
}

private struct UsersMaria: MariaService {
    private func result(_ columns: [String], _ rows: [[String]], _ table: String) -> QueryResult {
        QueryResult(columns: columns.map { name in
            ResultColumn(name: name, typeName: "long", source: ColumnSource(database: "shop", table: table, alias: table, column: name))
        }, rows: rows.map { $0.map(cell) }, capped: false, affectedRows: 0, elapsedMs: 0, target: .readOnly(reason: "test"))
    }
    func databases() async throws -> [String] { ["shop"] }
    func tables(_ database: String) async throws -> [TableInfo] {
        ["mails", "Auth_users"].map { TableInfo(name: $0, kind: .table, engine: "InnoDB", approxRows: 1) }
    }
    func structure(database: String, table: String) async throws -> TableStructure { TableStructure(columns: [], indexes: []) }
    func columns(_ database: String) async throws -> [TableColumns] { [TableColumns(table: "mails", columns: names)] }
    func run(_ sql: String, access: Access) async throws -> QueryResult {
        sql.contains("information_schema") ? result(["a", "b"], [["int", "1"]], "")
            : result(["id", "email", "city", "job", "phone", "extra"], [["48213", "ana@example.com", "Lyon", "chef", "06", "x"]], "Auth_users")
    }
    func browse(database: String, table: String, filter: String?, sort: Sort?, offset: Int) async throws -> QueryResult {
        result(names, [["81", "48213", "2", "1766570400", "{}"]], "mails")
    }
    func count(database: String, table: String, filter: String?) async throws -> UInt64 { 1 }
    func holdsTransaction() async throws -> Bool { false }
    func cancel() async throws {}
    func apply(_ changes: [RowChange]) async throws {}
    func close() async {}
}

/// Linked items show the rows they lead to by themselves, without leaving the table.
@Test @MainActor func linkedItemsAreReadIntoThePanel() async throws {
    let config = MariaConfig(host: "h", port: 1, user: "u", password: nil, database: "shop", tls: false, tunnel: nil)
    let session = TabSession(config: config, connector: { _ in UsersMaria() }, levels: { .careful })
    await session.connect()
    await session.select(table: "mails")
    let content = try #require(session.content)
    let fields = rowFields(columns: content.columns, cells: content.rows[0], hints: hints)
    let theme = Theme(dark: true, accentHex: nil)
    let host = NSHostingView(rootView: RowPanel(row: ShownRow(
        owner: UUID(), fields: fields,
        backlinks: [Backlink(table: "logs", column: "mailId", key: "id")], follow: { _, _ in }), showsLinks: .constant(true))
        .frame(width: 290, height: 560).background(Color(theme.background))
        .environment(\.linkSession, session).environment(\.rowContext, RowContext(hints: hints)).environment(\.theme, theme)
        .foregroundStyle(Color(theme.text), Color(theme.dim)).environment(\.colorScheme, .dark))
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 290, height: 560), styleMask: [.titled],
                          backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = host
    var text = ""
    for _ in 0..<20 where !text.contains("ana@example") {
        try await Task.sleep(for: .milliseconds(150))
        host.layoutSubtreeIfNeeded()
        text = try drawnText(in: host).joined(separator: "\n")
    }
    if let folder = ProcessInfo.processInfo.environment["BAMBOO_PICTURES"] {
        let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        try bitmap.representation(using: .png, properties: [:])?.write(to: URL(filePath: folder).appending(path: "peek.png"))
    }
    for expected in ["ana@example", "All 6 fields", "Open", "Linked from", "logs"] { #expect(text.contains(expected), "\(expected) in:\n\(text)") }
    #expect(session.table == "mails")
}

/// A click on a line is a step; going back selects the line before it, and the keyboard adds no step.
@Test @MainActor func clickedLinesAreGoneBackTo() async throws {
    let columns = [ResultColumn(name: "id", typeName: "long", source: nil)]
    let result = QueryResult(columns: columns, rows: ["1", "2", "3"].map { [cell($0)] }, capped: false, affectedRows: 0,
                             elapsedMs: 0, target: .readOnly(reason: ""))
    let config = MariaConfig(host: "h", port: 1, user: "u", password: nil, database: "shop", tls: false, tunnel: nil)
    let session = TabSession(config: config, connector: { _ in UsersMaria() }, levels: { .careful })
    await session.connect()
    await session.select(table: "mails")
    func grid() -> DataGrid {
        DataGrid(result: result, onRow: { session.select(row: $0, clicked: $1) }, wanted: session.wantedRow)
    }
    let coordinator = GridCoordinator(grid())
    let scroll = DataGrid.makeScrollView(coordinator)
    let table = try #require(scroll.documentView as? GridTableView)
    func update() async throws {
        coordinator.update(to: grid())
        try await Task.sleep(for: .milliseconds(50))
    }
    func click(_ row: Int) async throws {
        // What `mouseDown` does around the table's own; the real one waits for a mouse no test has.
        coordinator.clicking = true
        table.selectRowIndexes([row], byExtendingSelection: false)
        coordinator.clicking = false
        try await update()
    }
    try await update()
    try await click(0)
    #expect(session.selectedRow == [cell("1")] && session.canGoBack)
    try await click(1)
    table.selectRowIndexes([2], byExtendingSelection: false)
    try await update()
    #expect(session.selectedRow == [cell("3")])
    let loads = session.loads
    await session.goBack()
    try await update()
    #expect(table.selectedRow == 0 && session.selectedRow == [cell("1")] && session.wantedRow == nil)
    await session.goForward()
    try await update()
    #expect(table.selectedRow == 2 && !session.canGoForward)
    await session.goBack()
    await session.goBack()
    try await update()
    #expect(table.selectedRow == -1 && session.selectedRow == nil && !session.canGoBack && session.loads == loads)
}

@Test @MainActor func commandArrowsLeaveTypingAlone() throws {
    func press(_ code: UInt16, _ flags: NSEvent.ModifierFlags) throws -> NSEvent {
        try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags.union([.numericPad, .function]),
                                      timestamp: 0, windowNumber: 0, context: nil, characters: "", charactersIgnoringModifiers: "",
                                      isARepeat: false, keyCode: code))
    }
    let grid = NSTableView()
    #expect(try navigationStep(press(123, .command), typingIn: grid) == .back)
    #expect(try navigationStep(press(124, .command), typingIn: nil) == .forward)
    #expect(try navigationStep(press(123, .command), typingIn: NSTextView()) == nil)
    #expect(try navigationStep(press(123, []), typingIn: grid) == nil)
    #expect(try navigationStep(press(123, [.command, .shift]), typingIn: grid) == nil)
}

/// The whole window, with a tab whose server is away: everything the new screens take from it is there.
@Test @MainActor func theWindowDrawsWithATab() throws {
    let model = emptyModel()
    model.mutate {
        let group = $0.addGroup(name: "Local", colorHex: "#8A5")
        let connection = Connection(groupID: group, name: "shop", engine: .mariadb, host: "127.0.0.1", port: 1, hints: hints)
        $0.saveConnection(connection)
        $0.openTab(connection.id)
    }
    let ui = UIState()
    #expect(try drawn(MainView().environment(model).environment(ui), "window", width: 1000).contains("shop"))
    ui.trace("m-1", in: model)
    #expect(ui.sheet?.id == "trace" && model.trace != nil)
    model.endTrace()
    #expect(model.trace == nil)
}

/// From a click in the grid to the panel at the other end of the window.
@Test @MainActor func aClickedLineShowsInTheRightPanel() async throws {
    let url = FileManager.default.temporaryDirectory.appending(path: "row-\(UUID().uuidString).json")
    let model = AppModel(store: WorkspaceStore(url: url), secrets: InMemorySecretStore(), maria: { _ in UsersMaria() })
    model.mutate {
        let group = $0.addGroup(name: "Local", colorHex: "#88AA55")
        let connection = Connection(groupID: group, name: "shop", engine: .mariadb, host: "h", port: 1, hints: hints)
        $0.saveConnection(connection)
        $0.openTab(connection.id)
    }
    let tab = try #require(model.workspace.activeTab)
    let session = try #require(model.session(for: tab.id))
    await session.connect()
    if session.database == nil { await session.select(database: "shop") }
    await session.select(table: "mails")
    let ui = UIState()
    let kept = (ui.showsLeft, ui.showsRight)
    defer { (ui.showsLeft, ui.showsRight) = kept }
    (ui.showsLeft, ui.showsRight) = (true, true)
    let host = NSHostingView(rootView: MainView().environment(model).environment(ui).environment(\.colorScheme, .dark))
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1400, height: 600), styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = host
    func wait() async throws {
        try await Task.sleep(for: .milliseconds(300))
        host.layoutSubtreeIfNeeded()
    }
    func grid(_ view: NSView) -> GridTableView? { view as? GridTableView ?? view.subviews.lazy.compactMap(grid).first }
    try await wait()
    #expect(try drawnText(in: host).contains { $0.contains("No row selected") })
    var table = try #require(grid(host))
    let width = table.enclosingScrollView?.frame.width ?? 0
    table.selectRowIndexes([0], byExtendingSelection: false)
    try await wait()
    #expect(ui.row?.fields.map(\.name) == names)
    let text = try drawnText(in: host).joined(separator: "\n")
    #expect(text.contains("24 Dec 2025") || text.contains("2025"), "\(text)")
    if let folder = ProcessInfo.processInfo.environment["BAMBOO_PICTURES"] {
        let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        try bitmap.representation(using: .png, properties: [:])?.write(to: URL(filePath: folder).appending(path: "clicked.png"))
    }
    #expect(text.contains("Linked items") && !text.contains("ana@"), "\(text)")
    #expect(ui.row?.links.count == 1)
    // Opened, the links stand beside the fields, which stay.
    let keptLinks = ui.showsLinks
    defer { ui.showsLinks = keptLinks }
    ui.showsLinks = true
    var both = ""
    for _ in 0..<10 where !both.contains("ana@") {
        try await wait()
        both = try drawnText(in: host).joined(separator: "\n")
    }
    #expect(both.contains("ana@") && both.contains("metadata"), "\(both)")
    if let folder = ProcessInfo.processInfo.environment["BAMBOO_PICTURES"] {
        let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        try bitmap.representation(using: .png, properties: [:])?.write(to: URL(filePath: folder).appending(path: "links.png"))
    }
    ui.showsLinks = false
    try await wait()
    // A click on the same line brings its details back from Claude; a query has no line, so it goes to Claude.
    ui.showsClaude = true
    table.coordinator?.clicked()
    #expect(!ui.showsClaude)
    session.mode = .query
    try await wait()
    #expect(ui.showsClaude && (window.firstResponder as? NSTextView)?.isFieldEditor != true)
    if let folder = ProcessInfo.processInfo.environment["BAMBOO_PICTURES"] {
        let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        try bitmap.representation(using: .png, properties: [:])?.write(to: URL(filePath: folder).appending(path: "toquery.png"))
    }
    session.mode = .content
    try await wait()
    table = try #require(grid(host))
    // Hidden, both give their room to the grid.
    (ui.showsLeft, ui.showsRight) = (false, false)
    try await wait()
    #expect((table.enclosingScrollView?.frame.width ?? 0) > width + 500)
    // Another table has no selected row.
    ui.showsRight = true
    await session.select(table: "Auth_users")
    try await wait()
    #expect(ui.row?.fields.isEmpty != false)
}

/// Before and after the first query, the editor has the whole width and leaves most of the height to the rows.
@Test @MainActor func theQueryEditorKeepsItsPlace() async throws {
    let defaults = UserDefaults.standard, kept = defaults.object(forKey: "editorHeight")
    defaults.removeObject(forKey: "editorHeight")
    defer { defaults.set(kept, forKey: "editorHeight") }
    let model = emptyModel()
    let config = MariaConfig(host: "h", port: 1, user: "u", password: nil, database: "shop", tls: false, tunnel: nil)
    let session = TabSession(config: config, connector: { _ in UsersMaria() }, levels: { .careful })
    await session.connect()
    let host = NSHostingView(rootView: QueryView(session: session, tabID: UUID()).environment(model).environment(\.colorScheme, .dark))
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1100, height: 900), styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = host
    func editor(_ view: NSView) -> CodeTextView? { view as? CodeTextView ?? view.subviews.lazy.compactMap(editor).first }
    func size() async throws -> NSSize {
        try await Task.sleep(for: .milliseconds(300))
        host.layoutSubtreeIfNeeded()
        return try #require(editor(host)?.enclosingScrollView).frame.size
    }
    func isRight(_ size: NSSize) -> Bool { size.width > 1080 && (100...260).contains(size.height) }
    let before = try await size()
    #expect(isRight(before), "\(before)")
    await session.run(sql: "SELECT 1", selection: NSRange(location: 0, length: 0))
    #expect(session.queryResult != nil)
    let after = try await size()
    #expect(isRight(after) && after == before, "\(after)")
    if let folder = ProcessInfo.processInfo.environment["BAMBOO_PICTURES"] {
        let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        try bitmap.representation(using: .png, properties: [:])?.write(to: URL(filePath: folder).appending(path: "query.png"))
    }
    // A height dragged in a taller window still leaves room for the rows.
    defaults.set(5000.0, forKey: "editorHeight")
    let tall = try await size()
    #expect(tall.height > 400 && tall.height < 780, "\(tall)")
}
