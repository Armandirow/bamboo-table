import BambooCore
import BambooKit
import SwiftUI

/// The SQL about to run, all in one transaction.
struct ReviewSheet: View {
    let session: TabSession
    let shape: TableShape
    @Environment(\.dismiss) private var dismiss
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme

    /// The first confirmation was given and another is needed.
    @State private var confirming = false

    var body: some View {
        if confirming { lastQuestion } else { review }
    }

    private var lastQuestion: some View {
        let changes = session.buffer(for: shape).changes
        let deleted = changes.count { if case .delete = $0 { true } else { false } }
        let name = "\(shape.database).\(shape.table)"
        return ConfirmSheet(
            title: deleted > 0 ? "Really delete \(deleted) row\(deleted == 1 ? "" : "s") from \(name)?"
                : "Really write \(changes.count) change\(changes.count == 1 ? "" : "s") to \(name)?",
            sql: previewSql(changes: changes).joined(separator: "\n"), note: "This cannot be undone.",
            action: deleted > 0 ? "Delete" : "Write", isLast: true, confirm: { _ in apply(confirmed: 2) },
            cancel: { dismiss() })
    }

    private func apply(confirmed: Int) {
        Task { await session.apply(shape, confirmed: confirmed) }
        dismiss()
    }

    private var review: some View {
        let changes = session.buffer(for: shape).changes
        return VStack(alignment: .leading, spacing: 12) {
            Text("Apply \(changes.count) change\(changes.count == 1 ? "" : "s") to \(shape.database).\(shape.table)?")
                .font(.headline)
            ScrollView {
                Text(previewSql(changes: changes).joined(separator: "\n"))
                    .font(.system(.body, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(8)
            }
            .background(Color(theme.field), in: .rect(cornerRadius: 8))
            Text("Nothing is written if any row changed since it was loaded.")
                .font(.callout).foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.buttonStyle(.bambooPlain).keyboardShortcut(.cancelAction)
                Button("Apply  ⌘↩") {
                    if session.confirmationsToApply(shape) > 1 { confirming = true } else { apply(confirmed: 1) }
                }
                .keyboardShortcut(.return, modifiers: .command)
                .buttonStyle(.bamboo)
            }
        }
        .padding(16)
        .frame(width: 620, height: 380)
        .themedSheet(model.workspace.activeGroup)
    }
}
