import BambooCore
import Foundation

/// One value of a row, with what can be said about it.
public struct RowField: Identifiable, Equatable, Sendable {
    public let id: Int
    public let name: String
    /// The table's own column, when the result says which.
    public let column: String
    public let database: String?
    public let table: String?
    public let cell: Cell
    /// The value as an indented JSON document.
    public let json: String?
    /// What the value stands for: a named code, or a number that is a time.
    public let note: String?
    public let link: ColumnLink?
    public let isTraced: Bool
    /// Edited, but not written to the server.
    public let isPending: Bool

    public var text: String? { if case .text(let value, _) = cell { value } else { nil } }
    public var isCut: Bool { if case .text(_, true) = cell { true } else { false } }
}

/// The fields of one row. `table` is where the columns come from when they do not say it themselves.
/// `pending` gives a cell's unwritten value, if it has one.
public func rowFields(columns: [ResultColumn], cells: [Cell], table: String? = nil, hints: DataHints,
                      timeZone: TimeZone = .current, pending: (Int) -> String?? = { _ in nil }) -> [RowField] {
    guard columns.count == cells.count else { return [] }
    return columns.indices.map { index in
        let column = columns[index]
        let name = column.source?.column ?? column.name
        let table = column.source?.table ?? table
        let edited = pending(index)
        let cell: Cell = edited.map { $0.map { .text(value: $0, truncated: false) } ?? .null } ?? cells[index]
        var json: String?, note: String?, link: ColumnLink?, traced = false
        if case .text(let value, let cut) = cell, !cut, !value.isEmpty {
            json = indentedJSON(value)
            note = hints.names(column: name, table: table)[value]
                ?? time(value, column: name).map { written($0, timeZone) }
            link = hints.link(column: name, table: table)
            traced = hints.traces(column: name, table: table)
        }
        return RowField(id: index, name: column.name, column: name, database: column.source?.database, table: table,
                        cell: cell, json: json, note: note, link: link, isTraced: traced, isPending: edited != nil)
    }
}

/// The moment a whole number stands for, in seconds or milliseconds. Only for columns named like a time,
/// as an id can be just as long.
func time(_ value: String, column: String) -> Date? {
    guard value.count == 10 || value.count == 13, let number = Int(value), number > 0,
          column.contains(/(At|On|Date|Time|Timestamp|Ms)$/)
            || column.lowercased().contains(/(^|_)(at|on|date|time|timestamp|ts|ms)$/) else { return nil }
    let seconds = value.count == 13 ? Double(number) / 1000 : Double(number)
    return Date(timeIntervalSince1970: seconds)
}

private func written(_ date: Date, _ zone: TimeZone) -> String {
    var style = Date.FormatStyle(date: .abbreviated, time: .standard)
    style.timeZone = zone
    return date.formatted(style)
}

/// A condition that finds the rows holding a value. Quoted even for numbers, which the server converts.
public func rowFilter(column: String, value: String) -> String {
    "\(mariaName(column)) = \(mariaText(value))"
}

func mariaName(_ name: String) -> String { "`\(name.replacingOccurrences(of: "`", with: "``"))`" }

/// Safe whether or not the server takes a backslash as an escape.
func mariaText(_ value: String) -> String {
    "'\(value.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "'", with: "''"))'"
}
