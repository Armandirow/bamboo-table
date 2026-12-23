import Foundation
import Synchronization

/// A running Claude Code, spoken to one JSON line at a time.
public protocol ClaudeProcess: Sendable {
    func write(_ line: String)
    /// Ends when the process does.
    var lines: AsyncStream<String> { get }
    /// The last of what it said on its error output.
    var errors: String { get }
    func terminate()
}

/// Starts Claude Code with the app's tool server and instructions.
public typealias ClaudeLauncher = @Sendable (_ toolURL: URL, _ token: String, _ systemPrompt: String) throws -> any ClaudeProcess

public enum ClaudeEvent: Equatable, Sendable {
    case textStarted
    case text(String)
    case done(error: String?)
}

/// What one line of `--output-format stream-json` says that the panel shows.
func claudeEvent(_ line: String) -> ClaudeEvent? {
    guard let message = (try? JSONSerialization.jsonObject(with: Data(line.utf8))) as? [String: Any] else { return nil }
    switch message["type"] as? String {
    case "stream_event":
        let event = message["event"] as? [String: Any]
        switch event?["type"] as? String {
        case "content_block_start":
            return (event?["content_block"] as? [String: Any])?["type"] as? String == "text" ? .textStarted : nil
        case "content_block_delta":
            return ((event?["delta"] as? [String: Any])?["text"] as? String).map(ClaudeEvent.text)
        default:
            return nil
        }
    case "result":
        guard message["is_error"] as? Bool == true else { return .done(error: nil) }
        return .done(error: message["result"] as? String ?? "Claude could not finish.")
    default:
        return nil
    }
}

/// No built-in tools, none of the user's settings, hooks or other servers, and nothing saved.
func claudeArguments(mcpConfig: String, systemPrompt: String) -> [String] {
    ["-p", "--input-format", "stream-json", "--output-format", "stream-json", "--verbose", "--include-partial-messages",
     "--tools", "", "--setting-sources", "", "--strict-mcp-config", "--mcp-config", mcpConfig,
     "--allowedTools", "mcp__bamboo", "--disable-slash-commands", "--no-session-persistence",
     "--system-prompt", systemPrompt]
}

/// Where the tools are. A call may wait for the user's Run, and a query for minutes, so it gets an hour
/// instead of Claude Code's one minute.
func claudeToolConfig(url: URL, token: String) throws -> Data {
    let server: [String: Any] = ["type": "http", "url": url.absoluteString, "timeout": 3_600_000,
                                 "headers": ["Authorization": "Bearer \(token)"]]
    return try JSONSerialization.data(withJSONObject: ["mcpServers": ["bamboo": server]])
}

/// The user's sign-in, never an API key that happens to be set, nor the marks of a Claude Code we run inside.
func claudeEnvironment(_ current: [String: String]) -> [String: String] {
    var environment = current.filter { name, _ in
        name == "CLAUDE_CONFIG_DIR" || !(name.hasPrefix("CLAUDE") || name.hasPrefix("ANTHROPIC_"))
    }
    let home = current["HOME"] ?? NSHomeDirectory()
    environment["PATH"] = "\(home)/.local/bin:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
    return environment
}

/// The `claude` installed on this Mac.
public final class RealClaude: ClaudeProcess {
    public let lines: AsyncStream<String>
    private let process: Process
    private let input: FileHandle
    private let config: URL
    private let said = Mutex("")

    public static let launch: ClaudeLauncher = { url, token, prompt in
        try RealClaude(toolURL: url, token: token, systemPrompt: prompt)
    }

    private static func executable() throws -> URL {
        let paths = ["\(NSHomeDirectory())/.local/bin/claude", "/opt/homebrew/bin/claude", "/usr/local/bin/claude"]
        guard let path = paths.first(where: FileManager.default.isExecutableFile) else {
            throw CocoaError(.fileNoSuchFile, userInfo: [NSLocalizedDescriptionKey:
                "Claude Code is not installed. Install it, run `claude` once in Terminal to sign in, then try again."])
        }
        return URL(fileURLWithPath: path)
    }

    private init(toolURL: URL, token: String, systemPrompt: String) throws {
        // A folder of its own: no project instructions to pick up.
        let folder = URL.applicationSupportDirectory.appending(path: "BambooTable/claude")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        // In a file only the user can read: arguments can be seen by others.
        config = folder.appending(path: "tools-\(UUID().uuidString).json")
        guard FileManager.default.createFile(atPath: config.path,
                                             contents: try claudeToolConfig(url: toolURL, token: token),
                                             attributes: [.posixPermissions: 0o600])
        else { throw CocoaError(.fileWriteUnknown) }

        process = Process()
        process.executableURL = try Self.executable()
        process.arguments = claudeArguments(mcpConfig: config.path, systemPrompt: systemPrompt)
        process.environment = claudeEnvironment(ProcessInfo.processInfo.environment)
        process.currentDirectoryURL = folder
        let (stdin, stdout, stderr) = (Pipe(), Pipe(), Pipe())
        (process.standardInput, process.standardOutput, process.standardError) = (stdin, stdout, stderr)
        input = stdin.fileHandleForWriting
        // Writing to a process that has ended must fail, not kill the app.
        _ = fcntl(input.fileDescriptor, F_SETNOSIGPIPE, 1)

        let (lines, continuation) = AsyncStream.makeStream(of: String.self)
        self.lines = lines
        let output = stdout.fileHandleForReading
        let partial = Mutex(Data())
        output.readabilityHandler = { handle in
            let data = handle.availableData
            guard !data.isEmpty else {
                handle.readabilityHandler = nil
                return continuation.finish()
            }
            partial.withLock { buffer in
                buffer.append(data)
                while let end = buffer.firstIndex(of: 10) {
                    continuation.yield(String(decoding: buffer[..<end], as: UTF8.self))
                    buffer.removeSubrange(...end)
                }
            }
        }
        stderr.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard !data.isEmpty else { return handle.readabilityHandler = nil }
            self?.said.withLock { $0 = String(($0 + String(decoding: data, as: UTF8.self)).suffix(600)) }
        }
        try process.run()
    }

    public var errors: String { said.withLock { $0.trimmingCharacters(in: .whitespacesAndNewlines) } }

    public func write(_ line: String) {
        try? input.write(contentsOf: Data((line + "\n").utf8))
    }

    public func terminate() {
        try? input.close()
        if process.isRunning { process.terminate() }
        try? FileManager.default.removeItem(at: config)
    }
}
