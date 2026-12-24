import BambooCore
import Foundation
import Synchronization
import Testing
@testable import BambooKit

private func text(_ value: String) -> Cell { .text(value: value, truncated: false) }

private func column(_ name: String, table: String? = nil) -> ResultColumn {
    ResultColumn(name: name, typeName: "long", source: table.map {
        ColumnSource(database: "shop", table: $0, alias: $0, column: name)
    })
}

@Test func theTablesOwnHintWinsOverTheOneForAll() {
    let hints = DataHints(links: [ColumnLink(column: "blockId", table: "blocks"),
                                  ColumnLink(column: "profile.blockId", table: "profileBlocks")],
                          names: [ValueNames(column: "status", names: ["1": "on"])], traced: ["mail_id"])
    #expect(hints.link(column: "blockId", table: "skills")?.table == "blocks")
    #expect(hints.link(column: "blockID", table: "Profile")?.table == "profileBlocks")
    #expect(hints.link(column: "id", table: "skills") == nil)
    #expect(hints.names(column: "status", table: nil) == ["1": "on"])
    #expect(hints.traces(column: "mail_id", table: "sent") && !hints.traces(column: "id", table: "sent"))
}

@Test func namesOfCodesReadAsTyped() {
    #expect(parseValueNames("1 = draft, 2=sent,\n-1 = a = b") == ["1": "draft", "2": "sent", "-1": "a = b"])
    #expect(valueNamesText(["10": "c", "2": "b", "1": "a"]) == "1 = a, 2 = b, 10 = c")
    for wrong in ["", "1", "1 =", "= a", "1 = a, 1 = b"] { #expect(parseValueNames(wrong) == nil, "\(wrong)") }
}

@Test func prismaRelationsBecomeLinksOfTheirOwnTable() {
    let links = prismaLinks("""
        model Users {
          id    Int @id
          posts Posts[] @relation("writer")
          @@map("Auth_users")
        }
        model Posts {
          id       Int
          writerId Int? @map("writer_id")
          blockId  Int
          // old Users @relation(fields: [oldId], references: [id])
          writer Users? @relation(fields: [writerId], references: [id], name: "writer")
          block  Blocks @relation("B", fields: [blockId], references: [id])
          both   Blocks @relation(fields: [a, b], references: [a, b])
        }
        model Blocks {
          id Int
        }
        """)
    #expect(links == [ColumnLink(column: "Posts.writer_id", table: "Auth_users"),
                      ColumnLink(column: "Posts.blockId", table: "Blocks")])
}

@Test func aRowSaysWhatItsValuesStandFor() throws {
    let hints = DataHints(links: [ColumnLink(column: "userId", table: "users")],
                          names: [ValueNames(column: "status", names: ["2": "sent"])], traced: ["mail_id"])
    let names = ["userId", "status", "createdAt", "updated_at", "phone", "metadata", "mail_id", "empty"]
    let cells = [text("7"), text("2"), text("1766570400"), text("1766570400000"), text("1766570400"),
                 text(#"{"a":1}"#), text("x"), Cell.null]
    let fields = rowFields(columns: names.map { column($0, table: "mails") }, cells: cells, hints: hints,
                           timeZone: try #require(TimeZone(identifier: "UTC")))
    #expect(fields[0].link?.table == "users" && fields[1].note == "sent")
    #expect(fields[2].note?.contains("2025") == true && fields[2].note == fields[3].note)
    #expect(fields[4].note == nil)
    #expect(fields[5].json == "{\n  \"a\": 1\n}")
    #expect(fields[6].isTraced && fields[7].text == nil && fields[7].link == nil)
}

@Test func unwrittenValuesAreShownAsSuch() {
    let fields = rowFields(columns: [column("status"), column("b")], cells: [text("1"), text("2")],
                           hints: DataHints(names: [ValueNames(column: "status", names: ["3": "gone"])]),
                           pending: { $0 == 0 ? .some("3") : nil })
    #expect(fields[0].text == "3" && fields[0].note == "gone" && fields[0].isPending && !fields[1].isPending)
}

@Test func filtersKeepValuesInTheirQuotes() {
    #expect(rowFilter(column: "a`b", value: #"x' OR 1=1 -- \"#) == #"`a``b` = 'x'' OR 1=1 -- \\'"#)
}

@Test func theDataPageIsCheckedAndSaved() throws {
    var draft = ConnectionDraft(groupID: UUID())
    (draft.name, draft.host) = ("shop", "h")
    draft.links = [LinkDraft(), LinkDraft(ColumnLink(column: "userId", table: "users"))]
    draft.valueNames = [NamesDraft(ValueNames(column: "status", names: ["1": "on"]))]
    draft.traced = "mail_id, other"
    let saved = try #require(draft.connection())
    let hints = try #require(saved.hints)
    #expect(hints.links == [ColumnLink(column: "userId", table: "users")] && hints.traced == ["mail_id", "other"])
    #expect(ConnectionDraft(saved).connection() == saved)

    draft.links[1].target = "users"
    #expect(draft.connection()?.hints?.links.first?.key == "id")
    draft.links[1].target = ""
    #expect(draft.connection() == nil)
    draft.links[1].target = "users.id"
    draft.links[0] = LinkDraft(ColumnLink(column: "USERID", table: "other"))
    #expect(draft.errors.contains { $0.contains("two links") })
    draft.links.removeFirst()
    draft.valueNames[0].names = "on"
    #expect(draft.connection() == nil)
    draft.valueNames = []
    draft.setEngine(.clickhouse)
    #expect(draft.connection() == nil)
    draft.links[0].connectionID = UUID()
    #expect(draft.connection() != nil)
    draft.setEngine(.redis)
    #expect(draft.connection() != nil && draft.connection()?.hints == nil)
}

@Test func importingKeepsWhatIsAlreadyLinked() {
    var draft = ConnectionDraft(groupID: UUID())
    draft.links = [LinkDraft(ColumnLink(column: "userId", table: "users")), LinkDraft(ColumnLink(column: "blockId", table: "blocks"))]
    let schema = """
        model users {
        }
        model other {
        }
        model a {
          u users @relation(fields: [userId], references: [id])
          b other @relation(fields: [blockId], references: [id])
        }
        """
    #expect(draft.importLinks(prisma: schema) == 1 && draft.links.last?.column == "a.blockId")
    #expect(draft.importLinks(prisma: schema) == 0)
}

@Test func connectionsSavedBeforeHintsStillLoad() throws {
    let old = Connection(groupID: UUID(), name: "c", engine: .mariadb, host: "h", port: 1)
    let data = try JSONEncoder().encode(old)
    #expect(!String(decoding: data, as: UTF8.self).contains("hints"))
    #expect(try JSONDecoder().decode(Connection.self, from: data) == old)
}

@Test @MainActor func changingHintsKeepsTheTabConnected() async throws {
    let fake = FakeMaria()
    let url = FileManager.default.temporaryDirectory.appending(path: "hints-\(UUID().uuidString).json")
    let model = AppModel(store: WorkspaceStore(url: url), secrets: InMemorySecretStore(), maria: fake.connector)
    var group = UUID()
    model.mutate { group = $0.addGroup(name: "g", colorHex: "#fff") }
    var connection = Connection(groupID: group, name: "c", engine: .mariadb, host: "h", port: 1, database: "shop")
    model.mutate { $0.saveConnection(connection); $0.openTab(connection.id) }
    let tab = try #require(model.workspace.activeTabID)
    let session = try #require(model.session(for: tab))
    await session.connect()
    connection.hints = DataHints(traced: ["a"])
    model.save(connection, password: nil)
    #expect(model.session(for: tab) === session)
    connection.port = 2
    model.save(connection, password: nil)
    #expect(model.session(for: tab) !== session)

    model.openRows(connection: connection.id, table: "people", column: "id", value: "2")
    let openedTab = try #require(model.workspace.activeTabID)
    let opened = try #require(model.session(for: openedTab))
    await opened.connect()
    #expect(opened.table == "people" && fake.log.withLock { $0.browses.last?.filter } == "`id` = '2'")
    model.openRows(connection: connection.id, table: "gone", column: "id", value: "2")
    let missingTab = try #require(model.workspace.activeTabID)
    let missing = try #require(model.session(for: missingTab))
    await missing.connect()
    #expect(missing.table == nil && missing.errorMessage?.contains("gone") == true)
    model.openRows(connection: UUID(), table: "people", column: "id", value: "2")
    #expect(model.notice != nil)
}

@Test @MainActor func aLinkIsFollowedAndComeBackFrom() async {
    let fake = FakeMaria()
    let session = await connectedSession(fake)
    await session.select(table: "people")
    await session.sort(by: "name")
    session.filter = "id > 0"
    await session.reloadContent()
    session.mode = .query
    await session.follow(database: "shop", table: "orders", column: "personId", value: "1")
    #expect(session.table == "orders" && session.filter == "`personId` = '1'" && session.mode == .content && session.canGoBack)
    await session.goBack()
    #expect(session.table == "people" && session.filter == "id > 0" && session.mode == .query && !session.canGoBack)
    #expect(session.sort?.column == "name")
    await session.follow(database: nil, table: "orders", column: "a", value: "1")
    await session.select(table: "people")
    #expect(session.canGoBack && !session.canGoForward && session.filter.isEmpty)
}

@Test @MainActor func backAndForwardGoThroughEveryTableVisited() async {
    let session = await connectedSession(FakeMaria())
    for table in ["a", "b", "c"] { await session.select(table: table) }
    await session.goBack()
    await session.goBack()
    #expect(session.table == "a" && !session.canGoBack && session.canGoForward)
    await session.goForward()
    #expect(session.table == "b" && session.canGoBack && session.canGoForward)
    await session.select(table: "b")
    #expect(session.canGoForward)
    await session.select(table: "d")
    #expect(!session.canGoForward)
    // Pressed twice before the first has loaded.
    async let one: Void = session.goBack()
    async let two: Void = session.goBack()
    _ = await (one, two)
    #expect(session.table == "a" && session.content != nil)
    await session.goForward()
    await session.goForward()
    #expect(session.table == "d" && !session.canGoForward)
}

/// Leaving a table by a link and coming back finds the row that was selected.
@Test @MainActor func comingBackToATableWantsItsRow() async {
    let session = await connectedSession(FakeMaria())
    await session.select(table: "people")
    let row = [text("2"), Cell.null]
    session.select(row: row, clicked: true)
    session.rowPart = .links
    await session.follow(database: nil, table: "orders", column: "personId", value: "2")
    #expect(session.selectedRow == nil && session.wantedRow?.cells == nil)
    // The panel stays on the tab it was on.
    #expect(session.rowPart == .links)
    session.rowPart = .details
    await session.goBack()
    #expect(session.table == "people" && session.wantedRow == WantedRow(cells: row) && session.rowPart == .links)
    session.select(row: row, clicked: false)
    #expect(session.selectedRow == row && session.canGoForward)
}

/// Peeking leaves the screen alone, asks once what a column is, and never reads a whole table.
@Test @MainActor func aPeekReadsOnlyThroughAnIndex() async throws {
    let fake = FakeMaria()
    let session = await connectedSession(fake)
    await session.select(table: "people")
    func described(_ type: String, _ indexes: String) -> QueryResult {
        var result = FakeMaria.people
        result.rows = [[text(type), text(indexes)]]
        return result
    }
    fake.result.withLock { $0 = described("int", "0") }
    await #expect(throws: PeekProblem.self) {
        try await session.peek(database: nil, table: "users", column: "id", value: "7", limit: 1)
    }
    fake.result.withLock { $0 = described("int", "1") }
    fake.log.withLock { $0.runs = [] }
    let peek = try await session.peek(database: nil, table: "users", column: "id", value: "7", limit: 1)
    _ = try await session.peek(database: nil, table: "users", column: "id", value: "8", limit: 1)
    let none = try await session.peek(database: nil, table: "users", column: "id", value: "x", limit: 1)
    let runs = fake.log.withLock { $0.runs }
    #expect(runs.count == 3 && runs.allSatisfy { $0.1 == .readOnly } && peek.rows.count == 1 && none.rows.isEmpty)
    #expect(runs[1].0.hasSuffix("FROM `shop`.`users` WHERE `id` = '7' LIMIT 2") && runs[1].0.contains("max_statement_time = 10"))
    #expect(session.table == "people" && session.errorMessage == nil && !session.canGoBack)
}

/// Rows passed by while an earlier one is being read ask nothing of the server.
@Test @MainActor func aPeekNoLongerWantedIsNotSent() async throws {
    let fake = FakeMaria()
    let session = await connectedSession(fake)
    let gate = Turnstile()
    fake.log.withLock { $0.runs = [] }
    fake.runHook.withLock { $0 = { _ in await gate.pass() } }
    let first = Task { try await session.peek(database: nil, table: "a", column: "id", value: "1", limit: 1) }
    await gate.reached()
    let passed = Task { try await session.peek(database: nil, table: "b", column: "id", value: "1", limit: 1) }
    await Task.yield()
    passed.cancel()
    gate.open()
    _ = await first.result
    await #expect(throws: CancellationError.self) { try await passed.value }
    #expect(fake.log.withLock { $0.runs.allSatisfy { !$0.0.contains("'b'") } })
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["BAMBOO_LIVE_DB"] != nil))
@MainActor func livePeeks() async throws {
    let config = MariaConfig(host: "127.0.0.1", port: 33306, user: "root", password: "bamboo-test-pw",
                             database: "bamboo_peek", tls: false, tunnel: nil)
    let admin = try await RustMaria.connect(MariaConfig(host: "127.0.0.1", port: 33306, user: "root", password: "bamboo-test-pw",
                                                        database: nil, tls: false, tunnel: nil))
    for sql in ["DROP DATABASE IF EXISTS bamboo_peek", "CREATE DATABASE bamboo_peek",
                "CREATE TABLE bamboo_peek.cvs (id INT PRIMARY KEY, userId INT, note INT, KEY (userId))",
                "INSERT INTO bamboo_peek.cvs VALUES (1, 7, 1), (2, 7, 1), (3, 8, 1)"] {
        _ = try await admin.run(sql, access: .readWrite)
    }
    let session = TabSession(config: config, connector: RustMaria.connect, levels: { .careful })
    await session.connect()
    let peek = try await session.peek(database: nil, table: "cvs", column: "userId", value: "7", limit: 1)
    #expect(peek.rows.count == 1 && peek.hasMore)
    await #expect(throws: PeekProblem.self) {
        try await session.peek(database: nil, table: "cvs", column: "note", value: "1", limit: 1)
    }
    await session.close()
    _ = try await admin.run("DROP DATABASE bamboo_peek", access: .readWrite)
    await admin.close()
}

@Test @MainActor func tablesThatLinkHereAreListed() async {
    let fake = FakeMaria()
    fake.columnsHook.withLock { $0 = { _ in
        [TableColumns(table: "people", columns: ["id", "bossId"]), TableColumns(table: "orders", columns: ["id", "personId"]),
         TableColumns(table: "pets", columns: ["personId"])]
    } }
    let session = await connectedSession(fake)
    await session.namesLoaded()
    let hints = DataHints(links: [ColumnLink(column: "personId", table: "people"), ColumnLink(column: "bossId", table: "people"),
                                  ColumnLink(column: "pets.personId", table: "owners")])
    #expect(session.backlinks(to: "people", hints: hints).map { "\($0.table).\($0.column)" } == ["orders.personId", "people.bossId"])
}
