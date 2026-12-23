@preconcurrency import BambooCore
import Foundation

/// The names of the current database.
public struct SQLSchema: Equatable, Sendable {
    public var tables: [String]
    /// By table.
    public var columns: [String: [String]]

    public init(tables: [String] = [], columns: [String: [String]] = [:]) {
        self.tables = tables
        self.columns = columns
    }
}

public struct CompletionItem: Equatable, Sendable {
    public enum Kind: Sendable { case column, table, keyword }
    public let label: String
    public let insert: String
    public let kind: Kind
}

public struct Completion: Equatable, Sendable {
    /// What the chosen item replaces, in UTF-16 units.
    public let range: NSRange
    public let items: [CompletionItem]
}

/// What can follow a table's name. Anything else typed there is an alias.
private let afterTable: Set<String> = [
    "ADD", "AS", "CHANGE", "CROSS", "DROP", "ENGINE", "EXCEPT", "FOR", "FORCE", "GROUP", "HAVING", "IGNORE", "INNER",
    "INTERSECT", "JOIN", "LEFT", "LIMIT", "MODIFY", "NATURAL", "ON", "ORDER", "PARTITION", "RENAME", "RIGHT", "SELECT",
    "SET", "STRAIGHT_JOIN", "UNION", "USE", "USING", "VALUES", "WHERE", "WINDOW",
]

private struct Piece {
    let token: SqlToken
    let text: String
    var upper: String { text.uppercased() }

    /// The name this is, if it can be one.
    var name: String? {
        switch token.kind {
        case .word: sqlReservedWords.contains(upper) ? nil : text
        case .quoted where text.hasPrefix("`") && text.count > 1:
            String(text.dropFirst().dropLast()).replacingOccurrences(of: "``", with: "`")
        default: nil
        }
    }
}

/// What to offer at `cursor`. Unless `forced`, only for two typed letters or after a dot.
public func completion(sql: String, cursor: Int, schema: SQLSchema, forced: Bool = false) -> Completion? {
    let text = sql as NSString
    guard cursor >= 0, cursor <= text.length else { return nil }
    let pieces = sqlTokens(sql: sql).map {
        Piece(token: $0, text: text.substring(with: NSRange(location: Int($0.start), length: Int($0.end - $0.start))))
    }

    var start = cursor
    var typed = ""
    var length = 0
    var backticked = false
    if let piece = pieces.first(where: { Int($0.token.start) < cursor && cursor <= Int($0.token.end) }) {
        let end = Int(piece.token.end), open = !piece.token.terminated
        switch piece.token.kind {
        case .comment, .executable:
            // A line comment goes on to the cursor; a closed block comment does not.
            if cursor < end || open || !piece.text.hasSuffix("*/") { return nil }
        case .quoted where piece.text.hasPrefix("`"):
            if open {
                backticked = true
                start = Int(piece.token.start)
                typed = text.substring(with: NSRange(location: start + 1, length: cursor - start - 1))
            } else if cursor < end {
                return nil
            }
        case .quoted:
            if cursor < end || open { return nil }
        case .word:
            // Inside a word the list comes only when asked for, and replaces all of it.
            if cursor < end, !forced { return nil }
            start = Int(piece.token.start)
            typed = text.substring(with: NSRange(location: start, length: cursor - start))
            length = end - start
            if typed.first?.isNumber == true { return nil }
        case .symbol, .space:
            break
        }
    }

    // The statement the cursor is in.
    let separators = pieces.filter { $0.token.kind == .symbol && $0.text == ";" }
    let from = separators.last { Int($0.token.end) <= start }.map { Int($0.token.end) } ?? 0
    let to = separators.first { Int($0.token.start) >= cursor }.map { Int($0.token.start) } ?? text.length
    let statement = pieces.filter { Int($0.token.start) >= from && Int($0.token.end) <= to }

    var qualifier: String?
    let before = statement.filter { Int($0.token.end) <= start }
    if before.count >= 2, before[before.count - 1].text == ".", Int(before[before.count - 1].token.end) == start {
        guard let name = before[before.count - 2].name else { return nil }
        qualifier = name
    }
    if !forced, qualifier == nil, typed.count < 2 { return nil }

    let (mentioned, aliases, tableEnds) =
        tablesMentioned(statement.filter { $0.token.kind != .space && $0.token.kind != .comment })
    var clauseOnly = false
    if !forced, qualifier == nil, let previous = before.last(where: { $0.token.kind != .space && $0.token.kind != .comment }) {
        // A new name is being made up: nothing to offer.
        if previous.upper == "AS" { return nil }
        clauseOnly = tableEnds.contains(Int(previous.token.end))
    }
    func table(_ name: String) -> String? {
        schema.tables.first { $0 == name } ?? schema.tables.first { $0.caseInsensitiveCompare(name) == .orderedSame }
    }
    let needle = typed.lowercased()
    func matching(_ names: [String]) -> [String] { names.filter { $0.lowercased().hasPrefix(needle) } }
    func sorted(_ names: [String]) -> [String] { names.sorted { $0.lowercased() < $1.lowercased() } }
    func named(_ name: String, _ kind: CompletionItem.Kind) -> CompletionItem {
        let plain = !sqlReservedWords.contains(name.uppercased()) && !name.allSatisfy(\.isNumber)
            && name.unicodeScalars.allSatisfy { !$0.isASCII || CharacterSet.alphanumerics.contains($0) || $0 == "_" || $0 == "$" }
        let insert = plain && !backticked ? name : "`\(name.replacingOccurrences(of: "`", with: "``"))`"
        return CompletionItem(label: name, insert: insert, kind: kind)
    }

    var items: [CompletionItem] = []
    if let qualifier {
        guard let owner = table(aliases[qualifier.lowercased()] ?? qualifier) else { return nil }
        items = matching(schema.columns[owner] ?? []).map { named($0, .column) }
    } else {
        var seen: Set<String> = []
        let columns = mentioned.compactMap(table).flatMap { schema.columns[$0] ?? [] }.filter { seen.insert($0).inserted }
        if !clauseOnly {
            items = sorted(matching(columns)).map { named($0, .column) }
                + sorted(matching(schema.tables)).map { named($0, .table) }
        }
        if !backticked {
            let lowercase = typed.first?.isLowercase == true
            items += sorted(matching(Array(clauseOnly ? afterTable : sqlKeywords))).map {
                let word = lowercase ? $0.lowercased() : $0
                return CompletionItem(label: word, insert: word, kind: .keyword)
            }
        }
    }
    // A finished word is left alone, so that Enter gives a new line.
    if items.isEmpty || (!forced && items.contains { $0.label.lowercased() == needle }) { return nil }
    return Completion(range: NSRange(location: start, length: max(length, cursor - start)), items: items)
}

/// The tables a statement reads or writes, and the other names it gives them.
private func tablesMentioned(_ pieces: [Piece]) -> (tables: [String], aliases: [String: String], ends: Set<Int>) {
    var tables: [String] = []
    /// Where the tables' names stop.
    var ends: Set<Int> = []
    var aliases: [String: String] = [:]
    var i = 0
    func at(_ index: Int) -> Piece? { pieces.indices.contains(index) ? pieces[index] : nil }
    while i < pieces.count {
        let keyword = pieces[i].upper
        i += 1
        guard ["FROM", "JOIN", "UPDATE", "INTO", "DESCRIBE", "TABLE"].contains(keyword)
                || (keyword == "DESC" && i == 1) else { continue }
        repeat {
            guard var name = at(i)?.name else { break }
            i += 1
            // Another database's tables are not known here.
            var elsewhere = false
            if at(i)?.text == ".", let second = at(i + 1)?.name {
                elsewhere = true
                name = second
                i += 2
            }
            ends.insert(Int(pieces[i - 1].token.end))
            if at(i)?.upper == "AS" { i += 1 }
            let alias = at(i)?.name
            if alias != nil { i += 1 }
            if !elsewhere {
                tables.append(name)
                if let alias { aliases[alias.lowercased()] = name }
            }
            guard keyword == "FROM", at(i)?.text == "," else { break }
            i += 1
        } while true
    }
    return (tables, aliases, ends)
}
