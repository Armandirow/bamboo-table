import BambooKit
import SwiftUI

struct ContentPane: View {
    @Bindable var session: TabSession

    var body: some View {
        if session.table == nil {
            ContentUnavailableView("Select a table", systemImage: "tablecells")
        } else {
            VStack(spacing: 6) {
                HStack(spacing: 6) {
                    Text("WHERE").font(.system(size: 11, weight: .bold, design: .monospaced)).foregroundStyle(.secondary)
                    TextField("total > 100", text: $session.filter)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(.body, design: .monospaced))
                        .autocorrectionDisabled()
                        .onSubmit { reload() }
                    Button("Refresh", systemImage: "arrow.clockwise", action: reload)
                        .labelStyle(.iconOnly)
                        .keyboardShortcut("r")
                }
                if let content = session.content {
                    DataGrid(result: content, sort: session.sort,
                             onSort: { column in Task { await session.sort(by: column) } },
                             onNearEnd: { Task { await session.loadMore() } })
                } else if session.isLoading {
                    ProgressView().frame(maxHeight: .infinity)
                } else {
                    Spacer()
                }
                status
            }
        }
    }

    private var status: some View {
        HStack {
            Text("\(session.content?.rows.count ?? 0) rows loaded")
            if session.isLoading { ProgressView().controlSize(.small) }
            Spacer()
        }
        .font(.callout)
        .foregroundStyle(.secondary)
    }

    private func reload() {
        Task { await session.reloadContent() }
    }
}
