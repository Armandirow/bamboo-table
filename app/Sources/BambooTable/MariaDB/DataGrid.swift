import AppKit
import BambooCore
import BambooKit
import SwiftUI

/// What the grid needs to let rows be changed.
struct GridEditing {
    var shape: TableShape
    var buffer: EditBuffer
    var showsDrafts: Bool
    var set: @MainActor (EditRow, Int, String?) -> Void
    var delete: @MainActor ([EditRow]) -> Void
}

/// The rows of a result in an `NSTableView`, which stays quick with many of them.
struct DataGrid: NSViewRepresentable {
    let result: QueryResult
    var editing: GridEditing?
    var sort: Sort?
    var onSort: (@MainActor (String) -> Void)?
    /// Which page of a table this is; a change starts again at the top.
    var page = 0
    var theme = Theme(dark: true, accentHex: nil)
    /// Told when what was copied is not the whole of the values.
    var notify: (@MainActor (String) -> Void)?
    /// Told the selected row, or nil.
    var onSelect: (@MainActor (Int?) -> Void)?
    /// The row to highlight, for a grid that reports its selection.
    var selected: Int?
    /// Told the row when just one that is on the server is selected, else nil. Follows it when rows move.
    /// The flag says whether the user clicked it.
    var onRow: (@MainActor ([Cell]?, Bool) -> Void)?
    /// Told of a click that leaves one such row selected, even the one that was.
    var onClick: (@MainActor () -> Void)?
    /// A row to select once, by its key.
    var wanted: WantedRow?
    /// What the codes in a column stand for, by column.
    var names: [[String: String]] = []

    var rows: [EditRow] {
        let existing = result.rows.map(EditRow.existing)
        guard let editing, editing.showsDrafts else { return existing }
        return existing + editing.buffer.drafts.map { EditRow.draft($0.id) }
    }

    func makeCoordinator() -> GridCoordinator { GridCoordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        Self.makeScrollView(context.coordinator)
    }

    /// Apart from `makeNSView` so that tests can build the grid.
    @MainActor static func makeScrollView(_ coordinator: GridCoordinator) -> NSScrollView {
        let table = GridTableView()
        table.coordinator = coordinator
        table.dataSource = coordinator
        table.delegate = coordinator
        table.allowsMultipleSelection = true
        table.allowsColumnReordering = false
        table.columnAutoresizingStyle = .noColumnAutoresizing
        table.gridStyleMask = [.solidHorizontalGridLineMask]
        table.rowHeight = 24
        table.intercellSpacing = NSSize(width: 0, height: 1)
        table.headerView = GridHeaderView(frame: NSRect(x: 0, y: 0, width: 0, height: 26))
        table.style = .plain
        table.target = coordinator
        table.doubleAction = #selector(GridCoordinator.doubleClicked)
        table.menu = NSMenu()
        table.menu?.delegate = coordinator

        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = true
        scroll.autohidesScrollers = true
        coordinator.table = table
        coordinator.paint()
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        context.coordinator.update(to: self)
    }
}

class GridTableView: NSTableView {
    weak var coordinator: GridCoordinator?

    @objc func copy(_ sender: Any?) { coordinator?.copySelection() }

    override func mouseDown(with event: NSEvent) {
        coordinator?.clicking = true
        super.mouseDown(with: event)
        coordinator?.clicking = false
        coordinator?.clicked()
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        // By character, for keyboards that are not QWERTY.
        guard window?.firstResponder === self,
              event.modifierFlags.intersection([.command, .shift, .option, .control]) == [.command, .shift],
              event.charactersIgnoringModifiers?.lowercased() == "c" else {
            return super.performKeyEquivalent(with: event)
        }
        coordinator?.copySelection(.chat)
        return true
    }

    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 36, 76: coordinator?.editSelection()
        case 51, 117: coordinator?.deleteSelection()
        default: super.keyDown(with: event)
        }
    }

    /// The view reports which cell was clicked, so the field itself must not start editing.
    override func validateProposedFirstResponder(_ responder: NSResponder, for event: NSEvent?) -> Bool {
        responder is NSTextField ? false : super.validateProposedFirstResponder(responder, for: event)
    }
}

@MainActor
final class GridCoordinator: NSObject, NSTableViewDataSource, NSTableViewDelegate, NSTextFieldDelegate, NSMenuDelegate {
    /// The cell being typed in. The row is kept by value: rows may move meanwhile.
    private struct Session {
        let row: EditRow
        let rowIndex: Int
        let column: Int
        let field: NSTextField
        var typed = false
        var cancelled = false
    }

    weak var table: GridTableView?
    private var grid: DataGrid
    private var rows: [EditRow]
    private var session: Session?
    private var needsReload = false
    private var selecting = false
    /// Nil until something was told: a new grid takes back what an earlier one said.
    private var told: [Cell]??
    /// The mouse is choosing rows.
    var clicking = false
    private static let font = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)

    init(_ grid: DataGrid) {
        self.grid = grid
        rows = grid.rows
    }

    func update(to new: DataGrid) {
        redraw(to: new)
        selectWanted()
        tellRow()
        guard let table, new.onSelect != nil, table.selectedRow != new.selected ?? -1 else { return }
        selecting = true
        defer { selecting = false }
        if let row = new.selected {
            table.selectRowIndexes([row], byExtendingSelection: false)
        } else {
            table.deselectAll(nil)
        }
    }

    private func redraw(to new: DataGrid) {
        guard let table else { return }
        selecting = true
        defer { selecting = false }
        let old = grid
        grid = new
        let names = new.result.columns.map(\.name)
        if table.tableColumns.map(\.title) != names {
            session = nil
            rows = new.rows
            table.tableColumns.reversed().forEach(table.removeTableColumn)
            for (index, name) in names.enumerated() {
                let column = NSTableColumn(identifier: .init(String(index)))
                column.headerCell = GridHeaderCell(textCell: name)
                column.title = name
                column.width = width(of: index, named: name)
                column.minWidth = 40
                table.addTableColumn(column)
            }
            table.reloadData()
            table.scrollRowToVisible(0)
        } else if old.result.rows != new.result.rows || old.editing?.buffer != new.editing?.buffer
                    || old.theme != new.theme || old.names != new.names {
            // Reloading would throw away what is being typed.
            if session == nil { reload() } else { needsReload = true }
        }
        if old.page != new.page { table.scrollRowToVisible(0) }
        for (index, column) in table.tableColumns.enumerated() {
            let sorted = new.sort.map { $0.column == names[index] } ?? false
            let arrow = new.sort?.descending == true ? "NSDescendingSortIndicator" : "NSAscendingSortIndicator"
            table.setIndicatorImage(sorted ? NSImage(named: arrow) : nil, in: column)
            (column.headerCell as? GridHeaderCell)?.descending = sorted ? new.sort?.descending == true : nil
        }
        paint()
    }

    /// The colours that the table holds itself; cells and rows take theirs as they are made.
    func paint() {
        guard let table else { return }
        let theme = grid.theme
        table.backgroundColor = NSColor(theme.background)
        table.gridColor = NSColor(theme.line)
        table.enclosingScrollView?.backgroundColor = NSColor(theme.background)
        (table.headerView as? GridHeaderView)?.theme = theme
        for column in table.tableColumns { (column.headerCell as? GridHeaderCell)?.theme = theme }
        table.headerView?.needsDisplay = true
    }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        let view = GridRowView()
        view.accent = grid.theme.accent
        return view
    }

    private func reload() {
        needsReload = false
        // By key, not by line: after a sort or a new page other rows sit on those lines,
        // and Delete must not reach them.
        let selected = (table?.selectedRowIndexes ?? []).filter(rows.indices.contains).map { identity(rows[$0]) }
        rows = grid.rows
        table?.reloadData()
        let again = IndexSet(rows.indices.filter { selected.contains(identity(rows[$0])) })
        table?.selectRowIndexes(again, byExtendingSelection: false)
        tellRow()
    }

    private func selectWanted() {
        guard let wanted = grid.wanted, let table else { return }
        let key = wanted.cells.map { identity(.existing($0)) }
        let index = key.flatMap { key in rows.firstIndex { identity($0) == key } }
        selecting = true
        table.selectRowIndexes(index.map { [$0] } ?? [], byExtendingSelection: false)
        selecting = false
        if let index { table.scrollRowToVisible(index) }
        // Answered even when that row was selected already.
        told = nil
    }

    private var onlyRow: [Cell]? {
        guard let table, table.selectedRowIndexes.count == 1, rows.indices.contains(table.selectedRow),
              case .existing(let cells) = rows[table.selectedRow] else { return nil }
        return cells
    }

    /// After the mouse did what it does to the selection.
    func clicked() {
        if onlyRow != nil { grid.onClick?() }
    }

    private func tellRow() {
        guard grid.onRow != nil, table != nil else { return }
        let row = onlyRow
        guard told != .some(row) else { return }
        told = .some(row)
        // Not while a view is being updated.
        let clicked = clicking
        DispatchQueue.main.async { [weak self] in self?.grid.onRow?(row, clicked) }
    }

    private func codeName(_ cell: String, in column: Int) -> String? {
        grid.names.indices.contains(column) ? grid.names[column][cell] : nil
    }

    /// The row's key cells, or the whole row when it has no key.
    private func identity(_ row: EditRow) -> EditRow {
        guard case .existing(let cells) = row, let key = grid.editing?.shape.key else { return row }
        return .existing(key.filter(cells.indices.contains).map { cells[$0] })
    }

    /// Wide enough for the header and the first rows, within limits.
    private func width(of column: Int, named name: String) -> CGFloat {
        var longest = 0
        for row in grid.result.rows.prefix(50) {
            let text = CellDisplay(row[column]).text
            let extra = codeName(text, in: column).map { $0.count + 2 } ?? 0
            longest = max(longest, text.count + extra)
        }
        return min(max(CGFloat(max(longest, name.count)) * 7.4 + 28, 60), 340)
    }

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

    private func display(_ row: EditRow, _ column: Int) -> (CellDisplay, changed: Bool, original: CellDisplay?) {
        let original: CellDisplay? = if case .existing(let cells) = row { CellDisplay(cells[column]) } else { nil }
        if let editing = grid.editing, let pending = editing.buffer.pending(row: row, column: column, in: editing.shape) {
            let cell: Cell = pending.map { .text(value: $0, truncated: false) } ?? .null
            return (CellDisplay(cell), true, original)
        }
        return (original ?? CellDisplay(text: "default", isPlaceholder: true), false, original)
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard let tableColumn, let column = Int(tableColumn.identifier.rawValue), rows.indices.contains(row) else {
            return nil
        }
        let identifier = NSUserInterfaceItemIdentifier("cell")
        let view = tableView.makeView(withIdentifier: identifier, owner: nil) as? NSTableCellView ?? makeCell(identifier)
        let gridRow = rows[row]
        let (display, changed, original) = display(gridRow, column)
        let deleted = grid.editing.map { $0.buffer.isDeleted(row: gridRow, in: $0.shape) } ?? false
        let field = view.textField!
        field.delegate = self
        // An attributed string carries its own line breaking, whatever the field says.
        let oneLine = NSMutableParagraphStyle()
        oneLine.lineBreakMode = .byTruncatingTail
        var attributes: [NSAttributedString.Key: Any] = [
            .font: Self.font,
            .paragraphStyle: oneLine,
            .foregroundColor: NSColor(display.isPlaceholder ? grid.theme.dim : grid.theme.text),
        ]
        if deleted { attributes[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
        let shown = NSMutableAttributedString(string: display.text, attributes: attributes)
        if !display.isPlaceholder, let name = codeName(display.text, in: column) {
            attributes[.foregroundColor] = NSColor(grid.theme.dim)
            shown.append(NSAttributedString(string: "  \(name)", attributes: attributes))
        }
        field.attributedStringValue = shown
        view.wantsLayer = true
        let tint: NSColor? = deleted ? .systemRed : changed ? .systemOrange
            : { if case .draft = gridRow { .systemGreen } else { nil } }()
        view.layer?.backgroundColor = tint?.withAlphaComponent(0.25).cgColor
        view.toolTip = changed ? original.map { "On the server: \($0.text)" } : nil
        return view
    }

    private func makeCell(_ identifier: NSUserInterfaceItemIdentifier) -> NSTableCellView {
        let cell = NSTableCellView()
        cell.identifier = identifier
        let field = NSTextField(labelWithString: "")
        field.font = Self.font
        field.lineBreakMode = .byTruncatingTail
        field.translatesAutoresizingMaskIntoConstraints = false
        cell.addSubview(field)
        cell.textField = field
        NSLayoutConstraint.activate([
            field.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 12),
            field.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -4),
            field.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
        ])
        return cell
    }

    func tableView(_ tableView: NSTableView, didClick tableColumn: NSTableColumn) {
        grid.onSort?(tableColumn.title)
    }

    // MARK: Editing

    private func canEdit(_ row: EditRow, _ column: Int) -> Bool {
        guard let editing = grid.editing, !editing.buffer.isDeleted(row: row, in: editing.shape) else { return false }
        return switch row {
        case .existing(let cells): editing.shape.canEdit(cells, column: column)
        case .draft: editing.shape.editable[column]
        }
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        tellRow()
        guard let table, !selecting else { return }
        grid.onSelect?(table.selectedRow >= 0 ? table.selectedRow : nil)
    }

    @objc func doubleClicked() {
        guard let table, table.clickedRow >= 0, table.clickedColumn >= 0 else { return }
        beginEditing(row: table.clickedRow, column: table.clickedColumn)
    }

    func editSelection() {
        guard let table, let row = table.selectedRowIndexes.first else { return }
        let column = (0..<table.numberOfColumns).first { canEdit(rows[row], $0) }
        if let column { beginEditing(row: row, column: column) }
    }

    func beginEditing(row: Int, column: Int) {
        guard let table, rows.indices.contains(row), canEdit(rows[row], column),
              let view = table.view(atColumn: column, row: row, makeIfNecessary: true) as? NSTableCellView,
              let field = view.textField else { return }
        table.scrollRowToVisible(row)
        table.scrollColumnToVisible(column)
        let gridRow = rows[row]
        // The value itself, not the way it is shown.
        var value = ""
        if let editing = grid.editing, let pending = editing.buffer.pending(row: gridRow, column: column, in: editing.shape) {
            value = pending ?? ""
        } else if case .existing(let cells) = gridRow, case .text(let text, _) = cells[column] {
            value = text
        }
        field.isEditable = true
        field.isSelectable = true
        field.stringValue = value
        field.textColor = NSColor(grid.theme.text)
        field.drawsBackground = true
        field.backgroundColor = NSColor(grid.theme.input)
        session = Session(row: gridRow, rowIndex: row, column: column, field: field)
        table.window?.makeFirstResponder(field)
    }

    func controlTextDidChange(_ notification: Notification) {
        session?.typed = true
    }

    /// Losing the focus for any reason applies the value; only Escape drops it.
    func controlTextDidEndEditing(_ notification: Notification) {
        guard let done = session, notification.object as? NSTextField === done.field else { return }
        session = nil
        done.field.isEditable = false
        done.field.isSelectable = false
        done.field.drawsBackground = false
        // An untouched NULL or default stays what it was.
        if done.typed, !done.cancelled {
            grid.editing?.set(done.row, done.column, done.field.stringValue)
        }
        needsReload = true
        DispatchQueue.main.async { [weak self] in
            guard let self, session == nil, needsReload else { return }
            reload()
        }
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy command: Selector) -> Bool {
        guard let current = session else { return false }
        switch command {
        case #selector(NSResponder.insertNewline(_:)):
            table?.window?.makeFirstResponder(table)
        case #selector(NSResponder.cancelOperation(_:)):
            session?.cancelled = true
            textView.string = control.stringValue
            control.abortEditing()
            session = nil
            current.field.isEditable = false
            current.field.drawsBackground = false
            reload()
            table?.window?.makeFirstResponder(table)
        case #selector(NSResponder.insertTab(_:)), #selector(NSResponder.insertBacktab(_:)):
            let step = command == #selector(NSResponder.insertTab(_:)) ? 1 : -1
            var column = current.column + step
            table?.window?.makeFirstResponder(table)
            while let table, (0..<table.numberOfColumns).contains(column) {
                if canEdit(rows[current.rowIndex], column) {
                    // After the pending reload has run.
                    DispatchQueue.main.async { [weak self] in
                        self?.beginEditing(row: current.rowIndex, column: column)
                    }
                    break
                }
                column += step
            }
        default:
            return false
        }
        return true
    }

    // MARK: Selection actions

    private var actionRows: IndexSet {
        guard let table else { return [] }
        return table.selectedRowIndexes.contains(table.clickedRow) || table.clickedRow < 0
            ? table.selectedRowIndexes : [table.clickedRow]
    }

    func copySelection(_ format: CopyFormat = .tsv, to pasteboard: NSPasteboard = .general) {
        let cells = table?.selectedRowIndexes.compactMap { index -> [Cell]? in
            guard rows.indices.contains(index), case .existing(let cells) = rows[index] else { return nil }
            return cells
        } ?? []
        guard !cells.isEmpty else { return }
        let (text, incomplete) = copyText(format, columns: grid.result.columns, rows: cells)
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
        if incomplete {
            grid.notify?("Some copied values are incomplete: long text is cut off and binary data is left out.")
        }
    }

    /// The Delete key acts on the selection alone.
    func deleteSelection() { delete(table?.selectedRowIndexes ?? []) }

    private func delete(_ indexes: IndexSet) {
        let chosen = indexes.filter { rows.indices.contains($0) }.map { rows[$0] }
        if !chosen.isEmpty { grid.editing?.delete(chosen) }
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        guard let table, rows.indices.contains(table.clickedRow) else { return }
        func add(_ title: String, _ action: Selector) {
            menu.addItem(NSMenuItem(title: title, action: action, keyEquivalent: ""))
            menu.items.last?.target = self
        }
        if table.clickedColumn >= 0, canEdit(rows[table.clickedRow], table.clickedColumn) {
            add("Set NULL", #selector(setNull))
        }
        add("Copy rows", #selector(copyRows))
        add("Copy for chat", #selector(copyForChat))
        menu.items.last?.keyEquivalent = "c"
        menu.items.last?.keyEquivalentModifierMask = [.command, .shift]
        add("Copy as JSON", #selector(copyAsJSON))
        add("Copy as CSV", #selector(copyAsCSV))
        if grid.editing != nil {
            add(actionRows.count > 1 ? "Delete \(actionRows.count) rows" : "Delete row", #selector(deleteRows))
        }
    }

    @objc private func setNull() {
        guard let table, rows.indices.contains(table.clickedRow) else { return }
        grid.editing?.set(rows[table.clickedRow], table.clickedColumn, nil)
    }

    @objc private func copyRows() { copy(.tsv) }
    @objc private func copyForChat() { copy(.chat) }
    @objc private func copyAsJSON() { copy(.json) }
    @objc private func copyAsCSV() { copy(.csv) }

    private func copy(_ format: CopyFormat) {
        table?.selectRowIndexes(actionRows, byExtendingSelection: false)
        copySelection(format)
    }

    @objc private func deleteRows() { delete(actionRows) }
}
