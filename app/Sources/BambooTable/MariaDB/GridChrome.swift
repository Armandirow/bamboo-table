import AppKit
import BambooKit

/// A row whose selection is a wash of the group colour.
final class GridRowView: NSTableRowView {
    var accent = RGB(r: 0.5, g: 0.5, b: 0.5)

    override func drawSelection(in dirtyRect: NSRect) {
        NSColor(accent, 0.17).setFill()
        bounds.fill(using: .sourceOver)
    }

    /// The text keeps its own colour on the wash.
    override var interiorBackgroundStyle: NSView.BackgroundStyle { .normal }
}

/// Fills the header beyond the last column.
final class GridHeaderView: NSTableHeaderView {
    var theme = Theme(dark: true, accentHex: nil)

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard let table = tableView else { return }
        let end = table.numberOfColumns == 0 ? 0 : headerRect(ofColumn: table.numberOfColumns - 1).maxX
        let rest = NSRect(x: end, y: 0, width: max(bounds.width - end, 0), height: bounds.height)
        NSColor(theme.background).setFill()
        rest.fill()
        NSColor(theme.line).setFill()
        NSRect(x: rest.minX, y: bounds.height - 1, width: rest.width, height: 1).fill()
    }
}

/// A small spaced capital title, and a tick like a bamboo joint between columns.
final class GridHeaderCell: NSTableHeaderCell {
    var theme = Theme(dark: true, accentHex: nil)
    /// Set when the rows are sorted by this column.
    var descending: Bool?

    override func draw(withFrame frame: NSRect, in view: NSView) {
        NSColor(theme.background).setFill()
        frame.fill()
        NSColor(theme.line).setFill()
        NSRect(x: frame.minX, y: frame.maxY - 1, width: frame.width, height: 1).fill()
        let half = (frame.height - 12) / 2 - 1
        NSRect(x: frame.maxX - 2, y: frame.minY + 6, width: 2, height: half).fill()
        NSRect(x: frame.maxX - 2, y: frame.maxY - 6 - half, width: 2, height: half).fill()

        let oneLine = NSMutableParagraphStyle()
        oneLine.lineBreakMode = .byTruncatingTail
        let title = stringValue.uppercased() + (descending.map { $0 ? "  ▼" : "  ▲" } ?? "")
        let text = NSAttributedString(string: title, attributes: [
            .font: NSFont.systemFont(ofSize: 10, weight: .bold),
            .kern: 1,
            .paragraphStyle: oneLine,
            .foregroundColor: NSColor(descending == nil ? theme.dim : theme.accent),
        ])
        let height = text.size().height
        text.draw(in: NSRect(x: frame.minX + 12, y: frame.midY - height / 2,
                             width: max(frame.width - 18, 0), height: height))
    }

    override func highlight(_ flag: Bool, withFrame frame: NSRect, in view: NSView) {
        draw(withFrame: frame, in: view)
    }
}
