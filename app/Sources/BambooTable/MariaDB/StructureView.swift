import BambooCore
import BambooKit
import SwiftUI

struct StructureView: View {
    let session: TabSession

    var body: some View {
        if let structure = session.structure {
            ScrollView([.vertical, .horizontal]) {
                VStack(alignment: .leading, spacing: 18) {
                    Text("Columns").font(.headline)
                    Grid(alignment: .leading, horizontalSpacing: 18, verticalSpacing: 6) {
                        header("Name", "Type", "Null", "Default", "Extra")
                        ForEach(structure.columns, id: \.name) { column in
                            row(column.name, column.typeName, column.nullable ? "yes" : "no",
                                column.default ?? "—", column.extra)
                        }
                    }
                    Text("Indexes").font(.headline)
                    Grid(alignment: .leading, horizontalSpacing: 18, verticalSpacing: 6) {
                        header("Name", "Columns", "Unique")
                        ForEach(structure.indexes, id: \.name) { index in
                            row(index.name, index.columns.joined(separator: ", "), index.unique ? "yes" : "no")
                        }
                    }
                }
                .font(.system(.body, design: .monospaced))
                .textSelection(.enabled)
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .topLeading)
            }
            .defaultScrollAnchor(.topLeading)
        } else {
            ContentUnavailableView("Select a table", systemImage: "tablecells")
        }
    }

    private func header(_ titles: String...) -> some View {
        GridRow { ForEach(titles, id: \.self) { Text($0).foregroundStyle(.secondary) } }
    }

    private func row(_ values: String...) -> some View {
        GridRow { ForEach(Array(values.enumerated()), id: \.offset) { Text($0.element) } }
    }
}
