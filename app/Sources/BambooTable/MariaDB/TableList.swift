import BambooKit
import SwiftUI

struct TableList: View {
    let session: TabSession
    @State private var search = ""

    var body: some View {
        VStack(spacing: 6) {
            Picker("Database", selection: Binding(get: { session.database ?? "" },
                                                  set: { name in Task { await session.select(database: name) } })) {
                ForEach(session.databases, id: \.self) { Text($0).tag($0) }
            }
            .labelsHidden()
            TextField("Filter tables…", text: $search).textFieldStyle(.roundedBorder)
            List(selection: Binding(get: { session.table },
                                    set: { name in if let name { Task { await session.select(table: name) } } })) {
                ForEach(session.tables.filter { search.isEmpty || $0.name.localizedCaseInsensitiveContains(search) },
                        id: \.name) { table in
                    HStack {
                        Label(table.name, systemImage: table.kind == .view ? "eye" : "tablecells")
                            .lineLimit(1)
                        if session.pendingCount(database: session.database ?? "", table: table.name) > 0 {
                            Spacer()
                            Circle().fill(.orange).frame(width: 7, height: 7)
                        }
                    }
                        .help(table.approxRows.map { "About \($0) rows" } ?? table.name)
                        .tag(table.name)
                }
            }
            .scrollContentBackground(.hidden)
        }
        .padding(.vertical, 8)
        .padding(.horizontal, 6)
    }
}
