import BambooKit
import SwiftUI

struct DocumentsView: View {
    @Bindable var session: ElasticTabSession
    @Environment(\.theme) private var theme
    @State private var copyNote: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                TextField("Search, e.g. status:failed AND city:lyon, then ↩", text: $session.query)
                    .bambooField()
                    .autocorrectionDisabled()
                    .onSubmit { Task { await session.search() } }
                Button("Search") { Task { await session.search() } }.buttonStyle(.bamboo)
            }
            if let grid = session.grid {
                DataGrid(result: grid, page: session.page, theme: theme, notify: { copyNote = $0 },
                         onSelect: { session.selectedRow = $0 }, selected: session.selectedRow)
                    .overlay {
                        if session.isSearching {
                            ProgressView("Searching…")
                                .padding(12)
                                .background(Color(theme.field), in: .rect(cornerRadius: 8))
                        }
                    }
                pager
                if let hit = session.selectedHit {
                    BambooRule()
                    HStack {
                        Text(hit.id).fontWeight(.semibold).lineLimit(1).textSelection(.enabled)
                        Spacer()
                        Button("Copy document") { copyToClipboard(hit.source) }.buttonStyle(.bambooPlain)
                    }
                    ScrollView { LongText(text: hit.source) }
                }
            } else if session.isSearching {
                ProgressView("Searching…").frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                Spacer()
            }
        }
    }

    private var pager: some View {
        HStack {
            Button("Previous") { Task { await session.show(page: session.page - 1) } }
                .disabled(session.page == 0)
            Button("Next") { Task { await session.show(page: session.page + 1) } }
                .disabled(!session.hasNextPage)
            if let result = session.result {
                Text("\(result.total)\(result.atLeast ? "+" : "") hits · page \(session.page + 1) · \(result.tookMs) ms")
                    .foregroundStyle(.secondary)
            }
            if let copyNote { Text(copyNote).foregroundStyle(.secondary).lineLimit(1) }
            Spacer()
        }
        .buttonStyle(.bambooPlain)
    }
}
