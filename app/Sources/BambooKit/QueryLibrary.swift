@preconcurrency import BambooCore
import Foundation

public struct Bookmark: Identifiable, Codable, Equatable, Sendable {
    public let id: UUID
    public var name: String
    public let sql: String
}

/// One connection's bookmarks and history.
public struct SavedQueries: Codable, Equatable, Sendable {
    public var bookmarks: [Bookmark] = []
    /// Newest first.
    public var history: [String] = []

    public init() {}
}

public struct QueryLibrary: Codable, Equatable, Sendable {
    public static let currentVersion = 1
    private static let historyLimit = 100

    public var version = QueryLibrary.currentVersion
    private var connections: [UUID: SavedQueries] = [:]

    public init() {}

    public subscript(connection id: UUID) -> SavedQueries { connections[id] ?? SavedQueries() }

    private mutating func change(_ id: UUID, _ body: (inout SavedQueries) -> Void) {
        var queries = self[connection: id]
        body(&queries)
        connections[id] = queries == SavedQueries() ? nil : queries
    }

    public mutating func record(_ sql: String, connection: UUID) {
        guard !setsPassword(sql: sql) else { return }
        change(connection) {
            $0.history.removeAll { $0 == sql }
            $0.history = Array(([sql] + $0.history).prefix(Self.historyLimit))
        }
    }

    public mutating func bookmark(_ sql: String, name: String, connection: UUID) {
        change(connection) { $0.bookmarks.append(Bookmark(id: UUID(), name: name, sql: sql)) }
    }

    public mutating func rename(_ bookmark: UUID, to name: String, connection: UUID) {
        change(connection) {
            guard let index = $0.bookmarks.firstIndex(where: { $0.id == bookmark }) else { return }
            $0.bookmarks[index].name = name
        }
    }

    public mutating func removeBookmark(_ bookmark: UUID, connection: UUID) {
        change(connection) { $0.bookmarks.removeAll { $0.id == bookmark } }
    }

    public mutating func remove(connection: UUID) {
        connections[connection] = nil
    }
}

/// The library's file, next to the workspace's and treated the same way.
struct QueryLibraryStore {
    let url: URL

    init(beside workspace: URL) {
        url = workspace.deletingPathExtension().appendingPathExtension("queries.json")
    }

    /// `notice` says what went wrong; `canSave` is false when the file must be left alone.
    func load() -> (library: QueryLibrary, canSave: Bool, notice: String?) {
        guard FileManager.default.fileExists(atPath: url.path) else { return (QueryLibrary(), true, nil) }
        do {
            let data = try Data(contentsOf: url)
            struct Header: Decodable { let version: Int }
            let decoder = JSONDecoder()
            if let header = try? decoder.decode(Header.self, from: data), header.version > QueryLibrary.currentVersion {
                return (QueryLibrary(), false,
                        "Your saved queries are from a newer BambooTable. Changes to them will not be saved.")
            }
            if let library = try? decoder.decode(QueryLibrary.self, from: data) { return (library, true, nil) }
            let backup = url.appendingPathExtension("corrupt-\(Int(Date().timeIntervalSince1970 * 1000))")
            try FileManager.default.moveItem(at: url, to: backup)
            return (QueryLibrary(), true,
                    "Your saved queries could not be read. They were kept as \(backup.lastPathComponent).")
        } catch {
            return (QueryLibrary(), false,
                    "Your saved queries could not be opened, so changes to them will not be saved. \(error.localizedDescription)")
        }
    }

    func save(_ library: QueryLibrary) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(library).write(to: url, options: .atomic)
    }
}
