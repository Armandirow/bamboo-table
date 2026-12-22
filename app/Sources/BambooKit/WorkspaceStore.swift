import Foundation

public enum LoadOutcome: Sendable {
    case loaded(Workspace)
    case empty
    /// The file could not be read as a workspace and was moved to `backup`.
    case recovered(Workspace, backup: URL)
    /// Written by a newer app. The file was not touched.
    case newerVersion(Int)
}

public struct WorkspaceStore: Sendable {
    public let url: URL

    public init(url: URL) { self.url = url }

    public static var defaultURL: URL {
        URL.applicationSupportDirectory.appendingPathComponent("BambooTable/workspace.json")
    }

    public func load() throws -> LoadOutcome {
        guard FileManager.default.fileExists(atPath: url.path) else { return .empty }
        let data = try Data(contentsOf: url)
        struct Header: Decodable { let version: Int }
        let decoder = JSONDecoder()
        if let header = try? decoder.decode(Header.self, from: data), header.version > Workspace.currentVersion {
            return .newerVersion(header.version)
        }
        if let workspace = try? decoder.decode(Workspace.self, from: data) {
            return .loaded(workspace)
        }
        let stamp = Int(Date().timeIntervalSince1970 * 1000)
        let backup = url.appendingPathExtension("corrupt-\(stamp)")
        try FileManager.default.moveItem(at: url, to: backup)
        return .recovered(Workspace(), backup: backup)
    }

    public func save(_ workspace: Workspace) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(workspace).write(to: url, options: .atomic)
    }
}
