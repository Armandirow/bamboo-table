import BambooCore
import Foundation

public enum CopyFormat: Sendable {
    case tsv, chat, json, csv
}

private let numericTypes: Set<String> = ["tiny", "short", "int24", "long", "longlong", "float", "double",
                                         "decimal", "newdecimal", "year"]

/// Rows as text for the clipboard. `incomplete` when a value was cut off or is binary.
public func copyText(_ format: CopyFormat, columns: [ResultColumn], rows: [[Cell]]) -> (text: String, incomplete: Bool) {
    let incomplete = rows.joined().contains {
        switch $0 {
        case .binary: true
        case .text(_, let truncated): truncated
        case .null: false
        }
    }
    let text = switch format {
    case .tsv: tsv(rows)
    case .chat: chat(columns.map(\.name), rows)
    case .json: json(columns, rows)
    case .csv: csv(columns.map(\.name), rows)
    }
    return (text, incomplete)
}

private func placeholder(_ bytes: UInt64) -> String { "<binary, \(bytes) bytes>" }

private func chat(_ names: [String], _ rows: [[Cell]]) -> String {
    func clean(_ text: String) -> String {
        text.replacingOccurrences(of: "|", with: "\\|")
            .replacingOccurrences(of: "\r\n", with: "\\n")
            .replacingOccurrences(of: "\n", with: "\\n")
            .replacingOccurrences(of: "\r", with: "\\n")
    }
    let table = [names.map(clean)] + rows.map { row in
        row.map { cell in
            switch cell {
            case .null: "NULL"
            case .binary(let bytes): placeholder(bytes)
            case .text(let value, _): clean(value)
            }
        }
    }
    let widths = names.indices.map { column in table.map { $0[column].count }.max() ?? 0 }
    func line(_ cells: [String]) -> String {
        "| " + zip(cells, widths).map { $0 + String(repeating: " ", count: $1 - $0.count) }.joined(separator: " | ") + " |"
    }
    let rule = "|" + widths.map { String(repeating: "-", count: $0 + 2) }.joined(separator: "|") + "|"
    let body = ([line(table[0]), rule] + table.dropFirst().map(line)).joined(separator: "\n")
    // Longer than any run inside, so that a value cannot close the block.
    var longest = 0, run = 0
    for character in body {
        run = character == "`" ? run + 1 : 0
        longest = max(longest, run)
    }
    let fence = String(repeating: "`", count: max(3, longest + 1))
    return "\(fence)\n\(body)\n\(fence)"
}

private func json(_ columns: [ResultColumn], _ rows: [[Cell]]) -> String {
    let encoder = JSONEncoder()
    encoder.outputFormatting = .withoutEscapingSlashes
    func string(_ value: String) -> String {
        (try? encoder.encode(value)).map { String(decoding: $0, as: UTF8.self) } ?? "\"\""
    }
    var used: Set<String> = []
    let keys = columns.map { column in
        var key = column.name
        var number = 1
        while !used.insert(key).inserted {
            number += 1
            key = "\(column.name)_\(number)"
        }
        return string(key)
    }
    let objects = rows.map { row in
        let fields = zip(keys, zip(columns, row)).map { key, pair in
            let value = switch pair.1 {
            case .null, .binary: "null"
            // Written as the server sent it: a Double would lose digits.
            case .text(let text, _):
                (numericTypes.contains(pair.0.typeName) || isNumericType(pair.0.typeName)) && isJSONNumber(text)
                    ? text : string(text)
            }
            return "\(key): \(value)"
        }
        return "  {\(fields.joined(separator: ", "))}"
    }
    return "[\n\(objects.joined(separator: ",\n"))\n]"
}

private func isJSONNumber(_ text: String) -> Bool {
    text.wholeMatch(of: /-?(0|[1-9][0-9]*)(\.[0-9]+)?([eE][+-]?[0-9]+)?/) != nil
}

private func csv(_ names: [String], _ rows: [[Cell]]) -> String {
    func field(_ value: String) -> String {
        let quoted = value.isEmpty || value.unicodeScalars.contains { ",\"\r\n".unicodeScalars.contains($0) }
        return quoted ? "\"\(value.replacingOccurrences(of: "\"", with: "\"\""))\"" : value
    }
    let lines = [names.map(field)] + rows.map { row in
        row.map { cell in
            switch cell {
            case .null: ""
            case .binary(let bytes): field(placeholder(bytes))
            case .text(let value, _): field(value)
            }
        }
    }
    return lines.map { $0.joined(separator: ",") }.joined(separator: "\n")
}
