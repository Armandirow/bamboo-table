import BambooCore
import BambooKit
import SwiftUI

struct TableList: View {
    @Bindable var session: TabSession
    let tabID: UUID
    @State private var search = ""
    @FocusState private var listFocused: Bool
    @Environment(\.theme) private var theme

    var body: some View {
        VStack(spacing: 6) {
            BambooPicker(title: "Database", current: session.database ?? "Choose a database",
                         selection: Binding(get: { session.database ?? "" },
                                            set: { name in Task { await session.select(database: name) } })) {
                ForEach(session.databases, id: \.self) { Text($0).tag($0) }
            }
            BambooSegmented(label: "List", selection: $session.sidebar,
                            segments: [("Tables", .tables), ("Saved", .saved)], fills: true)
            switch session.sidebar {
            case .tables: tables
            case .saved:
                SavedList(tabID: tabID) { sql in
                    session.insertion = sql
                    session.mode = .query
                }
            }
        }
        .padding(.vertical, 8)
        .padding(.horizontal, 6)
    }

    private var tables: some View {
        VStack(spacing: 6) {
            TextField("Filter tables…", text: $search).bambooField()
            ScrollViewReader { scroll in
                ScrollView {
                    LazyVStack(spacing: 1) {
                        ForEach(shown, id: \.name) { table in row(table).id(table.name) }
                    }
                }
                // Clicking a row takes the focus here, so the arrows then move the selection.
                .focusable()
                .focused($listFocused)
                .focusEffectDisabled()
                .onMoveCommand { direction in
                    if let name = neighbour(direction) {
                        select(name)
                        scroll.scrollTo(name)
                    }
                }
            }
        }
    }

    private var shown: [TableInfo] {
        session.tables.filter { search.isEmpty || $0.name.localizedCaseInsensitiveContains(search) }
    }

    private func select(_ name: String) {
        Task { await session.select(table: name) }
    }

    private func neighbour(_ direction: MoveCommandDirection) -> String? {
        let names = shown.map(\.name)
        let step = direction == .down ? 1 : direction == .up ? -1 : 0
        guard step != 0, !names.isEmpty else { return nil }
        guard let index = session.table.flatMap(names.firstIndex(of:)) else { return names.first }
        return names.indices.contains(index + step) ? names[index + step] : nil
    }

    private func row(_ table: TableInfo) -> some View {
        let selected = session.table == table.name
        return Button {
            listFocused = true
            select(table.name)
        } label: {
            HStack {
                Text(table.name)
                    .fontWeight(selected ? .semibold : .regular)
                    .foregroundStyle(Color(selected ? theme.accent : theme.text))
                    .lineLimit(1)
                Spacer()
                if session.pendingCount(database: session.database ?? "", table: table.name) > 0 {
                    Circle().fill(.orange).frame(width: 7, height: 7)
                }
                if table.kind == .view {
                    Text("view").font(.caption).foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(Color(theme.field, selected ? 1 : 0), in: .rect(cornerRadius: 6))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .help(table.approxRows.map { "About \($0) rows" } ?? table.name)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
