@preconcurrency import BambooCore
import Foundation

/// A folder of keys, or one key.
public struct KeyNode: Identifiable, Sendable {
    public let id: String
    public let label: String
    /// Nil for a folder.
    public let key: Data?
    public var children: [KeyNode]?
    /// Keys inside, 1 for a key.
    public var count: Int
}

/// Folders split on ":", folders first, then by name.
public func keyTree(_ keys: [Data]) -> [KeyNode] {
    nodes(keys.map { (parts: String(decoding: $0, as: UTF8.self).split(separator: ":", omittingEmptySubsequences: false)
        .map(String.init), key: $0) }, depth: 0, path: "")
}

private func nodes(_ entries: [(parts: [String], key: Data)], depth: Int, path: String) -> [KeyNode] {
    var folders: [String: [(parts: [String], key: Data)]] = [:]
    var leaves: [KeyNode] = []
    for entry in entries {
        let label = entry.parts[depth]
        if entry.parts.count == depth + 1 {
            // The bytes tell apart keys that look alike.
            leaves.append(KeyNode(id: "key " + entry.key.base64EncodedString(), label: label, key: entry.key, count: 1))
        } else {
            folders[label, default: []].append(entry)
        }
    }
    let inside = folders.map { label, entries in
        let path = path + label + ":"
        return KeyNode(id: "folder " + path, label: label, key: nil,
                       children: nodes(entries, depth: depth + 1, path: path), count: entries.count)
    }
    let byName: (KeyNode, KeyNode) -> Bool = { $0.label.localizedStandardCompare($1.label) == .orderedAscending }
    return inside.sorted(by: byName) + leaves.sorted(by: byName)
}

/// The text of a JSON object or array, indented. Nothing is re-encoded, so numbers and order stay.
public func indentedJSON(_ text: String) -> String? {
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard trimmed.first == "{" || trimmed.first == "[",
          (try? JSONSerialization.jsonObject(with: Data(trimmed.utf8))) != nil else { return nil }
    var out = String.UnicodeScalarView()
    var depth = 0
    var inString = false, escaped = false
    /// A bracket was just opened; the line break waits to see whether it closes again.
    var opened = false
    func newline() {
        out.append("\n")
        out.append(contentsOf: String(repeating: "  ", count: depth).unicodeScalars)
    }
    for scalar in trimmed.unicodeScalars {
        if inString {
            out.append(scalar)
            if escaped { escaped = false } else if scalar == "\\" { escaped = true } else if scalar == "\"" { inString = false }
            continue
        }
        if scalar.properties.isWhitespace { continue }
        if scalar == "}" || scalar == "]" {
            depth -= 1
            if !opened { newline() }
            opened = false
            out.append(scalar)
            continue
        }
        if opened { newline(); opened = false }
        out.append(scalar)
        switch scalar {
        case "{", "[": depth += 1; opened = true
        case ",": newline()
        case ":": out.append(" ")
        case "\"": inString = true
        default: break
        }
    }
    return String(out)
}

private func quoted(_ text: String) -> String {
    let encoder = JSONEncoder()
    encoder.outputFormatting = .withoutEscapingSlashes
    // A string always encodes.
    return (try? String(decoding: encoder.encode(text), as: UTF8.self)) ?? "\"\""
}

/// Text that is JSON stays as it is, anything else becomes a string.
private func value(_ text: String) -> String {
    let isJSON = (try? JSONSerialization.jsonObject(with: Data(text.utf8), options: .fragmentsAllowed)) != nil
    return isJSON ? text : quoted(text)
}

private func object(_ members: [(String, String)]) -> String {
    "{" + members.map { "\(quoted($0.0)):\($0.1)" }.joined(separator: ",") + "}"
}

private func array(_ items: [String]) -> String { "[" + items.joined(separator: ",") + "]" }

public func copyJSON(_ job: JobDetail) -> String {
    var members = [("id", quoted(job.summary.id)), ("name", quoted(job.summary.name)),
                   ("attempts", String(job.summary.attempts))]
    let texts = [("data", job.data), ("options", job.options), ("progress", job.progress),
                 ("returnValue", job.returnValue), ("failedReason", job.failure), ("stacktrace", job.stacktrace)]
    members += texts.filter { !$0.1.text.isEmpty }.map { ($0.0, value($0.1.text)) }
    let times = [("created", job.summary.createdMs), ("processed", job.processedMs),
                 ("finished", job.summary.finishedMs), ("delayedUntil", job.summary.delayedUntilMs)]
    members += times.compactMap { name, ms in
        ms.map { (name, quoted(Date(timeIntervalSince1970: Double($0) / 1000).formatted(.iso8601))) }
    }
    let text = object(members)
    return indentedJSON(text) ?? text
}

/// A string's value as it is; anything else as JSON.
public func copyText(_ detail: KeyDetail) -> String {
    let fields = { (fields: [RedisField]) in object(fields.map { ($0.name.text, quoted($0.value.text)) }) }
    let json: String
    switch detail.value {
    case .text(let value): return value.text
    case .fields(let found): json = fields(found)
    case .items(let items): json = array(items.map { quoted($0.text) })
    case .scored(let items):
        json = array(items.map { object([("member", quoted($0.member.text)), ("score", String($0.score))]) })
    case .entries(let entries):
        json = array(entries.map { object([("id", quoted($0.id)), ("fields", fields($0.fields))]) })
    case .unsupported: return ""
    }
    return indentedJSON(json) ?? json
}
