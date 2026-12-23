import Foundation
import Testing
@testable import BambooKit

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

@Test func unreservedWordsStillNameTables() {
    let schema = SQLSchema(tables: ["status"], columns: ["status": ["label"]])
    let sql = "SELECT la FROM status"
    #expect(completion(sql: sql, cursor: 9, schema: schema)?.items.first?.label == "label")
}

@Test func anAliasIsNotTakenForAFunction() {
    #expect(offer("SELECT * FROM customers cu|").isEmpty)
    #expect(offer("SELECT * FROM customers AS cu|").isEmpty)
    #expect(offer("SELECT id AS cu|").isEmpty)
    #expect(offer("SELECT * FROM customers wh|") == ["where"])
    #expect(offer("SELECT * FROM customers, orders wh|") == ["where"])
    #expect(!offer("SELECT * FROM customers cu|", forced: true).isEmpty)
}

@Test func askingInsideAWordReplacesAllOfIt() {
    #expect(offer("SELECT * FROM cu|stomers").isEmpty)
    let sql = "SELECT c.email FROM customers c"
    let found = completion(sql: sql, cursor: 11, schema: schema, forced: true)
    #expect(found?.items.map(\.label) == ["email"])
    #expect(found?.range == NSRange(location: 9, length: 5))
}
