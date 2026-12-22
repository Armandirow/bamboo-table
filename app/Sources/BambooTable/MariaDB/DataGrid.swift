import AppKit
import BambooCore
import BambooKit
import SwiftUI

/// The rows of a result in an `NSTableView`, which stays quick with many of them.
struct DataGrid: NSViewRepresentable {
    let result: QueryResult
    var sort: Sort?
    var onSort: (@MainActor (String) -> Void)?
    var onNearEnd: (@MainActor () -> Void)?

    func makeCoordinator() -> GridCoordinator { GridCoordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        let table = GridTableView()
        table.coordinator = context.coordinator
        table.dataSource = context.coordinator
        table.delegate = context.coordinator
        table.usesAlternatingRowBackgroundColors = true
        table.allowsMultipleSelection = true
        table.allowsColumnReordering = false
        table.columnAutoresizingStyle = .noColumnAutoresizing
        table.gridStyleMask = [.solidVerticalGridLineMask]
        table.rowHeight = 22
        table.style = .plain

        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = true
        scroll.autohidesScrollers = true
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let table = scroll.documentView as? GridTableView else { return }
        context.coordinator.update(table, to: self)
    }
}

final class GridTableView: NSTableView {
    weak var coordinator: GridCoordinator?

    @objc func copy(_ sender: Any?) { coordinator?.copySelection(of: self) }
}

@MainActor
final class GridCoordinator: NSObject, NSTableViewDataSource, NSTableViewDelegate {
    private var grid: DataGrid
    private static let font = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)

    init(_ grid: DataGrid) { self.grid = grid }

    func update(_ table: GridTableView, to new: DataGrid) {
        let old = grid
        grid = new
        let names = new.result.columns.map(\.name)
        if table.tableColumns.map(\.title) != names {
            table.tableColumns.reversed().forEach(table.removeTableColumn)
            for (index, name) in names.enumerated() {
                let column = NSTableColumn(identifier: .init(String(index)))
                column.title = name
                column.width = width(of: index, named: name)
                column.minWidth = 40
                table.addTableColumn(column)
            }
            table.reloadData()
            table.scrollRowToVisible(0)
        } else if old.result.rows != new.result.rows {
            table.reloadData()
        }
        for (index, column) in table.tableColumns.enumerated() {
            let sorted = new.sort.map { $0.column == names[index] } ?? false
            let arrow = new.sort?.descending == true ? "NSDescendingSortIndicator" : "NSAscendingSortIndicator"
            table.setIndicatorImage(sorted ? NSImage(named: arrow) : nil, in: column)
        }
    }

    /// Wide enough for the header and the first rows, within limits.
    private func width(of column: Int, named name: String) -> CGFloat {
        let longest = grid.result.rows.prefix(50).map { CellDisplay($0[column]).text.count }.max() ?? 0
        return min(max(CGFloat(max(longest, name.count)) * 7.4 + 20, 60), 340)
    }

    func numberOfRows(in tableView: NSTableView) -> Int { grid.result.rows.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard let tableColumn, let column = Int(tableColumn.identifier.rawValue) else { return nil }
        let identifier = NSUserInterfaceItemIdentifier("cell")
        let view = tableView.makeView(withIdentifier: identifier, owner: nil) as? NSTableCellView ?? makeCell(identifier)
        let display = CellDisplay(grid.result.rows[row][column])
        view.textField?.stringValue = display.text
        view.textField?.textColor = display.isPlaceholder ? .tertiaryLabelColor : .labelColor

        if row == grid.result.rows.count - 1, let onNearEnd = grid.onNearEnd {
            // Not while the table is still laying out.
            DispatchQueue.main.async(execute: onNearEnd)
        }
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
            field.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 4),
            field.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -4),
            field.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
        ])
        return cell
    }

    func tableView(_ tableView: NSTableView, didClick tableColumn: NSTableColumn) {
        grid.onSort?(tableColumn.title)
    }

    func copySelection(of table: NSTableView) {
        let rows = table.selectedRowIndexes.compactMap { grid.result.rows.indices.contains($0) ? grid.result.rows[$0] : nil }
        guard !rows.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(tsv(rows), forType: .string)
    }
}
