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
                    Button("Run  ⌘↩") { run() }
                        .keyboardShortcut(.return, modifiers: .command)
                        .buttonStyle(.bamboo)
                        .disabled(session.isRunning)
                    Button("☆ Bookmark  ⌘D") {
                        name = ""
                        bookmarking = session.statement(in: text.wrappedValue, selection: selection)
                    }
                    .keyboardShortcut("d")
                    .buttonStyle(.bambooPlain)
                    if session.isRunning {
                        ProgressView().controlSize(.small)
                        Button("Cancel") { Task { await session.cancel() } }.buttonStyle(.bambooPlain)
                    }
                    Spacer()
                    summary
                }
            }
            .frame(minHeight: 110, idealHeight: 170)
            results.frame(minHeight: 120, maxHeight: .infinity)
        }
        .alert("Name this bookmark", isPresented: Binding(get: { bookmarking != nil }, set: { _ in }),
               presenting: bookmarking) { statement in
            TextField("Name", text: $name)
            Button("Save") { keep(statement) }
            Button("Cancel", role: .cancel) { bookmarking = nil }
        }
        .alert("Run this statement?", isPresented: Binding(get: { session.confirmation != nil },
                                                           // Only the buttons clear it, so Run still finds it.
                                                           set: { _ in }),
               presenting: session.confirmation) { _ in
            Button("Run", role: .destructive) { Task { await session.confirm() } }
            Button("Cancel", role: .cancel) { session.confirmation = nil }
        } message: { statement in
            Text("It can change data. It runs in \(session.database ?? "no database").\n\n\(statement.prefix(600))")
        }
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
        } else {
            ContentUnavailableView("⌘↩ runs the statement at the cursor", systemImage: "terminal")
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
