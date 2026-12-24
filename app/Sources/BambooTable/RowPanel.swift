import BambooCore
import BambooKit
import SwiftUI

/// What the views of a tab know about its connection's data, and where its links lead.
struct RowContext {
    var hints = DataHints()
    /// Opens rows of another connection.
    var openRows: @MainActor (UUID, ColumnLink, String) -> Void = { _, _, _ in }
    /// Nil where there is nothing to trace in.
    var trace: (@MainActor (String) -> Void)?
}

extension EnvironmentValues {
    @Entry var rowContext = RowContext()
}

let showsRowKey = "showsRowDetails"

/// A grid with the selected row's fields beside it.
struct RowSplit<Grid: View>: View {
    let fields: [RowField]
    var backlinks: [Backlink] = []
    /// Follows a link that stays in this connection. Nil when there are none.
    var follow: (@MainActor (RowField, ColumnLink) -> Void)?
    var openBacklink: @MainActor (Backlink, String) -> Void = { _, _ in }
    @ViewBuilder var grid: Grid
    @AppStorage(showsRowKey) private var shows = true

    var body: some View {
        HStack(spacing: 0) {
            grid.frame(minWidth: 120, maxWidth: .infinity)
            if shows, !fields.isEmpty {
                BambooRule(vertical: true)
                RowPanel(fields: fields, backlinks: backlinks, follow: follow, openBacklink: openBacklink) { shows = false }
                    .frame(width: 290)
            }
        }
    }
}

struct RowPanel: View {
    let fields: [RowField]
    var backlinks: [Backlink] = []
    var follow: (@MainActor (RowField, ColumnLink) -> Void)?
    var openBacklink: @MainActor (Backlink, String) -> Void = { _, _ in }
    let close: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Row").fontWeight(.semibold)
                Spacer()
                linkedFrom
                Button(action: close) { Image(systemName: "xmark") }
                    .buttonStyle(.plain)
                    .help("Hide row details (⇧⌘I shows them again)")
                    .accessibilityLabel("Hide row details")
            }
            ScrollView {
                RowFieldList(fields: fields, follow: follow)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 4)
    }

    /// The rows elsewhere that link to this one.
    @ViewBuilder private var linkedFrom: some View {
        let known = backlinks.compactMap { link in
            fields.first { $0.column.lowercased() == link.key.lowercased() }?.text.map { (link: link, value: $0) }
        }
        if !known.isEmpty {
            Menu("Linked from") {
                ForEach(known, id: \.link) { entry in
                    Button("\(entry.link.table)  ·  \(entry.link.column)") { openBacklink(entry.link, entry.value) }
                }
            }
            .fixedSize()
        }
    }
}

/// Each field under its name: text as it is, JSON indented, and what a code or a time stands for.
struct RowFieldList: View {
    let fields: [RowField]
    var follow: (@MainActor (RowField, ColumnLink) -> Void)?
    @Environment(\.theme) private var theme
    @Environment(\.rowContext) private var context
    /// More would make the window slow; Copy gives all of it.
    private static let shown = 5_000

    var body: some View {
        LazyVStack(alignment: .leading, spacing: 8) {
            ForEach(fields) { field in
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(field.name).font(.caption.bold()).foregroundStyle(.secondary).lineLimit(1)
                        if field.isPending { Text("not written").font(.caption).foregroundStyle(.orange) }
                    }
                    value(field)
                    if let link = field.link, let text = field.text { linkButton(field, link, text) }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contextMenu {
                    if let text = field.text { Button("Copy value") { copyToClipboard(text) } }
                    if let text = field.text, field.isTraced, let trace = context.trace {
                        Button("Trace") { trace(text) }
                    }
                }
            }
        }
        .padding(.bottom, 8)
    }

    @ViewBuilder private func value(_ field: RowField) -> some View {
        switch field.cell {
        case .null: Text("NULL").font(.system(size: 12, design: .monospaced)).foregroundStyle(.secondary)
        case .binary(let bytes): Text("binary, \(bytes) bytes").foregroundStyle(.secondary)
        case .text(let text, _):
            let full = field.json ?? text
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(full.prefix(Self.shown))
                    .font(.system(size: 12, design: .monospaced))
                    .textSelection(.enabled)
                if let note = field.note { Text(note).foregroundStyle(Color(theme.accent)).textSelection(.enabled) }
                if field.isTraced, let trace = context.trace {
                    Button { trace(text) } label: { Image(systemName: "point.topleft.down.to.point.bottomright.curvepath") }
                        .buttonStyle(.plain)
                        .foregroundStyle(Color(theme.accent))
                        .help("Trace this id")
                        .accessibilityLabel("Trace this id")
                }
            }
            .padding(field.json == nil ? 0 : 6)
            .background(Color(theme.field, field.json == nil ? 0 : 1), in: .rect(cornerRadius: 6))
            if field.isCut {
                Text("Only the start was read, so JSON is not indented.").font(.caption).foregroundStyle(.secondary)
            } else if full.count > Self.shown {
                Text("Only the start is shown. Right-click to copy all of it.").font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder private func linkButton(_ field: RowField, _ link: ColumnLink, _ value: String) -> some View {
        let open: (@MainActor () -> Void)? = if let id = link.connectionID {
            { context.openRows(id, link, value) }
        } else if let follow {
            { follow(field, link) }
        } else {
            nil
        }
        if let open {
            Button("→ \(link.table)", action: open)
                .buttonStyle(.plain)
                .foregroundStyle(Color(theme.accent))
                .help("Show the rows of \(link.table) where \(link.key) is \(value.prefix(80))")
        }
    }
}
