import Foundation

/// A connection as typed into the editor.
public struct ConnectionDraft: Equatable, Sendable {
    private let id: UUID
    public var groupID: UUID
    public var name = ""
    public private(set) var engine = Engine.mariadb
    public var host = ""
    public var port = String(Engine.mariadb.defaultPort(tls: false))
    public var user = ""
    public var database = ""
    public var queuePrefix = ""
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
        return errors
    }

    public var portValue: Int? { Self.portNumber(port) }

    public func connection() -> Connection? {
        guard errors.isEmpty, let port = portValue else { return nil }
        let tunnel = usesTunnel
            ? SSHTunnel(host: trimmed(tunnelHost), user: optional(tunnelUser), port: Self.portNumber(tunnelPort))
            : nil
        return Connection(id: id, groupID: groupID, name: trimmed(name), engine: engine, host: trimmed(host),
                          port: port, user: optional(user), database: optional(database), usesTLS: usesTLS,
                          tunnel: tunnel, queuePrefix: engine == .redis ? optional(queuePrefix) : nil)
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
