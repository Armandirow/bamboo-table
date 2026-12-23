import BambooCore
import Foundation

/// The selection if it is one statement, else the statement the cursor is in or just after.
func statementToRun(_ sql: String, selection: NSRange) -> (statement: String?, problem: String?) {
    let text = sql as NSString
    if selection.length > 0, NSMaxRange(selection) <= text.length {
        let parts = splitStatements(sql: text.substring(with: selection))
        if parts.count > 1 { return (nil, "Run one statement at a time.") }
        return (parts.first?.text, nil)
    }
    let parts = splitStatements(sql: sql)
    return ((parts.last { $0.start <= selection.location } ?? parts.first)?.text, nil)
}
