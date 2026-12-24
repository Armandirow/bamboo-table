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
    /// Reads linked rows into the panel. Nil where links only open elsewhere.
    @Entry var linkSession: TabSession?
    /// The links opened on the way to a row inside the panel.
    @Entry var linkPath = ""
}

let showsRowKey = "showsRowDetails"

/// A grid with the selected row beside it.
struct RowSplit<Grid: View>: View {
    let fields: [RowField]
    @Binding var part: RowPart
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
                RowPanel(fields: fields, part: $part, backlinks: backlinks, follow: follow,
                         openBacklink: openBacklink) { shows = false }
                    .frame(width: 300)
            }
        }
    }
}

struct RowPanel: View {
    let fields: [RowField]
    @Binding var part: RowPart
    var backlinks: [Backlink] = []
    var follow: (@MainActor (RowField, ColumnLink) -> Void)?
    var openBacklink: @MainActor (Backlink, String) -> Void = { _, _ in }
    let close: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                BambooSegmented(label: "Row", selection: $part,
                                segments: [("Row details", .details), ("Linked items", .links)], fills: true)
                Button(action: close) { Image(systemName: "xmark") }
                    .buttonStyle(.plain)
                    .help("Hide the row (⇧⌘I shows it again)")
                    .accessibilityLabel("Hide the row")
            }
            // Apart, so that each part starts at its top.
            switch part {
            case .details: ScrollView { RowFieldList(fields: fields, showsLinks: false) }
            case .links: ScrollView { LinkedItems(fields: fields, backlinks: backlinks, follow: follow, openBacklink: openBacklink) }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 4)
    }
}

/// The rows this one links to, then those that link to it. Each is read as it comes into view.
struct LinkedItems: View {
    let fields: [RowField]
    let backlinks: [Backlink]
    var follow: (@MainActor (RowField, ColumnLink) -> Void)?
    var openBacklink: @MainActor (Backlink, String) -> Void
    @Environment(\.rowContext) private var context

    var body: some View {
        let linked = fields.compactMap { field -> (field: RowField, link: ColumnLink, value: String)? in
            guard let link = field.link, let text = field.text, link.connectionID != nil || follow != nil else { return nil }
            return (field, link, text)
        }
        let known = backlinks.compactMap { link in
            fields.first { $0.column.lowercased() == link.key.lowercased() }?.text.map { (link: link, value: $0) }
        }
        LazyVStack(alignment: .leading, spacing: 10) {
            ForEach(linked, id: \.field.id) { item in
                LinkPreview(title: item.link.table, detail: "\(item.field.column) \(item.value)", database: item.field.database,
                            table: item.link.table, column: item.link.key, value: item.value, limit: 1, startsOpen: true,
                            readsHere: item.link.connectionID == nil, follow: follow) {
                    if let id = item.link.connectionID {
                        context.openRows(id, item.link, item.value)
                    } else {
                        follow?(item.field, item.link)
                    }
                }
                // Two columns can lead to the same table.
                .environment(\.linkPath, "/\(item.field.column)")
            }
            if !known.isEmpty {
                Text("Linked from").font(.caption.bold()).foregroundStyle(.secondary).padding(.top, linked.isEmpty ? 0 : 6)
                ForEach(known, id: \.link) { item in
                    LinkPreview(title: item.link.table, detail: item.link.column, database: fields.first?.database,
                                table: item.link.table, column: item.link.column, value: item.value, limit: 5,
                                startsOpen: true, follow: follow) { openBacklink(item.link, item.value) }
                        .environment(\.linkPath, "from/\(item.link.column)")
                }
            }
            if linked.isEmpty, known.isEmpty {
                Text("Nothing is linked to this row. Links are set on the Data page of the connection.")
                    .font(.callout).foregroundStyle(.secondary)
            }
        }
        .padding(.bottom, 8)
    }
}

/// A link that opens in place: the rows it leads to, read only once it is opened.
struct LinkPreview: View {
    let title: String
    /// What the link goes through.
    var detail = ""
    let database: String?
    let table: String
    let column: String
    let value: String
    let limit: Int
    var startsOpen = false
    /// False for a table of another connection, which can only be opened.
    var readsHere = true
    var follow: (@MainActor (RowField, ColumnLink) -> Void)?
    /// Shows the rows in the grid.
    let open: @MainActor () -> Void
    @Environment(\.linkSession) private var linkSession
    @Environment(\.linkPath) private var path
    @Environment(\.rowContext) private var context
    @Environment(\.theme) private var theme
    @State private var answer: (wanted: Wanted, result: Result<Peek, any Error>)?
    @State private var showsAll = false
    private static let fieldsShown = 4

    private struct Wanted: Equatable {
        let database: String?
        let place: String
        let value: String
        let loads: Int
    }

    private var key: String { "\(path)/\(title)" }
    private var session: TabSession? { readsHere ? linkSession : nil }
    private var isOpen: Bool { session.map { $0.toggledLinks.contains(key) != startsOpen } ?? false }
    /// Said in a word beside the title: with many tables, a box for each empty one would hide the others.
    private var nothing: (word: String, why: String)? {
        guard isOpen, let answer, answer.wanted == wanted else { return nil }
        return switch answer.result {
        case .success(let peek): peek.rows.isEmpty ? ("none", "No row of \(table) holds it") : nil
        case .failure(let error as PeekProblem) where error.isUnindexed: ("no index", message(of: error))
        case .failure: nil
        }
    }
    private var wanted: Wanted? {
        isOpen ? Wanted(database: database, place: "\(table).\(column)", value: value, loads: session?.loads ?? 0) : nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                if let session {
                    Button {
                        session.toggledLinks.formSymmetricDifference([key])
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: isOpen ? "chevron.down" : "chevron.right").font(.caption.bold()).frame(width: 10)
                            VStack(alignment: .leading, spacing: 0) {
                                Text(title).lineLimit(1).truncationMode(.middle)
                                if !detail.isEmpty {
                                    Text(detail).font(.caption).foregroundStyle(Color(theme.dim)).lineLimit(1).truncationMode(.middle)
                                }
                            }
                        }
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(isOpen ? "Hide \(title)" : "Show \(title)")
                    Spacer(minLength: 4)
                    if let nothing { Text(nothing.word).font(.callout).foregroundStyle(Color(theme.dim)).help(nothing.why) }
                    Button("Open →", action: open).buttonStyle(.plain).font(.callout).fixedSize()
                } else {
                    Button("→ \(title)", action: open).buttonStyle(.plain)
                    Text(detail).font(.caption).foregroundStyle(Color(theme.dim)).lineLimit(1).truncationMode(.middle)
                }
            }
            .foregroundStyle(Color(theme.accent))
            .help("The rows of \(table) where \(column) is \(value.prefix(80))")
            if isOpen, nothing == nil {
                found
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(8)
                    .background(Color(theme.accent, 0.06), in: .rect(cornerRadius: 6))
                    .environment(\.linkPath, key)
            }
        }
        .task(id: wanted) { await load() }
    }

    private func load() async {
        guard let wanted, let session, answer?.wanted != wanted else { return }
        // Rows passed by with the arrow keys are not worth a request.
        try? await Task.sleep(for: .milliseconds(250))
        guard !Task.isCancelled else { return }
        let result: Result<Peek, any Error>
        do {
            result = .success(try await session.peek(database: database, table: table, column: column, value: value, limit: limit))
        } catch {
            result = .failure(error)
        }
        if !Task.isCancelled { answer = (wanted, result) }
    }

    @ViewBuilder private var found: some View {
        // Another row's answer would pass for this one's.
        if let answer, answer.wanted == wanted {
            switch answer.result {
            case .failure(let error):
                Text(message(of: error)).font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
            case .success(let peek):
                rows(peek)
            }
        } else {
            ProgressView().controlSize(.small)
        }
    }

    private func rows(_ peek: Peek) -> some View {
        let all = peek.rows.map { rowFields(columns: peek.columns, cells: $0, table: table, hints: context.hints) }
        let short = all.map { fields in Array(fields.filter { $0.text?.isEmpty == false }.prefix(Self.fieldsShown)) }
        let hidden = zip(all, short).contains { $0.count > $1.count }
        return VStack(alignment: .leading, spacing: 8) {
            ForEach(all.indices, id: \.self) { index in
                if index > 0 { BambooRule() }
                RowFieldList(fields: showsAll ? all[index] : short[index], follow: follow)
            }
            if hidden || peek.hasMore {
                HStack {
                    if hidden {
                        Button(showsAll ? "Fewer fields" : "All \(peek.columns.count) fields") { showsAll.toggle() }
                            .buttonStyle(.plain).foregroundStyle(Color(theme.accent))
                    }
                    Spacer()
                    if peek.hasMore { Text("First \(peek.rows.count) rows").foregroundStyle(.secondary) }
                }
                .font(.callout)
            }
        }
    }
}

/// Each field under its name: text as it is, JSON indented, and what a code or a time stands for.
struct RowFieldList: View {
    let fields: [RowField]
    var showsLinks = true
    var follow: (@MainActor (RowField, ColumnLink) -> Void)?
    @Environment(\.theme) private var theme
    @Environment(\.rowContext) private var context
    @Environment(\.linkPath) private var path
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
                    if showsLinks, let link = field.link, let text = field.text { linkButton(field, link, text) }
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
        if let id = link.connectionID {
            Button("→ \(link.table)") { context.openRows(id, link, value) }
                .buttonStyle(.plain)
                .foregroundStyle(Color(theme.accent))
                .help("Show the rows of \(link.table) where \(link.key) is \(value.prefix(80))")
        } else if let follow {
            LinkPreview(title: link.table, database: field.database, table: link.table, column: link.key, value: value,
                        limit: 1, follow: follow) { follow(field, link) }
                // Two columns can lead to the same table.
                .environment(\.linkPath, "\(path)/\(field.column)")
        }
    }
}
