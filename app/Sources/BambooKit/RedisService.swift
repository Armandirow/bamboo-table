@preconcurrency import BambooCore
import Foundation

/// What a tab needs from a Redis connection. Everything here only reads.
public protocol RedisService: Sendable {
    func scanKeys(pattern: String, cursor: UInt64) async throws -> ScanPage
    func key(_ name: Data) async throws -> KeyDetail?
    func scanQueues(prefix: String, cursor: UInt64) async throws -> QueuePage
    func queueCounts(prefix: String, queue: String) async throws -> [StateCount]
    func jobs(prefix: String, queue: String, state: JobState, offset: Int) async throws -> [JobSummary]
    func job(prefix: String, queue: String, id: String) async throws -> JobDetail?
    func close() async
}

public typealias RedisConnector = @Sendable (RedisConfig) async throws -> any RedisService

/// The real thing, backed by the Rust core.
public struct RustRedis: RedisService {
    private let session: RedisSession

    public static let connect: RedisConnector = { config in
        RustRedis(session: try await RedisSession.connect(config: config))
    }

    public func scanKeys(pattern: String, cursor: UInt64) async throws -> ScanPage {
        try await session.scanKeys(pattern: pattern, cursor: cursor)
    }

    public func key(_ name: Data) async throws -> KeyDetail? {
        try await session.key(name: name)
    }

    public func scanQueues(prefix: String, cursor: UInt64) async throws -> QueuePage {
        try await session.scanQueues(prefix: prefix, cursor: cursor)
    }

    public func queueCounts(prefix: String, queue: String) async throws -> [StateCount] {
        try await session.queueCounts(prefix: prefix, queue: queue)
    }

    public func jobs(prefix: String, queue: String, state: JobState, offset: Int) async throws -> [JobSummary] {
        try await session.jobs(prefix: prefix, queue: queue, state: state, offset: UInt64(offset))
    }

    public func job(prefix: String, queue: String, id: String) async throws -> JobDetail? {
        try await session.job(prefix: prefix, queue: queue, id: id)
    }

    public func close() async { await session.close() }
}

public func redisConfig(_ connection: Connection, password: String?) -> RedisConfig {
    RedisConfig(host: connection.host, port: UInt16(exactly: connection.port) ?? 0, user: connection.user,
                password: password, database: connection.database.flatMap(UInt32.init) ?? 0,
                tls: connection.usesTLS, tunnel: tunnelConfig(connection))
}

func tunnelConfig(_ connection: Connection) -> TunnelConfig? {
    connection.tunnel.map {
        TunnelConfig(host: $0.host, user: $0.user, port: $0.port.flatMap(UInt16.init(exactly:)), configFile: nil)
    }
}
