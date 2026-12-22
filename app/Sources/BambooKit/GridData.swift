import BambooCore
import Foundation

/// How a cell reads in the grid. Placeholders are drawn dimmed.
public struct CellDisplay: Equatable, Sendable {
    public let text: String
    public let isPlaceholder: Bool

    public init(text: String, isPlaceholder: Bool) {
        self.text = text
        self.isPlaceholder = isPlaceholder
    }

    public init(_ cell: Cell) {
        switch cell {
        case .null:
            self.init(text: "NULL", isPlaceholder: true)
        case .binary(let bytes):
            self.init(text: "binary, \(bytes) bytes", isPlaceholder: true)
        case .text(let value, let truncated):
            let line = value.replacingOccurrences(of: "\r\n", with: "⏎").replacingOccurrences(of: "\n", with: "⏎")
            self.init(text: truncated ? line + "…" : line, isPlaceholder: false)
        }
    }
}

/// Tab-separated rows for the clipboard. NULL and binary values copy as empty.
public func tsv(_ rows: [[Cell]]) -> String {
    rows.map { row in
        row.map { cell in
            guard case .text(let value, _) = cell else { return "" }
            return value
                .replacingOccurrences(of: "\\", with: "\\\\")
                .replacingOccurrences(of: "\t", with: "\\t")
                .replacingOccurrences(of: "\r", with: "\\r")
                .replacingOccurrences(of: "\n", with: "\\n")
        }
        .joined(separator: "\t")
    }
    .joined(separator: "\n")
}
