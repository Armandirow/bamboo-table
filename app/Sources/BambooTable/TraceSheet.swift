import BambooCore
import BambooKit
import SwiftUI

/// Finds one id in the tables and queues of a group.
struct TraceSheet: View {
    let session: TraceSession
    let group: ConnectionGroup
    @State var text: String
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @Environment(\.theme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Trace an id in \(group.name)").font(.title3.bold())
                Spacer()
                Button("Close") { dismiss() }.buttonStyle(.bambooPlain).keyboardShortcut(.cancelAction)
            }
            HStack {
                TextField("Id", text: $text, prompt: Text("An id, such as a mail or a job id").foregroundStyle(.secondary))
                    .bambooInput()
                    .font(.system(.body, design: .monospaced))
                    .onSubmit(search)
                Button("Trace", action: search)
                    .buttonStyle(.bamboo)
                    .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            Text(scope).font(.callout).foregroundStyle(.secondary)
            results
        }
        .padding()
        .frame(width: 760, height: 620)
        .task { if !text.isEmpty { await session.search(text) } }
        .onDisappear { model.endTrace() }
    }

    private var scope: String {
        let names = session.searchedNames
        let tables = session.searchesTables ? ""
            : " To search tables too, fill in Traced columns on the connection's Data page."
        return names.isEmpty ? "Nothing to search in this group." + tables
            : "Looks in \(names.joined(separator: ", ")). In Redis it finds jobs with this id, not jobs that only mention it." + tables
    }

    private func search() { Task { await session.search(text) } }

    @ViewBuilder private var results: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 10) {
                ForEach(session.rows) { found($0) }
                ForEach(session.jobs) { job($0) }
                if session.isSearching {
                    ProgressView("Searching…").frame(maxWidth: .infinity).padding()
                } else if let searched = session.searched, session.rows.isEmpty, session.jobs.isEmpty {
                    Text("Nothing found for \(searched).").foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity).padding()
                }
                ForEach(session.notes) { note in
                    Label("\(note.connection.name): \(note.text)", systemImage: "info.circle")
                        .font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
                }
            }
        }
        .frame(maxHeight: .infinity)
    }

    private func found(_ found: TraceRows) -> some View {
        DisclosureGroup {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(found.rows.indices, id: \.self) { index in
                    if index > 0 { BambooRule() }
                    RowFieldList(fields: rowFields(columns: found.columns, cells: found.rows[index], table: found.table,
                                                   hints: found.connection.hints ?? DataHints())) { _, link in
                        open(link.connectionID ?? found.connection.id, link, value(found, index, link))
                    }
                }
                if found.hasMore { Text("Only the first \(found.rows.count) rows are shown.").foregroundStyle(.secondary) }
            }
            .padding(.top, 6)
            // Links lead to a tab, which this sheet would hide.
            .environment(\.rowContext, RowContext(openRows: open, trace: { text = $0; search() }))
        } label: {
            title(found.connection, found.table,
                  "\(found.rows.count)\(found.hasMore ? "+" : "") row\(found.rows.count == 1 ? "" : "s") where \(found.column) = \(found.value)")
        }
        .padding(8)
        .background(Color(theme.field), in: .rect(cornerRadius: 8))
    }

    private func value(_ found: TraceRows, _ row: Int, _ link: ColumnLink) -> String {
        let fields = rowFields(columns: found.columns, cells: found.rows[row], table: found.table,
                               hints: found.connection.hints ?? DataHints())
        return fields.first { $0.link == link }?.text ?? ""
    }

    private func open(_ connection: UUID, _ link: ColumnLink, _ value: String) {
        dismiss()
        model.openRows(connection: connection, table: link.table, column: link.key, value: value)
    }

    private func job(_ found: TraceJob) -> some View {
        DisclosureGroup {
            JobSections(job: found.job).padding(.top, 6)
        } label: {
            title(found.connection, found.queue, "job \(found.job.summary.id)")
        }
        .padding(8)
        .background(Color(theme.field), in: .rect(cornerRadius: 8))
    }

    private func title(_ connection: Connection, _ name: String, _ detail: String) -> some View {
        HStack(spacing: 8) {
            EngineBadge(engine: connection.engine)
            Text(name).fontWeight(.semibold).lineLimit(1)
            Text(detail).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            Spacer()
            Text(connection.name).foregroundStyle(.secondary).lineLimit(1)
        }
    }
}
