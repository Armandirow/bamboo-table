import BambooKit
import SwiftUI
import UniformTypeIdentifiers

/// The Data page of a connection: where columns lead, what codes mean, and which columns Trace searches.
struct HintsEditor: View {
    @Binding var draft: ConnectionDraft
    /// The MariaDB connections a link can lead to, besides this one.
    let targets: [Connection]
    @State private var choosingFile = false
    @State private var importNote: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            heading("Links", "A column that holds ids of another table. Write orders.userId for one table, or userId for all.")
            ForEach($draft.links) { $link in
                HStack(spacing: 6) {
                    TextField("Column", text: $link.column, prompt: prompt("userId")).bambooInput()
                    Text("→").foregroundStyle(.secondary)
                    TextField("Table", text: $link.target, prompt: prompt("users.id")).bambooInput()
                    if draft.engine == .clickhouse || !targets.isEmpty { target($link.connectionID) }
                    remove("Remove link") { draft.links.removeAll { $0.id == link.id } }
                }
            }
            HStack {
                Button("Add link") { draft.links.append(LinkDraft()) }
                if draft.engine == .mariadb { Button("Import from Prisma…") { choosingFile = true } }
                if let importNote { Text(importNote).font(.callout).foregroundStyle(.secondary).lineLimit(2) }
            }
            .buttonStyle(.bambooPlain)

            heading("Names of codes", "Shown beside the value in the grid and in the row.").padding(.top, 8)
            ForEach($draft.valueNames) { $entry in
                HStack(spacing: 6) {
                    TextField("Column", text: $entry.column, prompt: prompt("orders.status")).bambooInput().frame(width: 180)
                    TextField("Names", text: $entry.names, prompt: prompt("1 = draft, 2 = sent")).bambooInput()
                    remove("Remove names") { draft.valueNames.removeAll { $0.id == entry.id } }
                }
            }
            Button("Add names") { draft.valueNames.append(NamesDraft()) }.buttonStyle(.bambooPlain)

            heading("Traced columns", "Where Trace (\(Shortcuts.shared.label(.trace))) looks for an id, separated by commas.").padding(.top, 8)
            TextField("Traced columns", text: $draft.traced, prompt: prompt("mail_id, provider_mail_id")).bambooInput()
        }
        .fileImporter(isPresented: $choosingFile, allowedContentTypes: [UTType(filenameExtension: "prisma") ?? .data, .plainText]) {
            read($0)
        }
    }

    private func read(_ choice: Result<URL, any Error>) {
        do {
            let count = draft.importLinks(prisma: try String(contentsOf: choice.get(), encoding: .utf8))
            importNote = count == 0 ? "No new link found." : "\(count) link\(count == 1 ? "" : "s") added. Save keeps them."
        } catch {
            importNote = error.localizedDescription
        }
    }

    private func prompt(_ text: String) -> Text { Text(text).foregroundStyle(.secondary) }

    private func heading(_ title: String, _ help: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).fontWeight(.semibold)
            Text(help).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func target(_ selection: Binding<UUID?>) -> some View {
        let own = draft.engine == .mariadb
        let current = targets.first { $0.id == selection.wrappedValue }?.name
            ?? (selection.wrappedValue != nil ? "Missing" : own ? "Here" : "Choose…")
        return BambooPicker(title: "Connection of the table", current: current, selection: selection) {
            if own { Text("This connection").tag(UUID?.none) }
            ForEach(targets) { Text($0.name).tag(UUID?.some($0.id)) }
        }
        .frame(width: 130)
    }

    private func remove(_ label: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: "minus.circle") }
            .buttonStyle(.plain).foregroundStyle(.secondary).help(label).accessibilityLabel(label)
    }
}
