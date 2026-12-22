import BambooCore
import Testing
@testable import BambooKit

private func text(_ value: String, truncated: Bool = false) -> Cell { .text(value: value, truncated: truncated) }

@Test func nullAndEmptyLookDifferent() {
    #expect(CellDisplay(.null) == CellDisplay(text: "NULL", isPlaceholder: true))
    #expect(CellDisplay(text("")) == CellDisplay(text: "", isPlaceholder: false))
    #expect(CellDisplay(text("NULL")).isPlaceholder == false)
}

@Test func binaryTruncatedAndMultilineAreMarked() {
    #expect(CellDisplay(.binary(bytes: 3)) == CellDisplay(text: "binary, 3 bytes", isPlaceholder: true))
    #expect(CellDisplay(text("abc", truncated: true)).text == "abc…")
    #expect(CellDisplay(text("a\nb\r\nc")).text == "a⏎b⏎c")
}

@Test func tsvEscapesTabsAndNewlines() {
    let rows: [[Cell]] = [[text("a\tb"), text("line1\nline2")], [text("back\\slash"), text("x")]]
    #expect(tsv(rows) == "a\\tb\tline1\\nline2\nback\\\\slash\tx")
}

@Test func tsvCopiesNullAsEmpty() {
    #expect(tsv([[.null, text(""), .binary(bytes: 2)]]) == "\t\t")
}
