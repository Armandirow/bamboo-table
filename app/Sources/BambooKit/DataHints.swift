import BambooCore
import Foundation

/// A column whose values name rows of another table, for databases that declare no foreign keys.
public struct ColumnLink: Codable, Equatable, Hashable, Sendable {
    /// `userId` for every table, or `orders.userId` for one.
    public var column: String
    public var table: String
    public var key: String
    /// The MariaDB connection holding the table; nil is the link's own.
    public var connectionID: UUID?

    public init(column: String, table: String, key: String = "id", connectionID: UUID? = nil) {
        self.column = column
        self.table = table
        self.key = key
        self.connectionID = connectionID
    }
}

/// What the codes in a column mean.
public struct ValueNames: Codable, Equatable, Sendable {
    /// `status` for every table, or `orders.status` for one.
    public var column: String
    public var names: [String: String]

    public init(column: String, names: [String: String]) {
        self.column = column
        self.names = names
    }
}

/// What the user told about a connection's data. It never changes how the app connects.
public struct DataHints: Codable, Equatable, Sendable {
    public var links: [ColumnLink]
    public var names: [ValueNames]
    /// Columns holding the ids that Trace looks for.
    public var traced: [String]

    public init(links: [ColumnLink] = [], names: [ValueNames] = [], traced: [String] = []) {
        self.links = links
        self.names = names
        self.traced = traced
    }

    public var isEmpty: Bool { links.isEmpty && names.isEmpty && traced.isEmpty }

    public func link(column: String, table: String?) -> ColumnLink? {
        Self.closest(links, \.column, column, table)
    }

    public func names(column: String, table: String?) -> [String: String] {
        Self.closest(names, \.column, column, table)?.names ?? [:]
    }

    public func traces(column: String, table: String?) -> Bool {
        Self.closest(traced, \.self, column, table) != nil
    }

    /// The entry for this table's column, else the one for the column wherever it is.
    private static func closest<T>(_ all: [T], _ name: (T) -> String, _ column: String, _ table: String?) -> T? {
        let own = table.flatMap { table in all.first { same(name($0), "\(table).\(column)") } }
        return own ?? all.first { same(name($0), column) }
    }

    private static func same(_ a: String, _ b: String) -> Bool { a.lowercased() == b.lowercased() }
}

/// `1 = draft, 2 = sent` as codes and names. Nil when a part is not written that way.
public func parseValueNames(_ text: String) -> [String: String]? {
    var names: [String: String] = [:]
    for part in text.split(whereSeparator: { $0 == "," || $0.isNewline }) {
        let part = part.trimmingCharacters(in: .whitespaces)
        if part.isEmpty { continue }
        let sides = part.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
        guard sides.count == 2, !sides[0].isEmpty, !sides[1].isEmpty, names[sides[0]] == nil else { return nil }
        names[sides[0]] = sides[1]
    }
    return names.isEmpty ? nil : names
}

public func valueNamesText(_ names: [String: String]) -> String {
    names.sorted { $0.key.localizedStandardCompare($1.key) == .orderedAscending }
        .map { "\($0.key) = \($0.value)" }.joined(separator: ", ")
}

/// The links a Prisma schema declares, each for its own table: a column of the same name elsewhere
/// may well point to something else.
public func prismaLinks(_ schema: String) -> [ColumnLink] {
    struct Relation { let field: String, model: String, key: String }
    var tables: [String: String] = [:]
    var columns: [String: [String: String]] = [:]
    var relations: [(model: String, Relation)] = []
    var model: String?
    for line in schema.split(whereSeparator: \.isNewline) {
        let line = line.trimmingCharacters(in: .whitespaces)
        if line.hasPrefix("//") { continue }
        if let start = line.firstMatch(of: /^model\s+(\w+)\s*\{/) {
            model = String(start.1)
            tables[String(start.1)] = String(start.1)
        } else if line.hasPrefix("}") {
            model = nil
        } else if let model {
            if let map = line.firstMatch(of: /^@@map\(\s*(?:name:\s*)?"([^"]+)"/) {
                tables[model] = String(map.1)
            } else if let relation = line.firstMatch(of: /^\w+\s+(\w+)\??\s+.*@relation\(.*fields:\s*\[\s*(\w+)\s*\].*references:\s*\[\s*(\w+)\s*\]/) {
                relations.append((model, Relation(field: String(relation.2), model: String(relation.1), key: String(relation.3))))
            } else if let map = line.firstMatch(of: /^(\w+)\s.*[^@]@map\(\s*(?:name:\s*)?"([^"]+)"/) {
                columns[model, default: [:]][String(map.1)] = String(map.2)
            }
        }
    }
    var links: [ColumnLink] = []
    for (model, relation) in relations {
        guard let table = tables[model], let target = tables[relation.model] else { continue }
        let link = ColumnLink(column: "\(table).\(columns[model]?[relation.field] ?? relation.field)", table: target,
                              key: columns[relation.model]?[relation.key] ?? relation.key)
        if !links.contains(where: { $0.column == link.column }) { links.append(link) }
    }
    return links
}
