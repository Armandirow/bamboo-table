@preconcurrency import BambooCore
import Foundation

/// What a tab needs from an Elasticsearch server. Everything here only reads.
public protocol ElasticService: Sendable {
    func health() async throws -> String
    func indices() async throws -> [EsIndex]
    func fields(index: String) async throws -> [EsField]
    func search(index: String, query: String, from: Int) async throws -> EsSearch
    func request(method: String, path: String, body: String) async throws -> EsResponse
    func close() async
}

public typealias ElasticConnector = @Sendable (ElasticConfig) async throws -> any ElasticService

/// The real thing, backed by the Rust core.
public struct RustElastic: ElasticService {
    private let session: ElasticSession

    public static let connect: ElasticConnector = { config in
        RustElastic(session: try await ElasticSession.connect(config: config))
    }

    public func health() async throws -> String { try await session.health() }
    public func indices() async throws -> [EsIndex] { try await session.indices() }
    public func fields(index: String) async throws -> [EsField] { try await session.fields(index: index) }

    public func search(index: String, query: String, from: Int) async throws -> EsSearch {
        try await session.search(index: index, query: query, from: UInt64(from))
    }

    public func request(method: String, path: String, body: String) async throws -> EsResponse {
        try await session.request(method: method, path: path, body: body)
    }

    /// HTTP keeps nothing open that needs a goodbye; the tunnel goes with the session.
    public func close() async {}
}

public func elasticConfig(_ connection: Connection, password: String?) -> ElasticConfig {
    ElasticConfig(host: connection.host, port: UInt16(exactly: connection.port) ?? 0, user: connection.user,
                  password: password, tls: connection.usesTLS, tunnel: tunnelConfig(connection))
}

/// A typed request: `GET index/_search` on the first line, the body under it.
/// Blank lines and lines starting with `#` before it are skipped.
public func parseRequest(_ text: String) -> (method: String, path: String, body: String)? {
    // A Windows line ending is one character to Swift, and would not split.
    var lines = text.replacingOccurrences(of: "\r\n", with: "\n")
        .split(separator: "\n", omittingEmptySubsequences: false)
        .drop { line in
            let line = line.trimmingCharacters(in: .whitespaces)
            return line.isEmpty || line.hasPrefix("#") || line.hasPrefix("//")
        }
    guard let first = lines.popFirst() else { return nil }
    let parts = first.split(whereSeparator: \.isWhitespace)
    guard parts.count == 2, ["GET", "POST", "HEAD", "PUT", "DELETE"].contains(parts[0].uppercased()) else { return nil }
    let body = lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    return (parts[0].uppercased(), String(parts[1]), body)
}
