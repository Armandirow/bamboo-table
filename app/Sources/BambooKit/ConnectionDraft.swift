import Foundation

/// A link as typed: `userId`, and `users.id` or just `users`.
public struct LinkDraft: Identifiable, Equatable, Sendable {
    public let id = UUID()
    public var column = ""
    public var target = ""
    public var connectionID: UUID?

    public init(_ link: ColumnLink? = nil) {
        guard let link else { return }
        column = link.column
        target = "\(link.table).\(link.key)"
        connectionID = link.connectionID
    }
}

/// The names of a column's codes as typed: `1 = draft, 2 = sent`.
public struct NamesDraft: Identifiable, Equatable, Sendable {
    public let id = UUID()
    public var column = ""
    public var names = ""

    public init(_ entry: ValueNames? = nil) {
        guard let entry else { return }
        column = entry.column
        names = valueNamesText(entry.names)
    }
}

/// A connection as typed into the editor.
public struct ConnectionDraft: Equatable, Sendable {
    private let id: UUID
    public var connectionID: UUID { id }
    public var groupID: UUID
    public var name = ""
    public private(set) var engine = Engine.mariadb
    public var host = ""
    public var port = String(Engine.mariadb.defaultPort(tls: false))
    public var user = ""
    public var database = ""
    public var queuePrefix = ""
    public var links: [LinkDraft] = []
    public var valueNames: [NamesDraft] = []
    /// Traced columns, separated by commas.
    public var traced = ""
    public private(set) var usesTLS = false
    public var usesTunnel = false
    public var tunnelHost = ""
    public var tunnelUser = ""
    public var tunnelPort = ""

    public init(groupID: UUID) {
        id = UUID()
        self.groupID = groupID
    }

    public init(_ existing: Connection) {
        id = existing.id
        groupID = existing.groupID
        name = existing.name
        engine = existing.engine
        host = existing.host
        port = String(existing.port)
        user = existing.user ?? ""
        database = existing.database ?? ""
        queuePrefix = existing.queuePrefix ?? ""
        links = (existing.hints?.links ?? []).map { LinkDraft($0) }
        valueNames = (existing.hints?.names ?? []).map { NamesDraft($0) }
        traced = (existing.hints?.traced ?? []).joined(separator: ", ")
        usesTLS = existing.usesTLS
        usesTunnel = existing.tunnel != nil
        tunnelHost = existing.tunnel?.host ?? ""
        tunnelUser = existing.tunnel?.user ?? ""
        tunnelPort = existing.tunnel?.port.map(String.init) ?? ""
    }

    public mutating func setEngine(_ new: Engine) {
        let wasDefault = hasDefaultPort
        engine = new
        if wasDefault { resetPort() }
    }

    public mutating func setTLS(_ new: Bool) {
        let wasDefault = hasDefaultPort
        usesTLS = new
        if wasDefault { resetPort() }
    }

    private var hasDefaultPort: Bool { port == String(engine.defaultPort(tls: usesTLS)) }

    private mutating func resetPort() { port = String(engine.defaultPort(tls: usesTLS)) }

    public var errors: [String] {
        var errors: [String] = []
        if trimmed(name).isEmpty { errors.append("Name is required.") }
        if trimmed(host).isEmpty { errors.append("Host is required.") }
        if Self.portNumber(port) == nil { errors.append("Port must be between 1 and 65535.") }
        if engine == .redis, !trimmed(database).isEmpty, UInt32(trimmed(database)) == nil {
            errors.append("Database must be a number.")
        }
        if usesTunnel {
            if trimmed(tunnelHost).isEmpty { errors.append("SSH host is required.") }
            if !trimmed(tunnelPort).isEmpty, Self.portNumber(tunnelPort) == nil {
                errors.append("SSH port must be between 1 and 65535.")
            }
        }
        if takesHints { errors += hintErrors }
        return errors
    }

    /// Links and names are for engines with tables.
    public var takesHints: Bool { engine == .mariadb || engine == .clickhouse }

    private var typedLinks: [LinkDraft] {
        links.filter { !trimmed($0.column).isEmpty || !trimmed($0.target).isEmpty }
    }

    private var typedNames: [NamesDraft] {
        valueNames.filter { !trimmed($0.column).isEmpty || !trimmed($0.names).isEmpty }
    }

    private var hintErrors: [String] {
        var errors: [String] = []
        for link in typedLinks {
            let column = trimmed(link.column)
            if column.isEmpty {
                errors.append("The link to \(trimmed(link.target)) needs a column.")
            } else if Self.target(trimmed(link.target)) == nil {
                errors.append("The link of \(column) needs a table, like users or users.id.")
            } else if engine == .clickhouse, link.connectionID == nil {
                errors.append("Choose the MariaDB connection that \(column) links to.")
            }
        }
        for entry in typedNames {
            if trimmed(entry.column).isEmpty {
                errors.append("The names \(trimmed(entry.names)) need a column.")
            } else if parseValueNames(entry.names) == nil {
                errors.append("Write the names of \(trimmed(entry.column)) like 1 = draft, 2 = sent.")
            }
        }
        for (kind, columns) in [("links", typedLinks.map(\.column)), ("lists of names", typedNames.map(\.column))] {
            var seen: Set<String> = []
            if let twice = columns.map(trimmed).first(where: { !$0.isEmpty && !seen.insert($0.lowercased()).inserted }) {
                errors.append("\(twice) has two \(kind).")
            }
        }
        return errors
    }

    /// `users.id` as a table and its column, `id` when only the table is given.
    private static func target(_ text: String) -> (table: String, key: String)? {
        guard let dot = text.lastIndex(of: ".") else { return text.isEmpty ? nil : (text, "id") }
        let (table, key) = (String(text[..<dot]), String(text[text.index(after: dot)...]))
        return table.isEmpty || key.isEmpty ? nil : (table, key)
    }

    private var hints: DataHints? {
        guard takesHints else { return nil }
        let links = typedLinks.compactMap { link in
            Self.target(trimmed(link.target)).map {
                ColumnLink(column: trimmed(link.column), table: $0.table, key: $0.key,
                           connectionID: link.connectionID == id ? nil : link.connectionID)
            }
        }
        let names = typedNames.compactMap { entry in
            parseValueNames(entry.names).map { ValueNames(column: trimmed(entry.column), names: $0) }
        }
        let columns = traced.split(whereSeparator: { $0 == "," || $0.isWhitespace }).map(String.init)
        let hints = DataHints(links: links, names: names, traced: columns)
        return hints.isEmpty ? nil : hints
    }

    /// Adds the links a Prisma schema declares, but for columns already linked. Returns how many.
    public mutating func importLinks(prisma schema: String) -> Int {
        let known = hints ?? DataHints()
        let new = prismaLinks(schema).filter { link in
            guard let dot = link.column.lastIndex(of: ".") else { return false }
            let column = String(link.column[link.column.index(after: dot)...])
            let current = known.link(column: column, table: String(link.column[..<dot]))
            // One for every table gives way where the schema says otherwise.
            return current == nil || current?.column.contains(".") == false
                && (current?.table != link.table || current?.key != link.key)
        }
        links = typedLinks + new.map { LinkDraft($0) }
        return new.count
    }

    public var portValue: Int? { Self.portNumber(port) }

    public func connection() -> Connection? {
        guard errors.isEmpty, let port = portValue else { return nil }
        let tunnel = usesTunnel
            ? SSHTunnel(host: trimmed(tunnelHost), user: optional(tunnelUser), port: Self.portNumber(tunnelPort))
            : nil
        return Connection(id: id, groupID: groupID, name: trimmed(name), engine: engine, host: trimmed(host),
                          port: port, user: optional(user), database: optional(database), usesTLS: usesTLS,
                          tunnel: tunnel, queuePrefix: engine == .redis ? optional(queuePrefix) : nil, hints: hints)
    }

    private static func portNumber(_ text: String) -> Int? {
        Int(text.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { (1...65535).contains($0) ? $0 : nil }
    }

    private func trimmed(_ text: String) -> String { text.trimmingCharacters(in: .whitespacesAndNewlines) }

    private func optional(_ text: String) -> String? {
        let value = trimmed(text)
        return value.isEmpty ? nil : value
    }
}
