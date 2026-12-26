import AppKit
import BambooCore
import BambooKit
import SwiftUI

/// A grid with its pending changes: what they are, and how to write or drop them.
struct EditableGrid: View {
    let session: TabSession
    let result: QueryResult
    var showsDrafts = false
    var sort: Sort?
    var onSort: (@MainActor (String) -> Void)?
    var page = 0
    /// Set to ask for the pending changes to be applied.
    @Binding var applies: Bool
    @State private var reviewing = false
    @Environment(\.theme) private var theme
    @Environment(\.rowContext) private var context
    @Environment(UIState.self) private var ui: UIState?
    /// Rows about to be deleted at once, and how many times that was confirmed.
    @State private var deleting: (rows: [EditRow], confirmed: Int)?

    var body: some View {
        let shape = TableShape(result)
        VStack(spacing: 6) {
            DataGrid(result: result, editing: shape.map(editing), sort: sort, onSort: onSort, page: page, theme: theme,
                     notify: { session.errorMessage = $0 }, onRow: { session.select(row: $0, clicked: $1) },
                     onClick: { ui?.showsClaude = false }, wanted: session.wantedRow,
                     names: result.columns.map {
                         context.hints.names(column: $0.source?.column ?? $0.name, table: $0.source?.table)
                     })
                .tellsRow { owner in
                    ShownRow(owner: owner, fields: fields(shape),
                             backlinks: backlinks(shape),
                             follow: { field, link in
                                 guard let value = field.text else { return }
                                 follow(field.database, link.table, link.key, value)
                             },
                             openBacklink: { follow(shape?.database, $0.table, $0.column, $1) },
                             session: session)
                }
            if let failure = session.applyFailure {
                HStack {
                    ErrorStrip(text: failure.message) { session.applyFailure = nil }
                    if failure.isConflict, let shape {
                        Button("Refresh") { Task { await session.refreshAfterConflict(shape) } }.buttonStyle(.bambooPlain)
                    }
                }
            }
            if let shape, !session.buffer(for: shape).isEmpty {
                pendingBar(shape)
            } else if case .readOnly(let reason) = result.target {
                Label(reason, systemImage: "lock")
                    .font(.callout).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .onChange(of: applies) {
            guard applies else { return }
            applies = false
            guard let shape, !session.buffer(for: shape).isEmpty else { return }
            if session.writesAreImmediate, session.confirmationsToApply(shape) == 1 {
                Task { await session.apply(shape, confirmed: 1) }
            } else {
                reviewing = true
            }
        }
        .sheet(isPresented: $reviewing) {
            if let shape { ReviewSheet(session: session, shape: shape) }
        }
        .sheet(isPresented: Binding(get: { deleting != nil }, set: { _ in })) {
            if let shape, let deleting {
                let count = "\(deleting.rows.count) row\(deleting.rows.count == 1 ? "" : "s")"
                let isLast = deleting.confirmed > 0
                ConfirmSheet(title: isLast ? "Really delete \(count) from \(shape.database).\(shape.table)?" : "Delete \(count)?",
                             sql: deleteSQL(deleting.rows, shape), note: "This cannot be undone.", action: "Delete",
                             isLast: isLast, confirm: { _ in confirmDelete(shape) }, cancel: { self.deleting = nil })
                    .id(deleting.confirmed)
            }
        }
    }

    private func fields(_ shape: TableShape?) -> [RowField] {
        guard let row = session.selectedRow else { return [] }
        return rowFields(columns: result.columns, cells: row, hints: context.hints) { column in
            shape.flatMap { session.buffer(for: $0).pending(row: .existing(row), column: column, in: $0) }
        }
    }

    /// Only for the database whose columns are known.
    private func backlinks(_ shape: TableShape?) -> [Backlink] {
        guard session.selectedRow != nil, let shape, shape.database == session.database else { return [] }
        return session.backlinks(to: shape.table, hints: context.hints)
    }

    private func follow(_ database: String?, _ table: String, _ column: String, _ value: String) {
        Task { await session.follow(database: database, table: table, column: column, value: value) }
    }

    private func deleteSQL(_ rows: [EditRow], _ shape: TableShape) -> String {
        var buffer = EditBuffer(database: shape.database, table: shape.table)
        buffer.delete(rows: rows, in: shape)
        return previewSql(changes: buffer.changes).joined(separator: "\n")
    }

    private func confirmDelete(_ shape: TableShape) {
        guard var asked = deleting else { return }
        asked.confirmed += 1
        guard asked.confirmed == 2 else { return deleting = asked }
        deleting = nil
        delete(asked.rows, shape, confirmed: 2)
    }

    private func editing(_ shape: TableShape) -> GridEditing {
        GridEditing(shape: shape, buffer: session.buffer(for: shape), showsDrafts: showsDrafts,
                    set: { row, column, value in
                        session.set(row: row, column: column, value: value, in: shape)
                        Task { await session.flush() }
                    },
                    delete: { rows in
                        let written = rows.filter { if case .existing = $0 { true } else { false } }
                        // Rows that wait for review, or were never written, are only marked.
                        delete(rows, shape, confirmed: 0)
                        if session.writesAreImmediate, !written.isEmpty { deleting = (written, 0) }
                    })
    }

    private func delete(_ rows: [EditRow], _ shape: TableShape, confirmed: Int) {
        session.delete(rows: rows, in: shape, confirmed: confirmed)
        Task { await session.flush() }
    }

    private func pendingBar(_ shape: TableShape) -> some View {
        let count = session.buffer(for: shape).changes.count
        return HStack {
            Image(systemName: "pencil.circle.fill").foregroundStyle(.orange)
            Text("\(count) change\(count == 1 ? "" : "s") not written yet").lineLimit(1)
            if session.isApplying { ProgressView().controlSize(.small) }
            Spacer()
            Button("Discard") { session.discard(shape) }.buttonStyle(.bambooPlain)
            Button(session.writesAreImmediate && session.confirmationsToApply(shape) == 1 ? "Apply  \(Shortcuts.shared.label(.run))" : "Review  \(Shortcuts.shared.label(.run))") {
                // Ends any cell editing first, so its value is included.
                NSApp.keyWindow?.makeFirstResponder(nil)
                applies = true
            }
            .buttonStyle(.bamboo)
            .disabled(session.isApplying)
        }
        .padding(8)
        .background(.orange.opacity(0.13), in: .rect(cornerRadius: 10))
        .overlay { RoundedRectangle(cornerRadius: 10).strokeBorder(.orange.opacity(0.35)) }
    }
}
