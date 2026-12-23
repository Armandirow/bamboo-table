import BambooCore
import BambooKit
import SwiftUI

struct StructureView: View {
    let session: TabSession

    var body: some View {
        if let structure = session.structure {
            ScrollView([.vertical, .horizontal]) {
                VStack(alignment: .leading, spacing: 18) {
                    section("COLUMNS")
                    Grid(alignment: .leading, horizontalSpacing: 18, verticalSpacing: 6) {
                        header("Name", "Type", "Null", "Default", "Extra")
                        ForEach(structure.columns, id: \.name) { column in
                            row(column.name, column.typeName, column.nullable ? "yes" : "no",
                                column.default ?? "—", column.extra)
                        }
                    }
                    section("INDEXES")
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

    private func section(_ title: String) -> some View {
        Text(title).font(.system(size: 11, weight: .heavy)).tracking(1.5)
    }

    @ViewBuilder private func header(_ titles: String...) -> some View {
        GridRow {
            ForEach(titles, id: \.self) {
                Text($0.uppercased()).font(.system(size: 10, weight: .bold)).tracking(1).foregroundStyle(.secondary)
            }
        }
        BambooRule().gridCellUnsizedAxes(.horizontal)
    }

    private func row(_ values: String...) -> some View {
        GridRow { ForEach(Array(values.enumerated()), id: \.offset) { Text($0.element) } }
    }
}
