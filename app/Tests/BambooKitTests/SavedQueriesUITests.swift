import BambooCore
import Foundation
import Testing
@testable import BambooKit

@Test func appendedQueryStaysItsOwnStatement() {
    #expect(appendedQuery("SELECT 2", to: "").addition == "SELECT 2")
    #expect(appendedQuery("SELECT 2", to: "SELECT 1;").addition == "\n\nSELECT 2")
    for text in ["SELECT 1", "SELECT 1 -- note", "SELECT '🎋'", "SELECT 1\n-- old: SELECT 0;", "SELECT 1 -- a;"] {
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

@Test @MainActor func bookmarkTakesTheSelectionOrTheStatementAtTheCursor() async {
    let session = await connectedSession(FakeMaria())
    let sql = "SELECT 1; SELECT 2"
    #expect(session.statement(in: sql, selection: NSRange(location: 12, length: 0)) == "SELECT 2")
    #expect(session.statement(in: sql, selection: NSRange(location: 0, length: 8)) == "SELECT 1")
}
