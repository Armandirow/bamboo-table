import Foundation
import Network
import Synchronization

/// A tool Claude may call. Every parameter is a required string.
public struct ClaudeTool: Sendable {
    public let name: String
    public let description: String
    /// Parameter names and what each is.
    public let parameters: [String: String]
}

public struct ToolReply: Sendable {
    public let text: String
    public let isError: Bool
}

public typealias ToolCall = @Sendable (String, [String: String]) async -> ToolReply

/// The answer to one Model Context Protocol message; nil for a notification.
func mcpReply(_ body: Data, tools: [ClaudeTool], call: ToolCall) async -> Data? {
    guard let message = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any], let id = message["id"]
    else { return nil }
    let parameters = message["params"] as? [String: Any] ?? [:]
    var answer: [String: Any] = ["jsonrpc": "2.0", "id": id]
    switch message["method"] as? String {
    case "initialize":
        answer["result"] = ["protocolVersion": parameters["protocolVersion"] as? String ?? "2025-06-18",
                            "capabilities": ["tools": [String: Any]()],
                            "serverInfo": ["name": "bamboo", "version": "1"]] as [String: Any]
    case "ping":
        answer["result"] = [String: Any]()
    case "tools/list":
        answer["result"] = ["tools": tools.map { tool in
            ["name": tool.name, "description": tool.description,
             "inputSchema": ["type": "object",
                             "properties": tool.parameters.mapValues { ["type": "string", "description": $0] },
                             "required": tool.parameters.keys.sorted()] as [String: Any]] as [String: Any]
        }]
    case "tools/call":
        let arguments = (parameters["arguments"] as? [String: Any] ?? [:]).compactMapValues { $0 as? String }
        let reply = await call(parameters["name"] as? String ?? "", arguments)
        answer["result"] = ["content": [["type": "text", "text": reply.text]], "isError": reply.isError]
    default:
        answer["error"] = ["code": -32601, "message": "Method not found"] as [String: Any]
    }
    return try? JSONSerialization.data(withJSONObject: answer)
}

/// The tools over HTTP, for this Mac only and only to who holds the token.
final class MCPServer: Sendable {
    let url: URL
    let token: String
    private let listener: NWListener

    private init(listener: NWListener, port: UInt16, token: String) {
        self.listener = listener
        self.token = token
        url = URL(string: "http://127.0.0.1:\(port)/mcp")!
    }

    static func start(tools: [ClaudeTool], call: @escaping ToolCall) async throws -> MCPServer {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        let listener = try NWListener(using: parameters)
        let token = UUID().uuidString + UUID().uuidString
        listener.newConnectionHandler = { connection in
            connection.start(queue: .global())
            serve(connection, received: Data(), token: token, tools: tools, call: call)
        }
        let port: UInt16 = try await withCheckedThrowingContinuation { continuation in
            let resumed = Mutex(false)
            listener.stateUpdateHandler = { state in
                let result: Result<UInt16, any Error>
                switch state {
                case .ready: result = .success(listener.port?.rawValue ?? 0)
                case .failed(let error): result = .failure(error)
                default: return
                }
                let first = resumed.withLock { done in defer { done = true }; return !done }
                if first { continuation.resume(with: result) }
            }
            listener.start(queue: .global())
        }
        return MCPServer(listener: listener, port: port, token: token)
    }

    func stop() { listener.cancel() }
}

/// Reads one request, answers it and closes.
private func serve(_ connection: NWConnection, received: Data, token: String, tools: [ClaudeTool],
                   call: @escaping ToolCall) {
    connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { data, _, finished, error in
        let received = received + (data ?? Data())
        guard received.count < 4_000_000, error == nil else { return connection.cancel() }
        guard let end = received.range(of: Data("\r\n\r\n".utf8)) else {
            if finished { return connection.cancel() }
            return serve(connection, received: received, token: token, tools: tools, call: call)
        }
        let head = String(decoding: received[..<end.lowerBound], as: UTF8.self).components(separatedBy: "\r\n")
        var headers: [String: String] = [:]
        for line in head.dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { continue }
            headers[line[..<colon].lowercased()] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }
        let body = received[end.upperBound...]
        if body.count < Int(headers["content-length"] ?? "0") ?? 0 {
            if finished { return connection.cancel() }
            return serve(connection, received: received, token: token, tools: tools, call: call)
        }
        let answer: @Sendable (String, Data) -> Void = { status, body in
            let head = "HTTP/1.1 \(status)\r\nContent-Type: application/json\r\nContent-Length: \(body.count)\r\nConnection: close\r\n\r\n"
            connection.send(content: Data(head.utf8) + body, completion: .contentProcessed { _ in connection.cancel() })
        }
        guard headers["authorization"] == "Bearer \(token)" else { return answer("401 Unauthorized", Data()) }
        guard head.first?.hasPrefix("POST ") == true else { return answer("405 Method Not Allowed", Data()) }
        let message = Data(body)
        Task {
            if let reply = await mcpReply(message, tools: tools, call: call) {
                answer("200 OK", reply)
            } else {
                answer("202 Accepted", Data())
            }
        }
    }
}
