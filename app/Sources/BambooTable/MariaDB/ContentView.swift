import AppKit
import BambooKit
import SwiftUI

struct ContentPane: View {
    @Bindable var session: TabSession
    @State private var applies = false

    var body: some View {
        if session.table == nil {
            ContentUnavailableView("Select a table", systemImage: "tablecells")
        } else {
            VStack(spacing: 6) {
                HStack(spacing: 6) {
                    Text("WHERE").font(.system(size: 11, weight: .bold, design: .monospaced)).foregroundStyle(.secondary)
                    TextField("total > 100", text: $session.filter)
                        .bambooField()
                        .font(.system(.body, design: .monospaced))
                        .autocorrectionDisabled()
                        .onSubmit { reload() }
                    Button("Refresh", systemImage: "arrow.clockwise", action: reload)
                        .labelStyle(.iconOnly)
                        .buttonStyle(.bambooPlain)
                        .keyboardShortcut("r")
                }
                if let content = session.content {
                    EditableGrid(session: session, result: content, showsDrafts: true, sort: session.sort,
                                 onSort: { column in Task { await session.sort(by: column) } },
                                 page: session.page,
                                 applies: $applies)
                        // ⌘↩ applies here; the query view gives the same keys to Run.
                        .background {
                            Button("") {
                                NSApp.keyWindow?.makeFirstResponder(nil)
                                applies = true
                            }
                            .keyboardShortcut(.return, modifiers: .command)
                            .opacity(0)
                        }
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
            PageBar(session: session)
            if session.isLoading { ProgressView().controlSize(.small) }
            Spacer()
            if let shape = session.content.flatMap(TableShape.init) {
                Button("Add row", systemImage: "plus") { session.addRow(in: shape) }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.bambooPlain)
                    .help("Add row")
            }
        }
        .font(.callout)
    }

    private func reload() {
        Task { await session.reloadContent() }
    }
}
