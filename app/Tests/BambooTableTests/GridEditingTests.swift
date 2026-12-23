import AppKit
import BambooCore
import BambooKit
import Testing
@testable import BambooTable

/// A grid in a window that is never shown, driven the way the keyboard drives it.
@MainActor private final class Harness {
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 300), styleMask: [.titled],
                          backing: .buffered, defer: false)
    let coordinator: GridCoordinator
    var sets: [(EditRow, Int, String?)] = []
    var deleted: [[EditRow]] = []
    var table: GridTableView { coordinator.table! }

    static func text(_ v: String) -> Cell { .text(value: v, truncated: false) }
    static let rows: [[Cell]] = [[text("1"), text("one"), .null], [text("2"), text("two"), text("x")]]

    private func grid(_ rows: [[Cell]]) -> DataGrid {
        let result = QueryResult(
            columns: ["id", "name", "note"].map { ResultColumn(name: $0, typeName: "var_string", source: nil) },
            rows: rows, capped: false, affectedRows: 0, elapsedMs: 1,
            target: .editable(database: "d", table: "t", key: [0], editable: [true, true, true]))
        return DataGrid(result: result, editing: GridEditing(
            shape: TableShape(result)!, buffer: EditBuffer(database: "d", table: "t"), showsDrafts: false,
            set: { [unowned self] in sets.append(($0, $1, $2)) },
            delete: { [unowned self] in deleted.append($0) }))
    }

    init() {
        coordinator = GridCoordinator(DataGrid(result: QueryResult(
            columns: [], rows: [], capped: false, affectedRows: 0, elapsedMs: 0, target: .readOnly(reason: ""))))
        let scroll = DataGrid.makeScrollView(coordinator)
        scroll.frame = window.contentLayoutRect
        window.contentView!.addSubview(scroll)
        coordinator.update(to: grid(Self.rows))
        window.layoutIfNeeded()
    }

    func reload(_ rows: [[Cell]], notify: (@MainActor (String) -> Void)? = nil) {
        var next = grid(rows)
        next.notify = notify
        coordinator.update(to: next)
    }

    func restyle(_ theme: Theme) {
        var next = grid(Self.rows)
        next.theme = theme
        coordinator.update(to: next)
    }

    var editor: NSTextView? { window.firstResponder as? NSTextView }

    func type(_ text: String) { editor!.insertText(text, replacementRange: editor!.selectedRange()) }
    func press(_ command: Selector) { editor!.doCommand(by: command) }
}

private let enter = #selector(NSResponder.insertNewline(_:))
private let tab = #selector(NSResponder.insertTab(_:))
private let escape = #selector(NSResponder.cancelOperation(_:))
@MainActor private func row(_ i: Int) -> EditRow { .existing(Harness.rows[i]) }

@Test @MainActor func enterAppliesTheCell() async {
    let grid = Harness()
    grid.coordinator.beginEditing(row: 0, column: 1)
    #expect(grid.editor?.string == "one")
    grid.type("uno")
    grid.press(enter)
    #expect(grid.sets.count == 1 && grid.sets[0] == (row(0), 1, "uno"))
    #expect(grid.editor == nil)
}

@Test @MainActor func escapeDropsTheEdit() async {
    let grid = Harness()
    grid.coordinator.beginEditing(row: 0, column: 1)
    grid.type("uno")
    grid.press(escape)
    #expect(grid.sets.isEmpty && grid.editor == nil)
}

@Test @MainActor func tabAppliesAndEditsTheNextCell() async throws {
    let grid = Harness()
    grid.coordinator.beginEditing(row: 1, column: 1)
    grid.type("deux")
    grid.press(tab)
    try await Task.sleep(for: .milliseconds(50))
    #expect(grid.sets.count == 1 && grid.editor?.string == "x")
}

@Test @MainActor func clickingAwayAppliesTheCell() async {
    let grid = Harness()
    grid.coordinator.beginEditing(row: 0, column: 1)
    grid.type("uno")
    grid.window.makeFirstResponder(nil)
    #expect(grid.sets.count == 1)
}

@Test @MainActor func untouchedNullStaysNull() async {
    let grid = Harness()
    grid.coordinator.beginEditing(row: 0, column: 2)
    grid.press(enter)
    #expect(grid.sets.isEmpty)
}

@Test @MainActor func rowsMovingWhileTypingKeepTheEditOnItsRow() async throws {
    let grid = Harness()
    grid.coordinator.beginEditing(row: 0, column: 1)
    grid.type("uno")
    grid.reload(Harness.rows.reversed())
    #expect(grid.editor?.string == "uno")
    grid.press(enter)
    #expect(grid.sets.count == 1 && grid.sets[0] == (row(0), 1, "uno"))
}

@Test @MainActor func deleteKeyDeletesTheSelectedRows() async {
    let grid = Harness()
    grid.table.selectRowIndexes([0, 1], byExtendingSelection: false)
    grid.coordinator.deleteSelection()
    #expect(grid.deleted == [[row(0), row(1)]])
}

private final class StaleClickTable: GridTableView {
    override var clickedRow: Int { 1 }
}

@Test @MainActor func deleteKeyIgnoresARowClickedEarlier() async {
    let grid = Harness()
    let stale = StaleClickTable()
    stale.dataSource = grid.coordinator
    grid.coordinator.table = stale
    stale.reloadData()
    stale.selectRowIndexes([0], byExtendingSelection: false)
    grid.coordinator.deleteSelection()
    #expect(grid.deleted == [[row(0)]])
}

@Test @MainActor func theSelectionFollowsRowsNotLineNumbers() async {
    let grid = Harness()
    grid.table.selectRowIndexes([0], byExtendingSelection: false)
    grid.reload(Harness.rows.reversed())
    #expect(grid.table.selectedRowIndexes == [1])
    // Another page: what was selected is not there.
    grid.reload([[Harness.text("7"), Harness.text("seven"), .null]])
    #expect(grid.table.selectedRowIndexes.isEmpty)
}

@Test @MainActor func longValuesStayOnOneLine() async throws {
    let grid = Harness()
    let cell = try #require(grid.table.view(atColumn: 1, row: 0, makeIfNecessary: true) as? NSTableCellView)
    let text = try #require(cell.textField?.attributedStringValue)
    let style = text.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle
    #expect(style?.lineBreakMode == .byTruncatingTail)
}

@Test @MainActor func gridTakesTheThemeAndFollowsIt() throws {
    let grid = Harness()
    let night = Theme(dark: true, accentHex: nil), paper = Theme(dark: false, accentHex: nil)
    grid.restyle(night)
    #expect(grid.table.backgroundColor == NSColor(night.background))
    grid.restyle(paper)
    #expect(grid.table.backgroundColor == NSColor(paper.background))
    let cell = try #require(grid.table.view(atColumn: 1, row: 0, makeIfNecessary: true) as? NSTableCellView)
    let drawn = cell.textField?.attributedStringValue.attribute(.foregroundColor, at: 0, effectiveRange: nil)
    #expect(drawn as? NSColor == NSColor(paper.text))
}

@Test @MainActor func selectedRowsAreDrawnInTheGroupColour() throws {
    let grid = Harness()
    let red = Theme(dark: true, accentHex: "#E5534B")
    grid.restyle(red)
    let row = try #require(grid.coordinator.tableView(grid.table, rowViewForRow: 0) as? GridRowView)
    #expect(row.accent == red.accent)
    #expect(grid.table.tableColumns.map(\.title) == ["id", "name", "note"])
}

/// Cell tints make one band across a row only when the cells touch.
@Test @MainActor func cellsLeaveNoGapBetweenThem() {
    #expect(Harness().table.intercellSpacing.width == 0)
}

@Test @MainActor func copyForChatPutsNamedRowsOnThePasteboard() {
    let grid = Harness()
    let pasteboard = NSPasteboard.withUniqueName()
    grid.table.selectRowIndexes([0], byExtendingSelection: false)
    grid.coordinator.copySelection(.chat, to: pasteboard)
    let text = pasteboard.string(forType: .string) ?? ""
    #expect(text.hasPrefix("```\n| id"))
    #expect(text.contains("| name") && text.contains("| one") && !text.contains("two"))
}

@Test @MainActor func copyingACutValueSaysSo() {
    let grid = Harness()
    var notices: [String] = []
    grid.reload([[Harness.text("1"), .text(value: "long", truncated: true), .null]]) { notices.append($0) }
    grid.table.selectRowIndexes([0], byExtendingSelection: false)
    grid.coordinator.copySelection(.json, to: .withUniqueName())
    #expect(notices == ["Some copied values are incomplete: long text is cut off and binary data is left out."])
}

@Test @MainActor func copyWithNothingSelectedLeavesThePasteboardAlone() {
    let grid = Harness()
    let pasteboard = NSPasteboard.withUniqueName()
    pasteboard.setString("before", forType: .string)
    grid.coordinator.copySelection(.chat, to: pasteboard)
    #expect(pasteboard.string(forType: .string) == "before")
}
