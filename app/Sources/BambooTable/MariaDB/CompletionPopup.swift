import AppKit
import BambooKit

/// The list under the cursor. It never takes the focus: the editor hands it the keys.
@MainActor
final class CompletionPopup: NSObject, NSTableViewDataSource, NSTableViewDelegate {
    private static let rowHeight: CGFloat = 22
    private static let font = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)

    private(set) var items: [CompletionItem] = []
    private var range = NSRange()
    private var theme = Theme(dark: true, accentHex: nil)
    private var accept: () -> Void = {}
    private var monitor: Any?
    private let table = NSTableView()
    private lazy var panel = makePanel()

    var isOpen: Bool { !items.isEmpty }
    /// Where the cursor was when the list was made.
    private(set) var caret = NSRange()

    var chosen: (CompletionItem, NSRange)? {
        let row = table.selectedRow
        return items.indices.contains(row) ? (items[row], range) : nil
    }

    func show(_ completion: Completion, in view: NSTextView, theme: Theme, accept: @escaping () -> Void) {
        items = completion.items
        range = completion.range
        caret = view.selectedRange()
        watch()
        self.theme = theme
        self.accept = accept
        let window = view.window
        let panel = panel
        panel.contentView?.layer?.backgroundColor = NSColor(theme.field).cgColor
        panel.contentView?.layer?.borderColor = NSColor(theme.inputBorder).cgColor
        table.reloadData()
        table.selectRowIndexes([0], byExtendingSelection: false)
        table.scrollRowToVisible(0)
        // Nothing is put on screen for a window that is not.
        guard let window, window.isVisible else { return }
        let longest = items.map(\.label.count).max() ?? 0
        let size = NSSize(width: min(max(CGFloat(longest) * 7.4 + 100, 220), 460),
                          height: CGFloat(min(items.count, 8)) * Self.rowHeight + 8)
        let anchor = view.firstRect(forCharacterRange: NSRange(location: range.location, length: 0), actualRange: nil)
        var origin = NSPoint(x: anchor.minX - 10, y: anchor.minY - size.height - 2)
        if let screen = window.screen?.visibleFrame {
            if origin.y < screen.minY { origin.y = anchor.maxY + 2 }
            origin.x = min(origin.x, screen.maxX - size.width)
        }
        panel.setFrame(NSRect(origin: origin, size: size), display: true)
        if panel.parent == nil { window.addChildWindow(panel, ordered: .above) }
    }

    func close() {
        guard isOpen else { return }
        items = []
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        table.reloadData()
        panel.parent?.removeChildWindow(panel)
        panel.orderOut(nil)
    }

    /// A button's shortcut or a click elsewhere runs its action without the editor hearing
    /// of it, so both are watched for while the list is open.
    private func watch() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .leftMouseDown, .rightMouseDown]) {
            [weak self] event in
            MainActor.assumeIsolated {
                guard let self, event.type != .keyDown || event.modifierFlags.contains(.command),
                      event.window !== self.panel else { return }
                self.close()
            }
            return event
        }
    }

    func move(_ step: Int) {
        guard !items.isEmpty else { return }
        let row = (table.selectedRow + step + items.count) % items.count
        table.selectRowIndexes([row], byExtendingSelection: false)
        table.scrollRowToVisible(row)
    }

    private func makePanel() -> NSPanel {
        let panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: true)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.hidesOnDeactivate = true

        table.addTableColumn(NSTableColumn(identifier: .init("item")))
        table.headerView = nil
        table.rowHeight = Self.rowHeight
        table.intercellSpacing = .zero
        table.style = .plain
        table.backgroundColor = .clear
        table.refusesFirstResponder = true
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.action = #selector(clicked)
        table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle

        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.translatesAutoresizingMaskIntoConstraints = false

        let background = NSView()
        background.wantsLayer = true
        background.layer?.cornerRadius = 8
        background.layer?.borderWidth = 1
        background.addSubview(scroll)
        NSLayoutConstraint.activate([
            scroll.leadingAnchor.constraint(equalTo: background.leadingAnchor, constant: 4),
            scroll.trailingAnchor.constraint(equalTo: background.trailingAnchor, constant: -4),
            scroll.topAnchor.constraint(equalTo: background.topAnchor, constant: 4),
            scroll.bottomAnchor.constraint(equalTo: background.bottomAnchor, constant: -4),
        ])
        panel.contentView = background
        return panel
    }

    @objc private func clicked() {
        if table.clickedRow >= 0 { accept() }
    }

    func numberOfRows(in tableView: NSTableView) -> Int { items.count }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        let view = GridRowView()
        view.accent = theme.accent
        return view
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard items.indices.contains(row) else { return nil }
        let item = items[row]
        let label = NSTextField(labelWithString: item.label)
        label.font = Self.font
        label.textColor = NSColor(theme.text)
        label.lineBreakMode = .byTruncatingTail
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let kind = NSTextField(labelWithString: "\(item.kind)")
        kind.font = .systemFont(ofSize: 10)
        kind.textColor = NSColor(theme.dim)
        kind.setContentHuggingPriority(.required, for: .horizontal)
        let line = NSStackView(views: [label, NSView(), kind])
        line.edgeInsets = NSEdgeInsets(top: 0, left: 6, bottom: 0, right: 6)
        return line
    }
}
