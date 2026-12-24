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
    let text = try drawn(RowSplit(fields: fields, backlinks: [Backlink(table: "logs", column: "mailId", key: "id")],
                                  follow: { _, _ in }) {
        DataGrid(result: result, names: columns.map { hints.names(column: $0.name, table: nil) })
    }, "row")
    for expected in ["Auth_users", "delivered", "2025", "source", "Linked from"] {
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
    var grid = DataGrid(result: result(["1", "2", "3"]), onRow: { told.append($0) })
    let coordinator = GridCoordinator(grid)
    let scroll = DataGrid.makeScrollView(coordinator)
    coordinator.update(to: grid)
    let table = try #require(scroll.documentView as? NSTableView)
    table.selectRowIndexes([0], byExtendingSelection: false)
    try await Task.sleep(for: .milliseconds(50))
    // Nothing first, in case another grid left a row behind.
    #expect(told == [nil, [cell("1")]])
    grid = DataGrid(result: result(["3", "2", "1"]), onRow: { told.append($0) })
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

/// A link opened in the panel shows the row it leads to, without leaving the table.
@Test @MainActor func aLinkOpensInsideThePanel() async throws {
    let config = MariaConfig(host: "h", port: 1, user: "u", password: nil, database: "shop", tls: false, tunnel: nil)
    let session = TabSession(config: config, connector: { _ in UsersMaria() }, levels: { .careful })
    await session.connect()
    await session.select(table: "mails")
    let content = try #require(session.content)
    let fields = rowFields(columns: content.columns, cells: content.rows[0], hints: hints)
    session.openLinks = ["/userId/Auth_users"]
    let theme = Theme(dark: true, accentHex: nil)
    let host = NSHostingView(rootView: RowPanel(fields: fields, follow: { _, _ in }, close: {})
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
    for expected in ["ana@example", "All 6 fields", "Open"] { #expect(text.contains(expected), "\(expected) in:\n\(text)") }
    #expect(session.table == "mails")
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
