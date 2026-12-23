import BambooCore
import Foundation

/// What to add at the end of the editor so that `sql` is a statement of its own,
/// and where it then is, in UTF-16 units of the whole text.
public func appendedQuery(_ sql: String, to text: String) -> (addition: String, selection: NSRange) {
    // By token: a semicolon at the end of a comment separates nothing.
    let last = sqlTokens(sql: text).last { $0.kind != .space && $0.kind != .comment }
    let ended = last.map {
        (text as NSString).substring(with: NSRange(location: Int($0.start), length: Int($0.end - $0.start))) == ";"
    } ?? true
    // On a line of its own, the semicolon cannot end up inside a trailing comment.
    let separator = text.isEmpty ? "" : ended ? "\n\n" : "\n;\n\n"
    let start = (text as NSString).length + (separator as NSString).length
    return (separator + sql, NSRange(location: start, length: (sql as NSString).length))
}
