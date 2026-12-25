import AppKit
import BambooKit
import SwiftUI

struct QueryView: View {
    @Bindable var session: TabSession
    let tabID: UUID
    @Environment(AppModel.self) private var model
    @State private var selection = NSRange(location: 0, length: 0)
    @State private var applies = false
    /// The statement being bookmarked, while its name is asked for.
    @State private var bookmarking: String?
    @State private var name = ""

    private var text: Binding<String> {
        Binding { model.workspace.tabs.first { $0.id == tabID }?.text ?? "" }
            set: { model.setText($0, tab: tabID) }
    }

    var body: some View {
        VSplitView {
            VStack(spacing: 6) {
                SQLEditor(text: text, selection: $selection, insertion: $session.insertion,
                          schema: session.schema)
                    .clipShape(.rect(cornerRadius: 8))
                HStack {
                    Button("Run  \(Shortcuts.shared.label(.run))") { run() }
                        .shortcut(.run)
                        .buttonStyle(.bamboo)
                        .disabled(session.isRunning)
                    Button("☆ Bookmark  \(Shortcuts.shared.label(.bookmark))") {
                        name = ""
                        bookmarking = session.statement(in: text.wrappedValue, selection: selection)
                    }
                    .shortcut(.bookmark)
                    .buttonStyle(.bambooPlain)
                    Spacer()
                    summary
                }
            }
            .frame(minHeight: 110, idealHeight: 170)
            results.frame(minHeight: 120, maxHeight: .infinity)
                .overlay {
                    if let query = session.running { RunningPanel(query: query) { Task { await session.cancel() } } }
                }
        }
        .alert("Name this bookmark", isPresented: Binding(get: { bookmarking != nil }, set: { _ in }),
               presenting: bookmarking) { statement in
            TextField("Name", text: $name)
            Button("Save") { keep(statement) }
            Button("Cancel", role: .cancel) { bookmarking = nil }
        }
        .confirmsRun(session.confirmation, in: session.database,
                     confirm: { typed in Task { await session.confirm(typed: typed) } }, decline: session.decline)
    }

    private func keep(_ statement: String) {
        bookmarking = nil
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let connection = model.workspace.tabs.first(where: { $0.id == tabID })?.connectionID
        else { return }
        model.editLibrary { $0.bookmark(statement, name: trimmed, connection: connection) }
    }

    /// With the result grid focused, ⌘↩ applies its changes instead of running the query.
    private func run() {
        if NSApp.keyWindow?.firstResponder is GridTableView, session.pendingCount > 0 {
            applies = true
        } else {
            Task { await session.run(sql: text.wrappedValue, selection: selection) }
        }
    }

    @ViewBuilder private var results: some View {
        if let error = session.queryError {
            VStack {
                ErrorStrip(text: error) { session.queryError = nil }
                Spacer()
            }
        } else if let result = session.queryResult {
            if result.columns.isEmpty {
                ContentUnavailableView("\(result.affectedRows) rows affected", systemImage: "checkmark.circle")
            } else {
                EditableGrid(session: session, result: result, applies: $applies)
            }
        } else if session.wasStopped {
            ContentUnavailableView("Query stopped", systemImage: "stop.circle")
        } else {
            ContentUnavailableView("\(Shortcuts.shared.label(.run)) runs the statement at the cursor", systemImage: "terminal")
        }
    }

    @ViewBuilder private var summary: some View {
        if let result = session.queryResult {
            Text(result.columns.isEmpty ? "\(result.elapsedMs) ms" : "\(result.rows.count) rows · \(result.elapsedMs) ms")
                .foregroundStyle(.secondary)
            if result.capped {
                Label("First 10,000 rows only", systemImage: "scissors").foregroundStyle(.orange)
            }
        }
    }
}
