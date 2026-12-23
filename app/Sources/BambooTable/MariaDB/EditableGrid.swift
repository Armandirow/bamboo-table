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
    @State private var rowsToDelete: [EditRow]?

    var body: some View {
        let shape = TableShape(result)
        VStack(spacing: 6) {
            DataGrid(result: result, editing: shape.map(editing), sort: sort, onSort: onSort, page: page, theme: theme,
                     notify: { session.errorMessage = $0 })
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
            if session.writesAreImmediate {
                Task { await session.apply(shape) }
            } else {
                reviewing = true
            }
        }
        .sheet(isPresented: $reviewing) {
            if let shape { ReviewSheet(session: session, shape: shape) }
        }
        .alert("Delete \(rowsToDelete?.count ?? 0) rows?", isPresented: Binding(get: { rowsToDelete != nil },
                                                                              set: { _ in })) {
            Button("Delete", role: .destructive) {
                if let shape, let rows = rowsToDelete { delete(rows, shape) }
                rowsToDelete = nil
            }
            Button("Cancel", role: .cancel) { rowsToDelete = nil }
        }
    }

    private func editing(_ shape: TableShape) -> GridEditing {
        GridEditing(shape: shape, buffer: session.buffer(for: shape), showsDrafts: showsDrafts,
                    set: { row, column, value in
                        session.set(row: row, column: column, value: value, in: shape)
                        Task { await session.flush() }
                    },
                    delete: { rows in
                        if rows.count > 1 { rowsToDelete = rows } else { delete(rows, shape) }
                    })
    }

    private func delete(_ rows: [EditRow], _ shape: TableShape) {
        session.delete(rows: rows, in: shape)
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
            Button(session.writesAreImmediate ? "Apply  ⌘↩" : "Review  ⌘↩") {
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
