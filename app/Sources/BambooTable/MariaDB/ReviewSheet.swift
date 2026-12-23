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

    var body: some View {
        let changes = session.buffer(for: shape).changes
        VStack(alignment: .leading, spacing: 12) {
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
                    Task { await session.apply(shape) }
                    dismiss()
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
