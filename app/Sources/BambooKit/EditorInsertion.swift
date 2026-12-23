import BambooCore
import Foundation

/// What to add at the end of the editor so that `sql` is a statement of its own,
/// and where it then is, in UTF-16 units of the whole text.
public func appendedQuery(_ sql: String, to text: String) -> (addition: String, selection: NSRange) {
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    // On a line of its own, the semicolon cannot end up inside a trailing comment.
    let separator = trimmed.isEmpty ? (text.isEmpty ? "" : "\n\n") : trimmed.hasSuffix(";") ? "\n\n" : "\n;\n\n"
    let start = (text as NSString).length + (separator as NSString).length
    return (separator + sql, NSRange(location: start, length: (sql as NSString).length))
}
