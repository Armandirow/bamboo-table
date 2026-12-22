import BambooCore
import Foundation

/// How one result shows a table: which columns, and which of them identify a row.
public struct TableShape: Equatable, Sendable {
    public var database: String
    public var table: String
    /// The table's column behind each result column.
    public var columns: [String]
    public var key: [Int]
    public var editable: [Bool]

    public init(database: String, table: String, columns: [String], key: [Int], editable: [Bool]) {
        self.database = database
        self.table = table
        self.columns = columns
        self.key = key
        self.editable = editable
    }

    public init?(_ result: QueryResult) {
        guard case .editable(let database, let table, let key, let editable) = result.target else { return nil }
        self.init(database: database, table: table, columns: result.columns.map { $0.source?.column ?? $0.name },
                  key: key.map(Int.init), editable: editable)
    }

    /// The values that name this row, if it can be named.
    func identity(of cells: [Cell]) -> [ColumnValue]? {
        let values = key.compactMap { index -> ColumnValue? in
            guard case .text(let value, false) = cells[index] else { return nil }
            return ColumnValue(column: columns[index], value: value)
        }
        return values.count == key.count && !values.isEmpty ? values : nil
    }

    /// Whether the cell can be given a new value without losing part of the old one.
    public func canEdit(_ cells: [Cell], column: Int) -> Bool {
        guard editable[column], identity(of: cells) != nil else { return false }
        switch cells[column] {
        case .null, .text(_, false): return true
        case .text(_, true), .binary: return false
        }
    }
}

public enum EditRow: Equatable, Sendable {
    case existing([Cell])
    case draft(Int)
}

/// Changes to one table that have not been written yet, found again by key.
public struct EditBuffer: Equatable, Sendable {
    struct Entry: Equatable, Sendable {
        var key: [ColumnValue]
        /// What the edited columns held when first edited, in edit order.
        var old: [ColumnValue] = []
        var new: [ColumnValue] = []
        /// Set when the row is to be deleted: everything it held.
        var deleted: [ColumnValue]?
    }

    public struct Draft: Equatable, Sendable {
        public let id: Int
        /// Columns the user gave a value; the others get the table's default.
        public var values: [ColumnValue] = []
    }

    public let database: String
    public let table: String
    private(set) var entries: [Entry] = []
    public private(set) var drafts: [Draft] = []
    private var lastDraft = 0

    public init(database: String, table: String) {
        self.database = database
        self.table = table
    }

    public var changes: [RowChange] {
        entries.map(change) + drafts.map { .insert(database: database, table: table, values: $0.values) }
    }

    public var isEmpty: Bool { entries.isEmpty && drafts.isEmpty }

    private func change(_ entry: Entry) -> RowChange {
        if let old = entry.deleted {
            return .delete(database: database, table: table, key: entry.key, old: old)
        }
        return .update(database: database, table: table, key: entry.key, old: entry.old, new: entry.new)
    }

    /// The pending change of one existing row.
    func change(for key: [ColumnValue]) -> RowChange? {
        entries.first { Self.same($0.key, key) }.map(change)
    }

    private static func same(_ a: [ColumnValue], _ b: [ColumnValue]) -> Bool { Set(a) == Set(b) }

    private func index(of cells: [Cell], in shape: TableShape) -> Int? {
        guard let key = shape.identity(of: cells) else { return nil }
        return entries.firstIndex { Self.same($0.key, key) }
    }

    private static func text(_ cell: Cell) -> String? {
        if case .text(let value, _) = cell { value } else { nil }
    }

    public mutating func set(row: EditRow, column: Int, value: String?, in shape: TableShape) {
        let name = shape.columns[column]
        switch row {
        case .draft(let id):
            guard shape.editable[column], let i = drafts.firstIndex(where: { $0.id == id }) else { return }
            drafts[i].values.removeAll { $0.column == name }
            drafts[i].values.append(ColumnValue(column: name, value: value))
        case .existing(let cells):
            guard shape.canEdit(cells, column: column), let key = shape.identity(of: cells) else { return }
            var entry = index(of: cells, in: shape).map { entries[$0] } ?? Entry(key: key)
            guard entry.deleted == nil else { return }
            let original = entry.old.first { $0.column == name }?.value ?? Self.text(cells[column])
            if let at = entry.new.firstIndex(where: { $0.column == name }) {
                if value == original {
                    entry.new.remove(at: at)
                    entry.old.removeAll { $0.column == name }
                } else {
                    entry.new[at].value = value
                }
            } else if value != original {
                entry.old.append(ColumnValue(column: name, value: original))
                entry.new.append(ColumnValue(column: name, value: value))
            }
            store(entry)
        }
    }

    private mutating func store(_ entry: Entry) {
        let keep = entry.deleted != nil || !entry.new.isEmpty
        if let i = entries.firstIndex(where: { Self.same($0.key, entry.key) }) {
            if keep { entries[i] = entry } else { entries.remove(at: i) }
        } else if keep {
            entries.append(entry)
        }
    }

    public mutating func addRow() {
        lastDraft += 1
        drafts.append(Draft(id: lastDraft))
    }

    public mutating func delete(rows: [EditRow], in shape: TableShape) {
        for row in rows {
            switch row {
            case .draft(let id):
                drafts.removeAll { $0.id == id }
            case .existing(let cells):
                guard let key = shape.identity(of: cells) else { continue }
                var entry = index(of: cells, in: shape).map { entries[$0] } ?? Entry(key: key)
                entry.deleted = shape.columns.indices.compactMap { column in
                    guard shape.canEdit(cells, column: column) else { return nil }
                    let name = shape.columns[column]
                    let value = entry.old.first { $0.column == name }.map(\.value) ?? Self.text(cells[column])
                    return ColumnValue(column: name, value: value)
                }
                entry.old = []
                entry.new = []
                store(entry)
            }
        }
    }

    public mutating func discard() {
        entries = []
        drafts = []
    }

    /// The pending value of a cell, if it has one: `.some(nil)` is a pending NULL.
    public func pending(row: EditRow, column: Int, in shape: TableShape) -> String?? {
        let name = shape.columns[column]
        let value: ColumnValue? = switch row {
        case .draft(let id): drafts.first { $0.id == id }?.values.first { $0.column == name }
        case .existing(let cells): index(of: cells, in: shape).flatMap { entries[$0].new.first { $0.column == name } }
        }
        return value.map(\.value)
    }

    public func isDeleted(row: EditRow, in shape: TableShape) -> Bool {
        guard case .existing(let cells) = row, let i = index(of: cells, in: shape) else { return false }
        return entries[i].deleted != nil
    }

    /// Takes out what was written; edits made meanwhile stay pending.
    mutating func applied(_ change: RowChange) {
        switch change {
        case .insert(_, _, let values):
            if let i = drafts.firstIndex(where: { $0.values == values }) { drafts.remove(at: i) }
        case .delete(_, _, let key, _):
            entries.removeAll { Self.same($0.key, key) }
        case .update(_, _, let key, _, let new):
            guard let i = entries.firstIndex(where: { Self.same($0.key, key) }) else { return }
            var entry = entries.remove(at: i)
            for written in new {
                if let at = entry.new.firstIndex(where: { $0.column == written.column }), entry.new[at] == written {
                    entry.new.remove(at: at)
                    entry.old.removeAll { $0.column == written.column }
                } else if let at = entry.old.firstIndex(where: { $0.column == written.column }) {
                    entry.old[at] = written
                }
                if let at = entry.key.firstIndex(where: { $0.column == written.column }) { entry.key[at] = written }
            }
            store(entry)
        }
    }

    /// After a conflict: take what freshly loaded rows hold as the values to replace.
    mutating func rebase(rows: [[Cell]], in shape: TableShape) {
        for cells in rows {
            guard let i = index(of: cells, in: shape) else { continue }
            var entry = entries[i]
            func current(_ old: ColumnValue) -> ColumnValue {
                guard let column = shape.columns.firstIndex(of: old.column) else { return old }
                return ColumnValue(column: old.column, value: Self.text(cells[column]))
            }
            entry.old = entry.old.map(current)
            entry.deleted = entry.deleted.map { $0.map(current) }
            // Edits that are already true on the server are done.
            let done = Set(entry.old).intersection(entry.new).map(\.column)
            entry.old.removeAll { done.contains($0.column) }
            entry.new.removeAll { done.contains($0.column) }
            entries.remove(at: i)
            store(entry)
        }
    }
}
