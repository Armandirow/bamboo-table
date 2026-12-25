import BambooKit
import SwiftUI

/// The connection's bookmarks and history. Choosing one puts it in the editor.
struct SavedList: View {
    let tabID: UUID
    /// Puts the chosen statement in the editor.
    let choose: (String) -> Void
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    @State private var search = ""
    @State private var renaming: Bookmark?
    @State private var name = ""

    private var connection: UUID? { model.workspace.tabs.first { $0.id == tabID }?.connectionID }

    var body: some View {
        let saved = connection.map { model.library[connection: $0] } ?? SavedQueries()
        let bookmarks = saved.bookmarks.filter { matches($0.name) || matches($0.sql) }
        let history = saved.history.filter(matches)

        VStack(spacing: 6) {
            TextField("Filter saved…", text: $search).bambooField()
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 1) {
                    heading("BOOKMARKS")
                    ForEach(bookmarks) { bookmark in
                        row(bookmark.sql) { Text("★ \(bookmark.name)") }
                            .contextMenu {
                                Button("Rename") {
                                    name = bookmark.name
                                    renaming = bookmark
                                }
                                Button("Delete", role: .destructive) {
                                    edit { $0.removeBookmark(bookmark.id, connection: $1) }
                                }
                            }
                    }
                    if saved.bookmarks.isEmpty { hint("\(Shortcuts.shared.label(.bookmark)) in the editor keeps a query here.") }
                    heading("HISTORY")
                    ForEach(history, id: \.self) { sql in
                        row(sql) {
                            Text(sql.split(whereSeparator: \.isNewline).joined(separator: " "))
                                .font(.system(size: 11, design: .monospaced))
                        }
                    }
                }
            }
        }
        .alert("Rename bookmark", isPresented: Binding(get: { renaming != nil }, set: { _ in }),
               presenting: renaming) { bookmark in
            TextField("Name", text: $name)
            Button("Save") {
                let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty { edit { $0.rename(bookmark.id, to: trimmed, connection: $1) } }
                renaming = nil
            }
            Button("Cancel", role: .cancel) { renaming = nil }
        }
    }

    private func matches(_ text: String) -> Bool {
        search.isEmpty || text.localizedCaseInsensitiveContains(search)
    }

    private func edit(_ change: (inout QueryLibrary, UUID) -> Void) {
        guard let connection else { return }
        model.editLibrary { change(&$0, connection) }
    }

    private func heading(_ title: String) -> some View {
        Text(title).font(.system(size: 10, weight: .semibold)).tracking(1.2)
            .foregroundStyle(.secondary).padding(.horizontal, 8).padding(.top, 8).padding(.bottom, 2)
    }

    private func hint(_ text: String) -> some View {
        Text(text).font(.caption).foregroundStyle(.secondary).padding(.horizontal, 8)
    }

    private func row(_ sql: String, @ViewBuilder label: () -> some View) -> some View {
        Button {
            choose(sql)
        } label: {
            label()
                .lineLimit(1)
                .foregroundStyle(Color(theme.text))
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .help(sql)
    }
}
