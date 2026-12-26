import BambooCore
import BambooKit
import SwiftUI

struct ClickHouseTabView: View {
    @Bindable var session: ClickHouseTabSession
    let tabID: UUID
    @Environment(\.theme) private var theme
    @State private var copyNote: String?
    @State private var row: [Cell]?
    @Environment(\.rowContext) private var context
    @Environment(UIState.self) private var ui: UIState?

    var body: some View {
        switch session.state {
        case .connecting:
            ProgressView("Connecting…").frame(maxWidth: .infinity, maxHeight: .infinity)
        case .failed(let reason):
            EmptyArt(title: "Not connected", message: reason, faded: true) {
                Button("Reconnect") { Task { await session.reconnect() } }
                    .buttonStyle(.bamboo)
            }
        case .ready:
            HStack(spacing: 0) {
                ClickHouseSidebar(session: session, tabID: tabID).frame(width: 220)
                BambooRule(vertical: true)
                detail
            }
        }
    }

    private var detail: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                BambooSegmented(label: "View", selection: $session.view,
                                segments: [("Data", .data), ("Columns", .columns)])
                if session.view != .query, let table = session.table {
                    Text(table).fontWeight(.semibold).lineLimit(1)
                }
                Spacer()
                Button { Task { await session.refresh() } } label: { Image(systemName: "arrow.clockwise") }
                    .buttonStyle(.bambooIcon)
                    .shortcut(.refresh)
                    .help("Refresh (\(Shortcuts.shared.label(.refresh)))")
                    .accessibilityLabel("Refresh")
                QueryTab(selection: $session.view, value: .query)
            }
            if session.closedForInactivity {
                ReconnectedStrip { session.closedForInactivity = false }
            }
            if let error = session.errorMessage {
                ErrorStrip(text: error) { session.errorMessage = nil }
            }
            Group {
                if session.view == .query {
                    ClickHouseQueryView(session: session, tabID: tabID)
                } else if session.table == nil {
                    EmptyArt(title: "No table chosen", message: "Choose a table, or open Query.") {}
                } else if session.view == .columns {
                    columns
                } else {
                    data
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .padding(8)
        .opensClaude(when: session.view == .query)
    }

    private var columns: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(session.columns, id: \.name) { column in
                    HStack {
                        Text(column.name).textSelection(.enabled)
                        if column.key { Text("sorting key").font(.caption).foregroundStyle(Color(theme.accent)) }
                        Spacer()
                        Text(column.kind).foregroundStyle(.secondary).textSelection(.enabled)
                    }
                    .font(.system(.body, design: .monospaced))
                    .padding(.vertical, 4)
                    BambooRule()
                }
            }
        }
    }

    private var data: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let preview = session.preview {
                DataGrid(result: preview.grid,
                         sort: session.sortColumn.map { Sort(column: $0, descending: session.sortDescending) },
                         onSort: { column in Task { await session.sort(by: column) } },
                         page: session.page, theme: theme, notify: { copyNote = $0 }, onRow: { cells, _ in row = cells },
                         onClick: { ui?.showsClaude = false },
                         names: preview.columns.map { context.hints.names(column: $0.name, table: session.table) })
                    .tellsRow { owner in
                        ShownRow(owner: owner, fields: row.map { rowFields(columns: preview.columns, cells: $0, table: session.table,
                                                                           hints: context.hints) } ?? [])
                    }
                    .overlay { if session.isLoading { LoadingBadge(cancel: session.cancelPreview) } }
            } else if session.isLoading {
                LoadingBadge(cancel: session.cancelPreview).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                Spacer()
            }
            HStack {
                Button("Previous") { Task { await session.show(page: session.page - 1) } }
                    .disabled(session.page == 0 || session.isLoading)
                Button("Next") { Task { await session.show(page: session.page + 1) } }
                    .disabled(!session.hasNextPage || session.isLoading)
                Text("Page \(session.page + 1)").foregroundStyle(.secondary)
                if session.page > 0, session.sortColumn == nil {
                    Text("Unsorted rows have no fixed order").foregroundStyle(.secondary).lineLimit(1)
                }
                if let copyNote { Text(copyNote).foregroundStyle(.secondary).lineLimit(1) }
                Spacer()
            }
            .buttonStyle(.bambooPlain)
        }
    }
}

struct LoadingBadge: View {
    let cancel: () -> Void
    @Environment(\.theme) private var theme

    var body: some View {
        VStack(spacing: 8) {
            ProgressView("Loading…")
            Button("Cancel", action: cancel).buttonStyle(.bambooPlain)
        }
        .padding(12)
        .background(Color(theme.field), in: .rect(cornerRadius: 8))
    }
}

extension ChAnswer {
    /// The rows as the grid takes them.
    var grid: QueryResult {
        QueryResult(columns: columns, rows: rows, capped: capped, affectedRows: 0, elapsedMs: elapsedMs,
                    target: .readOnly(reason: "ClickHouse is read only here."))
    }
}

struct ClickHouseSidebar: View {
    @Bindable var session: ClickHouseTabSession
    let tabID: UUID
    @Environment(\.theme) private var theme

    var body: some View {
        VStack(spacing: 6) {
            BambooSegmented(label: "List", selection: $session.sidebarShowsSaved,
                            segments: [("Tables", false), ("Saved", true)], fills: true)
            if session.sidebarShowsSaved {
                SavedList(tabID: tabID) { sql in
                    session.insertion = sql
                    session.view = .query
                }
            } else {
                TextField("Filter tables…", text: $session.filter).bambooField()
                ScrollView {
                    LazyVStack(spacing: 1) {
                        ForEach(session.shownTables, id: \.self) { row($0) }
                        if session.shownTables.isEmpty { Text("No tables").foregroundStyle(.secondary).padding() }
                    }
                }
            }
        }
        .padding(.vertical, 8)
        .padding(.horizontal, 6)
    }

    private func row(_ table: ChTable) -> some View {
        let label = session.label(table)
        let selected = session.table == label
        let size = table.bytes.map { ByteCountFormatter.string(fromByteCount: Int64(clamping: $0), countStyle: .binary) }
        let facts = [table.engine, table.rows.map { "\($0.formatted(.number.notation(.compactName))) rows" }, size]
            .compactMap(\.self).joined(separator: " · ")
        return Button { Task { await session.select(table: label) } } label: {
            VStack(alignment: .leading, spacing: 0) {
                Text(label)
                    .fontWeight(selected ? .semibold : .regular)
                    .foregroundStyle(Color(selected ? theme.accent : theme.text))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(facts).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(Color(theme.field, selected ? 1 : 0), in: .rect(cornerRadius: 6))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .help("\(label): \(facts)")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
