import BambooCore
import BambooKit
import SwiftUI

/// The SQL about to run, all in one transaction.
struct ReviewSheet: View {
    let session: TabSession
    let shape: TableShape
    @Environment(\.dismiss) private var dismiss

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
            .background(.background, in: .rect(cornerRadius: 6))
            Text("Nothing is written if any row changed since it was loaded.")
                .font(.callout).foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Apply  ⌘↩") {
                    Task { await session.apply(shape) }
                    dismiss()
                }
                .keyboardShortcut(.return, modifiers: .command)
                .buttonStyle(.borderedProminent)
            }
        }
        .padding(16)
        .frame(width: 620, height: 380)
    }
}
