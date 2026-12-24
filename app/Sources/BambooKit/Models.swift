import Foundation

public enum Engine: String, Codable, CaseIterable, Sendable {
    case mariadb, clickhouse, redis, elasticsearch

    public var badge: String {
        switch self {
        case .mariadb: "MDB"
        case .clickhouse: "CH"
        case .redis: "RDS"
        case .elasticsearch: "ES"
        }
    }

    public func defaultPort(tls: Bool) -> Int {
        switch self {
        case .mariadb: 3306
        case .clickhouse: tls ? 8443 : 8123
        case .redis: 6379
        case .elasticsearch: 9200
        }
    }
}

public struct ConnectionGroup: Identifiable, Codable, Equatable, Sendable {
    public let id: UUID
    public var name: String
    public var colorHex: String
    public var showsBanner: Bool
    /// What versions before the levels read; `levels` keeps it in step.
    public private(set) var confirmsWrites: Bool
    public var isCollapsed: Bool
    // Optional so that files saved without them still load.
    private var userLevels: ConfirmationLevels?
    private var agentLevels: ConfirmationLevels?

    public init(id: UUID = UUID(), name: String, colorHex: String, showsBanner: Bool = false,
                confirmsWrites: Bool = false, isCollapsed: Bool = false) {
        self.id = id
        self.name = name
        self.colorHex = colorHex
        self.showsBanner = showsBanner
        self.confirmsWrites = confirmsWrites
        self.isCollapsed = isCollapsed
    }

    /// What is asked of the user for their own statements.
    public var levels: ConfirmationLevels {
        get { userLevels ?? ConfirmationLevels(reads: .none, changes: confirmsWrites ? .once : .none) }
        set {
            userLevels = newValue
            confirmsWrites = newValue.changes != .none
        }
    }

    /// The same for what Claude wants to run. Its changes always ask.
    public var agent: ConfirmationLevels {
        get { agentLevels ?? .careful }
        set {
            agentLevels = newValue
            if newValue.changes == .none { agentLevels?.changes = .once }
        }
    }
}

public struct SSHTunnel: Codable, Equatable, Sendable {
    /// May be a `~/.ssh/config` alias.
    public var host: String
    public var user: String?
    public var port: Int?

    public init(host: String, user: String? = nil, port: Int? = nil) {
        self.host = host
        self.user = user
        self.port = port
    }
}

public struct Connection: Identifiable, Codable, Equatable, Sendable {
    public let id: UUID
    public var groupID: UUID
    public var name: String
    public var engine: Engine
    public var host: String
    public var port: Int
    public var user: String?
    public var database: String?
    public var usesTLS: Bool
    public var tunnel: SSHTunnel?
    /// Redis only: what Bull's keys start with, when not `bull`. Optional so that older files load.
    public var queuePrefix: String?
    /// Links, names of codes and traced columns. Optional so that older files load.
    public var hints: DataHints?

    public init(id: UUID = UUID(), groupID: UUID, name: String, engine: Engine, host: String, port: Int,
                user: String? = nil, database: String? = nil, usesTLS: Bool = false, tunnel: SSHTunnel? = nil,
                queuePrefix: String? = nil, hints: DataHints? = nil) {
        self.id = id
        self.groupID = groupID
        self.name = name
        self.engine = engine
        self.host = host
        self.port = port
        self.user = user
        self.database = database
        self.usesTLS = usesTLS
        self.tunnel = tunnel
        self.queuePrefix = queuePrefix
        self.hints = hints
    }

    /// Whether a connection opened with one still serves the other: hints only change what is shown.
    public func connectsLike(_ other: Connection) -> Bool {
        var (own, other) = (self, other)
        (own.hints, other.hints) = (nil, nil)
        return own == other
    }
}

/// Which part of a table tab is showing.
public enum ViewMode: String, Codable, CaseIterable, Sendable {
    case structure, content, query
}

public struct WorkspaceTab: Identifiable, Codable, Equatable, Sendable {
    public let id: UUID
    public let connectionID: UUID
    public var title: String
    public var text: String
    // Optional so that files saved without them still load.
    public var database: String?
    public var table: String?
    public var mode: ViewMode?

    public init(id: UUID = UUID(), connectionID: UUID, title: String, text: String = "") {
        self.id = id
        self.connectionID = connectionID
        self.title = title
        self.text = text
    }
}
